// MCTC 0.1. See interface.md for the bus protocol. Offsets in bytes,
// little-endian, one 32-bit word per access. Tick = one clk_f period.
// ts_decode compensates pipeline delay and identifies the interval
// ending at the first changed sample. ts_cal uses the same bin.
// The placement-sensitive input switch, ring and ts_capv instances stay
// here. ts_capture holds one record per channel for ts_fifo. Snapshot
// and periodic output have independent handshakes and do not use the FIFO.
//
//   00     ID                    R  0x4D435431 (MCT1)
//   04     INFO                  R  7:0 channels, 15:8 log₂ FIFO depth, 19:16 external reference count, 20 falling edges, 21 periodic output, 22 calibration
//   08     FREQ                  R  Nominal counter frequency in Hz, 1 to 2³² − 1
//   0C     STATUS                R  0 LOCKED, 1 SWITCHING, 2 SWITCH_FAIL, 3 LOCK_LOST, 6:4 active reference, 7 NOW_FAILED, 8 MEASURED, 9 RESET, 28:16 FIFO level
//   10     CTRL                  RW 0 interrupt enable
//   14     CLEAR                 W  0 clear queue, accounting and sticky faults
//   18     ENABLE                RW Rising edge mask
//   1C     INTERNAL              R  Mask of channels internal to the device
//   20     NOW_LO                R  Take snapshot, return low word
//   24     NOW_HI                R  High word of that snapshot
//   28     EVT                   R  31 valid, 30 falling, 23:16 channel, 15:0 bin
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
//   80     VERSION               R  31:16 major, 15:0 minor, 0x00000001
//   84     IDLE                  R  Mask of channels acknowledged disabled
//   88     UNCERTAIN             R  Mask of channels whose missed counts may be incomplete
//   8C     CHSEL                 RW 4:0 channel for CHINFO and DIV
//   90     CHINFO                R  15:0 B, 16 calibration available for this channel
//   94     DIV                   RW 23:0 divisor minus one for CHSEL
//   98     CAL                   RW 4:0 channel, 8 START on write, 9 BUSY, 10 DONE
//   9C     CALBIN                RW 15:0 bin for CAL_COUNT
//   A0     CAL_COUNT             R  Number of calibration edges in the selected bin
// UNCERTAIN is zero here. The bounded clock ratio and Gray counters in
// ts_capture guarantee that the system side can recover each increment.
// PEROUT: 0 ARM, 1 EN, 2 BUSY, 3 FIRED, 4 LEVEL, 5 IE, 6 PEND (W1C
// alone), 23:16 COUNT. Write target and width only when disarmed and idle.
// Calibration uses a gated ring as data. It always stops on the system
// clock, even if the counter stops.
/* verilator lint_off UNUSEDSIGNAL */ // address[1:0] and reserved fields
/* verilator lint_off SYNCASYNCNET */  // pll_locked: synchronised for STATUS, and the output's clear
module ts #(
    parameter int NCH = 17,
    parameter int FIFO_AW = 6,
    parameter int FREQ_HZ = 400_000_000,   // clk_f in Hz
    parameter logic [31:0] INTERNAL = 32'h0001_0000,
    parameter logic [31:0] CAP_B = 32'h0000_0000, // channels sampled by u_cap_b, the rest by u_cap_a
    parameter int NREF = 0,                  // references besides 0 (0: no clock control)
    parameter logic [31:0] REF_INFO = 32'd0, // REFINFO
    parameter int REF_HZ = 10_000_000,       // REFFREQ
    parameter logic [31:0] PRESCALE = 32'd0, // channels with a divider
    parameter int DIV_W = 24,
    parameter int NOW_TO = 256,              // system clocks a NOW_LO read waits at most
    parameter bit HAS_PEROUT = 1'b0          // there is a periodic output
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
    // Fast side
    input  logic            clk_f,            // counter clock, 0 degrees
    input  logic            clk_f90,          // same clock, 90 degrees
    input  logic            clk_a0,           // samplers only: 0 and (falling edge) 180 degrees
    input  logic            clk_a90,          // samplers only: 90 and (falling edge) 270 degrees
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
    localparam int MW = (NCH + 3) / 4;        // MISSED words
    initial assert (NCH >= 1 && NCH <= 32) else $fatal(1, "NCH must be 1 to 32");
    initial assert (NREF >= 0 && NREF <= 4) else $fatal(1, "NREF must be 0 to 4");
    localparam logic [NCH-1:0] PRE = NCH'(PRESCALE);

    // System side registers that the fast side reads (declared here, before their first use).
    logic [NCH-1:0] en_s = '0;            // ENABLE: rising edges
    logic [NCH-1:0] fall_s = '0;          // FALLING: falling edges
    logic [DIV_W-1:0] div_s [NCH];        // read by the fast side: written only while disabled
    initial for (int i = 0; i < NCH; i++) div_s[i] = '0;

    // ---------------------------------------------------------------- fast side
    logic [63:0] cnt_f = '0;
    always_ff @(posedge clk_f) cnt_f <= cnt_f + 64'd1;
    // A copy of the counter for the hubs (always equal to cnt_f), so that the path into the HPS
    // starts on registers of its own.
    logic [63:0] cnt_hub = '0;
    always_ff @(posedge clk_f) cnt_hub <= cnt_f + 64'd1;
    assign cnt_out = cnt_hub;

    // Calibration. Keep the switch as one cell per channel: the route AFTER the
    // switch, including where it branches to the four samplers, must be common to
    // real and calibration edges. The oscillator is data, never a clock.
    localparam int STEPS = 4;
    initial assert (FIFO_AW >= 1 && FIFO_AW <= 12);
    logic [NCH-1:0] cal_mux_s;
    logic cal_run_s;
    logic cal_ring;
`ifdef MCTC_RING
    // A gated inverter and 62 delay cells. Explicit LUTs so that synthesis
    // cannot collapse the delay line or remove the inversion in the feedback.
    wire [62:0] ring_node;
    tennm_lcell_comb #(.lut_mask(64'h4444444444444444), .dont_touch("on")) ring_gate (
        .dataa(ring_node[62]), .datab(cal_run_s), .combout(ring_node[0]));
    for (genvar j = 1; j <= 62; j++) begin : g_delay
        tennm_lcell_comb #(.lut_mask(64'hAAAAAAAAAAAAAAAA), .dont_touch("on")) delay_cell (
            .dataa(ring_node[j-1]), .combout(ring_node[j]));
    end
    assign cal_ring = ring_node[62];
`else
    // The simulation bench supplies asynchronous edges by forcing cal_ring.
    assign cal_ring = 1'b0;
`endif
    (* keep = 1 *) logic [NCH-1:0] sample_in;
    for (genvar i = 0; i < NCH; i++) begin : g_mux
        assign sample_in[i] = cal_mux_s[i] ? cal_ring : tin[i];
    end

    // Four-phase sampling. a*: one sample per phase, on the sampler clocks.
    localparam logic [NCH-1:0] IN_B = NCH'(CAP_B);
    localparam int NB = $countones(IN_B);
    localparam int NA = NCH - NB;
    // Position of channel ch within its group.
    function automatic int gpos(input int ch);
        int n = 0;
        for (int j = 0; j < ch; j++) if (IN_B[j] == IN_B[ch]) n++;
        return n;
    endfunction
    localparam int NBW = (NB > 0) ? NB : 1;
    logic [NCH-1:0] a0, a1, a2, a3;
    logic [NA-1:0]  da, qa0, qa1, qa2, qa3;
    logic [NBW-1:0] db, qb0, qb1, qb2, qb3;
    always_comb begin
        da = '0; db = '0;
        for (int i = 0; i < NCH; i++)
            if (IN_B[i]) db[gpos(i)] = sample_in[i]; else da[gpos(i)] = sample_in[i];
    end
    ts_capv #(.N(NA)) u_cap_a (.s0(clk_a0), .s90(clk_a90), .d(da),
                                .q0(qa0), .q1(qa1), .q2(qa2), .q3(qa3));
    if (NB > 0) begin : g_b
        ts_capv #(.N(NB)) u_cap_b (.s0(clk_a0), .s90(clk_a90), .d(db),
                                    .q0(qb0), .q1(qb1), .q2(qb2), .q3(qb3));
    end else begin : g_nob
        assign {qb0, qb1, qb2, qb3} = '0;
    end
    always_comb
        for (int i = 0; i < NCH; i++)
            if (IN_B[i]) begin
                a0[i] = qb0[gpos(i)]; a1[i] = qb1[gpos(i)];
                a2[i] = qb2[gpos(i)]; a3[i] = qb3[gpos(i)];
            end else begin
                a0[i] = qa0[gpos(i)]; a1[i] = qa1[gpos(i)];
                a2[i] = qa2[gpos(i)]; a3[i] = qa3[gpos(i)];
            end
    // ---------------------------------------------------------------- system side
    logic [1:0]     lock_m;
    // From the clock controller: a toggle (cd_*), and values set before it toggles, at the
    // latest together with it (*_m1, *_s). The toggle is used after three stages (cd_s), the
    // values after two: a value and the toggle that changed in the same clock of the
    // controller may reach their first stages one system clock apart, and the values are
    // still in place when the toggle is seen. The resync is done when cd_s changes, and a
    // switch shows as under way until the clock after it (cd_d), so no new snapshot or
    // event handshake can start in the clock the resync overwrites.
    logic           cd_m1 = 1'b0, cd_m2 = 1'b0, cd_s = 1'b0, cd_d = 1'b0;
    logic [2:0]     cur_m1 = '0, cur_s = '0;
    logic           fail_m1 = 1'b0, fail_s = 1'b0;
    logic [6:0]     rok_m1 = '0, rok_s = '0;
    logic [1:0]     cst_m1 = '0, cst_s = '0;  // {ref_valid, clk_lost}
    logic [2:0]     cur_l = '0;           // the reference and failure of the last switch to end
    logic           fail_l = 1'b0;
    always_ff @(posedge clk_s) begin
        lock_m <= {lock_m[0], pll_locked};
        cd_m1 <= clk_done; cd_m2 <= cd_m1; cd_s <= cd_m2; cd_d <= cd_s;
        cur_m1 <= clk_cur;   cur_s <= cur_m1;
        fail_m1 <= clk_fail; fail_s <= fail_m1;
        rok_m1 <= ref_ok;    rok_s <= rok_m1;
        cst_m1 <= {ref_valid, clk_lost}; cst_s <= cst_m1;
    end

    logic [2:0]  clksel = '0;
    logic        creq = 1'b0;             // never reset: in step with the controller's done
    // A reset cannot retract a toggle already crossing to tsclk. Finish
    // that request first and keep SWITCHING set through the return to 0.
    logic restore = 0;
    wire outstanding = creq != cd_d;
    wire clk_busy = restore || outstanding;   // until after the resync (cd_d != cd_s)
    wire         resync = (cd_d != cd_s);
    assign clk_sel = clksel;
    assign clk_req = creq;
    logic [31:0] rdata;
    logic        irq_en;

    wire [5:0] reg_i = avs_address[7:2];
    localparam logic [5:0] R_ID = 6'h00, R_INFO = 6'h01, R_FREQ = 6'h02, R_STATUS = 6'h03,
        R_CTRL = 6'h04, R_CLEAR = 6'h05, R_ENABLE = 6'h06, R_INTERNAL = 6'h07,
        R_NOW_LO = 6'h08, R_NOW_HI = 6'h09, R_EVT = 6'h0a, R_EVT_LO = 6'h0b, R_EVT_HI = 6'h0c,
        R_CLKSEL = 6'h0d, R_REFOK = 6'h0e, R_FALLING = 6'h0f,
        R_MISSED = 6'h10,                 // R_MISSED + k, k < 8
        R_REFINFO = 6'h18, R_REFFREQ = 6'h19, R_DIVMASK = 6'h1a,
        R_PEROUT = 6'h1b, R_PT_LO = 6'h1c, R_PT_HI = 6'h1d, R_PW_LO = 6'h1e, R_PW_HI = 6'h1f,
        R_VERSION = 6'h20, R_IDLE = 6'h21, R_UNCERTAIN = 6'h22, R_CHSEL = 6'h23,
        R_CHINFO = 6'h24, R_DIV = 6'h25, R_CAL = 6'h26, R_CALBIN = 6'h27, R_CAL_COUNT = 6'h28;
    wire rd_now = avs_read && reg_i == R_NOW_LO;
    wire rd_evt = avs_read && reg_i == R_EVT;
    wire clear  = avs_write && reg_i == R_CLEAR && avs_byteenable[0] && avs_writedata[0];

    // Honour byte strobes on mask and data registers.
    logic [31:0] en_mask;
    always_comb for (int b = 0; b < 4; b++) en_mask[8*b +: 8] = {8{avs_byteenable[b]}};

    logic [NCH-1:0] hit, falling, edg_f, req_s, ack_s, idle, cal_mask;
    logic [3:0] miss [NCH];
    logic [4:0] chsel;
    logic [15:0] calbin;
    logic reset_seen = 1, lost = 0, was_locked = 0, was_lost = 0;
    wire lost_now = !clk_busy && ((was_locked && !lock_m[1]) || (cst_s[0] && !was_lost));
    logic [63:0] tick [NCH];
    logic [1:0] bin [NCH];
    logic [65:0] ts_f [NCH];
    logic [7:0] missed [NCH];
    logic [FIFO_AW:0] level;
    logic empty, now_bad, pending, cal_busy, cal_done;
    logic [31:0] evt, now_lo, now_hi, pout_status;
    logic [63:0] evt_ts, pt_s, pw_s;
    logic [4:0] cal_ch;
    logic [18:0] cal_count [STEPS];

    ts_decode #(.NCH(NCH)) u_decode (
        .clk_f, .clk_f90, .a0, .a1, .a2, .a3, .hit, .falling, .cnt_f, .tick, .bin);

    ts_capture #(.NCH(NCH), .DIV_W(DIV_W), .PRE(PRE)) u_capture (
        .clk_f, .clk_s, .rst_s_n, .en_s, .fall_s, .ack_s, .hit, .falling, .div_s,
        .tick, .bin, .ts_f, .edg_f, .req_s, .idle, .miss);

    ts_fifo #(.NCH(NCH), .FIFO_AW(FIFO_AW)) u_fifo (
        .clk_s, .rst_s_n, .clear, .clk_busy, .resync, .rd_evt,
        .req_s, .edg_f, .miss, .ts_f, .ack_s, .missed, .level, .empty, .evt, .evt_ts);

    ts_snapshot #(.NOW_TO(NOW_TO)) u_snapshot (
        .clk_s, .clk_f, .rst_s_n, .clk_busy, .clear, .rd_now,
        .tick(cnt_f), .avs_waitrequest, .now_bad, .now_lo, .now_hi);

    ts_cal #(.NCH(NCH), .STEPS(STEPS)) u_cal (
        .clk_s, .clk_f, .rst_s_n, .clk_busy, .locked(lock_m[1]),
        .start(avs_write && reg_i == R_CAL && &avs_byteenable[1:0] && avs_writedata[8]),
        .cal_wch(avs_writedata[4:0]), .idle, .hit, .falling, .bin,
        .cal_mux_s, .cal_mask, .cal_run_s, .cal_busy, .cal_done, .cal_ch, .cal_count);

    ts_perout #(.HAS_PEROUT(HAS_PEROUT)) u_perout (
        .clk_s, .clk_f, .rst_s_n, .pll_locked, .locked(lock_m[1]), .clk_busy,
        .wr_ctrl(avs_write && reg_i == R_PEROUT && avs_byteenable[0]),
        .wr_pt_lo(avs_write && reg_i == R_PT_LO), .wr_pt_hi(avs_write && reg_i == R_PT_HI),
        .wr_pw_lo(avs_write && reg_i == R_PW_LO), .wr_pw_hi(avs_write && reg_i == R_PW_HI),
        .avs_writedata, .en_mask, .pt_s, .pw_s, .status(pout_status), .pending, .pout);

    always_ff @(posedge clk_s) begin
        avs_readdatavalid <= avs_read && !avs_waitrequest;
        avs_readdata      <= rdata;

        // A counter clock switch: asked for by a write to CLKSEL. When it is over the fast
        // side has been stopped and started again: take whatever it now holds as taken.
        if (!rst_s_n) begin
            restore <= NREF > 0 && (outstanding || clksel != 0 || fail_l || cur_l != 0);
        end else if (restore && !outstanding) begin
            restore <= 0;
            clksel <= 0;
            creq <= ~creq;
        end else if (avs_write && reg_i == R_CLKSEL && avs_byteenable[0] && NREF > 0 && !clk_busy
            && !cal_busy && !pout_status[1] && !(|en_s) && !(|fall_s)
            && (!lock_m[1] || &idle) && avs_writedata[2:0] <= 3'(NREF)) begin
            clksel <= avs_writedata[2:0];
            creq   <= ~creq;
        end
        if (resync) begin
            cur_l  <= cur_s;
            fail_l <= fail_s;
        end

        was_locked <= lock_m[1];
        was_lost <= cst_s[0];
        if (clear) begin
            reset_seen <= 0;
            lost <= 0;
        end
        if (lost_now) lost <= 1;
        if (!rst_s_n) begin
            reset_seen <= 1;
            lost <= 0;
            chsel <= '0;
            calbin <= '0;
            en_s <= '0;
            fall_s <= '0;
            irq_en <= 1'b0;
            irq <= 1'b0;
            avs_readdatavalid <= 1'b0;
            for (int i = 0; i < NCH; i++) div_s[i] <= '0;
        end else begin
            if (avs_write && reg_i == R_CHSEL && avs_byteenable[0])
                chsel <= avs_writedata[4:0];
            if (avs_write && reg_i == R_CALBIN)
                calbin <= (calbin & ~en_mask[15:0]) | (avs_writedata[15:0] & en_mask[15:0]);
            if (avs_write && reg_i == R_CTRL && avs_byteenable[0])
                irq_en <= avs_writedata[0];
            if (avs_write && reg_i == R_ENABLE)
                en_s <= NCH'((32'(en_s) & ~en_mask) | (avs_writedata & en_mask)) & ~cal_mask;
            if (avs_write && reg_i == R_FALLING)
                fall_s <= NCH'((32'(fall_s) & ~en_mask) | (avs_writedata & en_mask)) & ~cal_mask;
            for (int i = 0; i < NCH; i++)
                if (PRE[i] && idle[i] && avs_write && reg_i == R_DIV && chsel == 5'(i))
                    div_s[i] <= DIV_W'((32'(div_s[i]) & ~en_mask) | (avs_writedata & en_mask));
            irq <= irq_en && (!empty || pending);
        end
    end

    // Read data, registered with avs_readdatavalid one clock after the read is accepted.
    logic [31:0] missed_w [MW];
    always_comb begin
        for (int k = 0; k < MW; k++) begin
            missed_w[k] = '0;
            for (int j = 0; j < 4; j++)
                if (4 * k + j < NCH) missed_w[k][8*j +: 8] = missed[4 * k + j];
        end
    end
    always_comb begin
        rdata = 32'd0;
        case (reg_i)
            R_ID:       rdata = 32'h4D43_5431;
            R_INFO:     rdata = {9'd0, 1'b1, HAS_PEROUT, 1'b1, 4'(NREF), 8'(FIFO_AW), 8'(NCH)};
            R_FREQ:     rdata = 32'(FREQ_HZ);
            R_STATUS:   rdata = {3'd0, 13'(level), 6'd0, reset_seen, NREF == 0 || cst_s[1],
                                 now_bad, cur_l, lost || lost_now, fail_l, clk_busy, lock_m[1]};
            R_CLKSEL:   rdata = {29'd0, clksel};
            R_REFOK:    rdata = 32'(rok_s) & 32'((64'd1 << NREF) - 1);
            R_REFINFO:  rdata = REF_INFO;
            R_REFFREQ:  rdata = (NREF > 0) ? 32'(REF_HZ) : 32'd0;
            R_DIVMASK:  rdata = 32'(PRE);
            R_PEROUT:   rdata = pout_status;
            R_PT_LO:    rdata = pt_s[31:0];
            R_PT_HI:    rdata = pt_s[63:32];
            R_PW_LO:    rdata = pw_s[31:0];
            R_PW_HI:    rdata = pw_s[63:32];
            R_VERSION:  rdata = 32'd1;
            R_IDLE:     rdata = 32'(idle);
            R_UNCERTAIN:rdata = '0;
            R_CHSEL:    rdata = 32'(chsel);
            R_CHINFO:   if (32'(chsel) < NCH) rdata = {15'd0, 1'b1, 16'(STEPS)};
            R_DIV:      for (int i = 0; i < NCH; i++)
                            if (PRE[i] && chsel == 5'(i)) rdata = 32'(div_s[i]);
            R_CALBIN:   rdata = 32'(calbin);
            R_CAL_COUNT: for (int k = 0; k < STEPS; k++)
                            if (cal_done && calbin == 16'(k)) rdata = 32'(cal_count[k]);
            R_CAL:      rdata = {21'd0, cal_done, cal_busy, 4'd0, cal_ch};
            R_CTRL:     rdata = {31'd0, irq_en};
            R_ENABLE:   rdata = 32'(en_s);
            R_FALLING:  rdata = 32'(fall_s);
            R_INTERNAL: rdata = INTERNAL & 32'((64'd1 << NCH) - 1);
            R_NOW_LO:   rdata = now_lo;
            R_NOW_HI:   rdata = now_hi;
            R_EVT:      rdata = evt;
            R_EVT_LO:   rdata = evt_ts[31:0];
            R_EVT_HI:   rdata = evt_ts[63:32];
            default: begin
                for (int k = 0; k < MW; k++)
                    if (reg_i == R_MISSED + 6'(k)) rdata = missed_w[k];
            end
        endcase
    end
endmodule
/* verilator lint_on SYNCASYNCNET */
/* verilator lint_on UNUSEDSIGNAL */

// N inputs' four samplers each: 0 and 180 degrees on s0's two edges, 90 and 270 on s90's. A module
// of its own so that the .qsf can place a group of channels next to their pins (a LAB takes two
// clock signals at most, so the group needs two LABs at least: s0's registers and s90's).
/* verilator lint_off DECLFILENAME */
module ts_capv #(parameter int N = 1) (
    input  logic         s0,
    input  logic         s90,
    input  logic [N-1:0] d,
    output logic [N-1:0] q0,
    output logic [N-1:0] q1,
    output logic [N-1:0] q2,
    output logic [N-1:0] q3
);
    (* preserve *) logic [N-1:0] r0 = '0, r1 = '0, r2 = '0, r3 = '0;
    always_ff @(posedge s0)  r0 <= d;     //   0 degrees
    always_ff @(posedge s90) r1 <= d;     //  90 degrees
    always_ff @(negedge s0)  r2 <= d;     // 180 degrees
    always_ff @(negedge s90) r3 <= d;     // 270 degrees
    assign q0 = r0, q1 = r1, q2 = r2, q3 = r3;
endmodule
/* verilator lint_on DECLFILENAME */
