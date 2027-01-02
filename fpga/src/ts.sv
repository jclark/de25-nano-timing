// MCTC 0.3 (0.2 without the skew source). See interface.md for the bus protocol. Offsets in bytes,
// little-endian, one 32-bit word per access. Tick = one clk_f period.
// The sampler returns latency-corrected events on clk_f (sampler.md).
// ts_capture and ts_cal use the same stream before selection and division.
// Snapshot and periodic output have independent handshakes and do not use the FIFO.
//
//   00     ID                    R  0x4D435431 (MCT1)
//   04     INFO                  R  7:0 channels, 15:8 log₂ FIFO depth, 19:16 external reference count, 20 falling edges, 21 periodic output, 22 calibration, 23 skew source
//   08     FREQ                  R  Nominal counter frequency in Hz, 1 to 2³² − 1
//   0C     STATUS                R  0 LOCKED, 1 SWITCHING, 2 SWITCH_FAIL, 3 LOCK_LOST, 6:4 active reference, 7 NOW_FAILED, 8 MEASURED, 9 RESET, 28:16 FIFO level
//   10     CTRL                  RW 0 interrupt enable
//   14     CLEAR                 W  0 clear queue, accounting and sticky faults
//   18     ENABLE                RW Rising edge mask
//   1C     INTERNAL              R  Mask of channels internal to the device
//   20     NOW_LO                R  Take snapshot, return low word
//   24     NOW_HI                R  High word of that snapshot
//   28     EVT                   R  31 valid, 30 falling, 23:16 channel, 15:0 unsigned Q16 fraction of tick
//   2C     EVT_LO                R  Low word of popped tick
//   30     EVT_HI                R  High word of popped tick
//   34     CLKSEL                RW 2:0 requested reference
//   38     REFOK                 R  Bit k − 1 indicates reference k present
//   3C     FALLING               RW Falling edge mask
//   40–5C  MISSED                R  Eight words, four wrapping byte counters per word
//   60     REFINFO               R  One byte per external reference
//   64     REFFREQ               R  Common nominal external reference frequency in Hz
//   68     DIVMASK               R  Mask of channels with a divider
//   6C     PEROUT                RW Output control and status
//   70, 74 TARGET_LO, TARGET_HI  RW Output target, low word first
//   78, 7C WIDTH_LO, WIDTH_HI    RW Pulse width, low word first
//   80     VERSION               R  31:16 major, 15:0 minor, 0x00000003 with skew source, otherwise 0x00000002
//   84     IDLE                  R  Mask of channels acknowledged disabled
//   88     UNCERTAIN             R  Mask of channels whose missed counts may be incomplete
//   8C     CHSEL                 RW 4:0 channel for CHINFO and DIV
//   90     CHINFO                R  15:0 array length, 16 automatic calibration
//   94     DIV                   RW 23:0 divisor minus one for CHSEL
//   98     CAL                   RW 4:0 channel, 8 START, 9 BUSY, 10 DONE, 11 DEFAULT, 12 REPLACE
//   9C     CALBIN                RW 15:0 array index for CAL_LO, CAL_HI and CAL_COUNT
//   A0     CAL_COUNT             R  Number of calibration edges in the selected bin
//   A4,A8  CAL_LO, CAL_HI        RW Active value on read, staging on write, Q32 ns
//   AC–B8  CAL_NAME0..3         R  Calibration name, NUL padded, low byte first
//   BC     SKEW                  RW 0 enable skew source on the last channel, 1 fixed divider
// UNCERTAIN is zero here. The bounded clock ratio and Gray counters in
// ts_capture guarantee that the system side can recover each increment.
// PEROUT: 0 ARM, 1 EN, 2 BUSY, 3 FIRED, 4 LEVEL, 5 IE, 6 PEND (W1C
// alone), 23:16 COUNT. Write target and width only when disarmed and idle.
// Calibration releases the external source on the system clock,
// even if the counter stops.
/* verilator lint_off UNUSEDSIGNAL */ // address[1:0] and reserved fields
/* verilator lint_off SYNCASYNCNET */  // pll_locked: synchronised for STATUS, and the output's clear
module ts #(
    parameter int NCH = 17,
    parameter int FIFO_AW = 6,
    parameter int FREQ_HZ = 400_000_000,   // clk_f in Hz
    parameter logic [31:0] INTERNAL = 32'h0001_0000,
    parameter int BINS = 4,              // ordered intervals per tick on each channel
    parameter int NREF = 0,                  // references besides 0 (0: no clock control)
    parameter logic [31:0] REF_INFO = 32'd0, // REFINFO
    parameter int REF_HZ = 10_000_000,       // REFFREQ
    parameter logic [31:0] PRESCALE = 32'd0, // channels with a divider
    parameter int DIV_W = 24,
    parameter int NOW_TO = 256,              // system clocks a NOW_LO read waits at most
    parameter bit HAS_PEROUT = 1'b0,         // there is a periodic output
    parameter bit HAS_SKEW = 1'b0,           // skew signal on the last channel
    parameter bit AUTO_CAL = 1'b1,           // START and the input switch
    localparam int BIN_W = BINS > 1 ? $clog2(BINS) : 1
) (
    // System side
    input  logic            clk_s,
    input  logic            rst_s_n,
    input  logic [7:0]      avs_address,      // byte address
    input  logic            avs_read,
    input  logic            avs_write,
    input  logic [31:0]     avs_writedata,
    input  logic [3:0]      avs_byteenable,
    output logic [31:0]     avs_readdata,
    output logic            avs_readdatavalid,
    output logic            avs_waitrequest,
    // External calibration source
    output logic            cal_run,          // enable on clk_s
    output logic [1:0]      skew_mode,        // {fixed, run} on clk_s
    input  logic            cal_in,           // asynchronous data
    // Fast side
    input  logic            clk_f,            // counter clock, 0 degrees
    output logic [63:0]     cnt_f,
    output logic [NCH-1:0]  sample_data,      // after the calibration switch
    input  logic [NCH-1:0]  hit, falling,
    input  logic [63:0]     tick [NCH],
    input  logic [BIN_W-1:0] bin [NCH],
    input  logic            pll_locked,
    input  logic [NCH-1:0]  tin,
    output logic [63:0]     cnt_out,          // the counter, on clk_f, for the SMTG hubs
    output logic            pout,             // the periodic output, from a register on clk_f
    output logic            irq,              // on clk_s: enabled, and the FIFO not empty or the output's PEND
    // Clock controller (tsclk), on its own clock: outputs on clk_s, inputs synchronised here
    output logic [2:0]      clk_sel,          // the reference wanted: stable while clk_req passes
    output logic            clk_req,          // toggles to ask for a switch
    input  logic            clk_done,         // toggles when it is over
    input  logic [2:0]      clk_cur,
    input  logic            clk_fail,
    input  logic            clk_lost,         // the counter PLL lost its lock since the switch
    input  logic [6:0]      ref_ok,
    input  logic            ref_valid
);
    localparam logic [5:0] R_ENABLE = 6'h06, R_EVT = 6'h0a, R_CLKSEL = 6'h0d,
        R_FALLING = 6'h0f, R_CHSEL = 6'h23, R_CAL = 6'h26, R_CAL_COUNT = 6'h28,
        R_CAL_LO = 6'h29, R_CAL_HI = 6'h2a, R_CAL_NAME0 = 6'h2b, R_CAL_NAME1 = 6'h2c,
        R_CAL_NAME2 = 6'h2d, R_CAL_NAME3 = 6'h2e, R_SKEW = 6'h2f, R_INFO = 6'h01, R_VERSION = 6'h20;
    wire [5:0] reg_i = avs_address[7:2];
    logic [NCH-1:0] idle;
    logic [4:0] chsel, channel;
    logic [15:0] calbin;
    logic [31:0] evt, raw_data;
    logic [18:0] cal_count [BINS];
    logic ready, cal_busy, cal_done, busy, done, accept;
    logic skew_fault;
    wire [1:0] skew_readback;
    if (HAS_SKEW) begin : g_skew
        ts_skew u_skew (
            .clk_s, .rst_s_n, .healthy(ready && !skew_fault), .idle(idle[NCH-1]),
            .busy(busy || cal_busy),
            .wr(avs_write && reg_i == R_SKEW && avs_byteenable[0]),
            .data(avs_writedata[1:0]), .mode(skew_mode), .readback(skew_readback));
    end else begin : g_no_skew
        assign skew_mode = 0;
        assign skew_readback = 0;
    end
    wire [2:0] command = !skew_mode[0] && avs_write && reg_i == R_CAL &&
        &avs_byteenable[1:0] && (AUTO_CAL || !avs_writedata[8]) ?
        {avs_writedata[12:11], avs_writedata[8]} : 0;
    wire [4:0] requested = avs_writedata[4:0];
    wire [NCH-1:0] selected = NCH'(1) << requested;

    // The reservation outlives the oscillator burst. Preserve the other
    // channels' writes during both the burst and calculation.
    wire mask_write = busy && (reg_i == R_ENABLE || reg_i == R_FALLING);
    wire [31:0] raw_write_data = mask_write ? avs_writedata & ~(32'd1 << channel) : avs_writedata;
    wire raw_write = avs_write && !((busy || skew_mode[0]) && reg_i == R_CLKSEL) &&
        (reg_i != R_CAL || (accept && command == 1));

    ts_raw #(.NCH(NCH), .FIFO_AW(FIFO_AW), .FREQ_HZ(FREQ_HZ), .INTERNAL(INTERNAL), .BINS(BINS), .NREF(NREF), .REF_INFO(REF_INFO),
             .REF_HZ(REF_HZ), .PRESCALE(PRESCALE), .DIV_W(DIV_W), .NOW_TO(NOW_TO), .HAS_PEROUT(HAS_PEROUT),
             .AUTO_CAL(AUTO_CAL)) u_raw (
        .avs_write(raw_write), .avs_writedata(raw_write_data), .avs_readdata(raw_data), .*);

    logic [63:0] value;
    logic [15:0] fraction;
    ts_centers #(.NCH(NCH), .BINS(BINS), .FREQ_HZ(FREQ_HZ)) u_centers (
        .clk_s, .rst_s_n, .ready, .command, .requested, .idle(|(selected & idle)),
        .counting(cal_busy), .measured(cal_done), .counts(cal_count),
        .select_ch(avs_write && reg_i == R_CHSEL && avs_byteenable[0]),
        .wr_lo(avs_write && reg_i == R_CAL_LO && &avs_byteenable),
        .wr_hi(avs_write && reg_i == R_CAL_HI && &avs_byteenable),
        .data(avs_writedata), .chsel, .calbin,
        .pop(reg_i == R_EVT), .event_ch(evt[20:16]), .event_bin(evt[BIN_W-1:0]),
        .value, .fraction, .busy, .done, .accept, .channel);

    // RAM reads and raw_data sample the same pre-edge state. The AXI
    // adapter holds the complete response through any backpressure.
    logic [5:0] reply;
    logic [31:0] status;
    logic described, histogram;
    always_ff @(posedge clk_s) begin
        reply <= reg_i;
        described <= 32'(chsel) < NCH;
        status <= {21'd0, done, busy, 4'd0, channel};
        if (accept) histogram <= command == 1;
        if (!rst_s_n) histogram <= 0;
    end
    always_comb begin
        avs_readdata = raw_data;
        case (reply)
            R_INFO: if (HAS_SKEW) avs_readdata[23] = 1;
            R_VERSION: if (HAS_SKEW) avs_readdata = 3;
            R_SKEW: if (HAS_SKEW) avs_readdata = {30'd0, skew_readback};
            R_EVT: if (raw_data[31]) avs_readdata[15:0] = fraction;
            R_CAL: avs_readdata = status;
            R_CAL_COUNT: if (!histogram || !status[10]) avs_readdata = 0;
            R_CAL_LO: avs_readdata = value[31:0];
            R_CAL_HI: avs_readdata = value[63:32];
            R_CAL_NAME0: avs_readdata = described ? 32'h5f6e6962 : 0; // bin_
            R_CAL_NAME1: avs_readdata = described ? 32'h746e6563 : 0; // cent
            R_CAL_NAME2: avs_readdata = described ? 32'h00737265 : 0; // ers
            R_CAL_NAME3: avs_readdata = 0;
            default: ;
        endcase
    end
endmodule
/* verilator lint_on SYNCASYNCNET */
/* verilator lint_on UNUSEDSIGNAL */
