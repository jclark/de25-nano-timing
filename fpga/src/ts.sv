// Timestamper: timestamps edges (rising, falling or both, chosen for each channel) on NCH
// inputs against a free-running 64-bit counter on a fast clock, and hands them to Linux through
// a FIFO behind Avalon-MM registers on the system clock.
//
// Fast side (clk_f, 400 MHz from its own PLL): the counter; per channel a four-phase sampler,
// edge detect and a timestamp register. A captured timestamp is held until the system
// side has taken it (toggle handshake); an edge that arrives while its channel is still held is
// counted as missed. The counter also goes out (cnt_out) to the SMTG hubs.
//
// Four-phase capture: each input is sampled four times a period, at 0, 90, 180 and 270 degrees,
// by four flip-flops (in ts_capv, two instances: u_cap_a for the channels not in CAP_B, u_cap_b
// for those in it, so that the .qsf can give each group a placement region near its pins) on two
// sampler clocks (clk_a0, clk_a90: copies of clk_f and clk_f90 from the same PLL with nothing else
// on them), both edges of each. The samples are moved into clk_f's domain with no hop shorter
// than 180 degrees (270 -> 90 -> 0, 180 -> 0, 90 -> 0), go through two more stages, and the
// four of one period give the edge's quarter: q = number of 0 samples. An edge is a period whose
// last (270 degree) sample is 1 after one whose last sample was 0, so a sample that resolved the
// wrong way near the edge can move the timestamp by a quarter but never makes two edges.
// Timestamps, NOW and cnt_out are all in quarter periods (625 ps): 4 x counter + quarter.
// A falling edge is the same with every sample inverted: a period whose last sample is 0 after
// one whose last sample was 1, its quarter the number of 1 samples. Channel n timestamps rising
// edges while ENABLE[n] is set and falling edges while FALLING[n] is set (both: every edge), and
// EVT[8] says which an event is. The channel holds one timestamp at a time, of either edge: an
// edge that follows another before the system side has taken the first (a few system clocks) is
// missed.
// System side (clk_s): takes held timestamps into a FIFO, one per clock, lowest channel first;
// while the FIFO is full nothing is taken, so a full FIFO shows as missed edges, never as
// wrong data.
//
// Interrupt: irq is a level, high while CTRL[0] is set and either the FIFO holds an event or
// the periodic output's interrupt is enabled and pending (PEROUT's IE and PEND); registered on
// clk_s. Reading EVT until it returns not valid, and clearing PEND, lower it.
//
// Dividers: a channel in PRESCALE (one with a 10 MHz reference on it) timestamps only every Nth
// edge of those it timestamps, N = DIV[n] + 1: the first edge after it is enabled, then every
// Nth. A write to DIV while the channel is enabled (in ENABLE or FALLING) is ignored. Edges
// between are not missed edges.
//
// Counter clock: with NREF > 0 the counter's PLL takes one of references 0 to NREF (0: made from
// the board's own oscillator; 1 to NREF: 10 MHz inputs), switched by a clock controller (tsclk)
// on another clock. Writing CLKSEL asks for a switch; while it runs the counter clock stops
// (the PLL is held in reset), then runs from the new reference. The counter's value is then
// meaningless; no timestamp is taken into the FIFO during the switch, and the ones still held
// at its end are dropped and counted as missed: switch before using the clock, then CLEAR.
//
// Periodic output (HAS_PEROUT): one output, pout, driven from a register on clk_f. The
// driver writes a target (PEROUT_T, timestamp units) and a width (PEROUT_W) and arms it; armed
// and enabled, pout rises on the clock edge that loads the target's value into the counter
// (target / 4: the low two bits are ignored, so the edge is on a grid of 4 units), once per
// arming, and falls target + width later (width / 4 counter clocks, 4 at least). The
// comparisons are pipelined, against a second counter that runs 3 ahead, so they cost no delay.
// The fall uses a copy of target + width taken at the rise, so the next target can be written
// while pout is high. When it fires the output disarms itself (FIRED, COUNT). Writing ARM 0
// cancels a pulse that has not begun and leaves one that has; BUSY is then set until the counter
// side has followed (it needs the counter clock running), and no pulse begins after BUSY has
// cleared. The target and the width can be
// written only while the output is neither armed nor busy. Clearing EN puts pout low within a
// few counter clocks; so does a counter clock switch, which also disarms; and pout is low
// whenever the counter PLL is not locked (asynchronously: the counter clock may have stopped).
// A target the counter has passed never fires. The output has an interrupt of its own: each
// pulse's beginning sets PEND, which raises irq while IE is set, with no channel and no FIFO
// entry used.
//
// Calibration: one disabled channel at a time. Substitute a gated ring oscillator at the
// common input of its four samplers, count rising edges by step before the divider, then
// restore the input. Other channels, the reference clock and the FIFO are undisturbed.
// CAL_COUNT indexes the step AFTER subtracting the pipeline delay of 17: a first high at
// phase 1 ends step 0, and a first high at phase 0 ends step 3 of the preceding period.
//
// NOW_LO never holds the bus for long: if the counter side has not answered a snapshot within
// NOW_TO system clocks (a stopped counter clock, or a switch under way), the read returns all
// ones (NOW_HI too), a value the counter never reaches, and STATUS[7] is set.
//
// Registers (byte offsets, 32 bits, little endian; every access one 32-bit word):
//   0x00 ID        ro  0x4D435443 ("MCTC")
//   0x04 INFO      ro  [7:0] NCH, [15:8] log2 FIFO depth, [19:16] NREF, [20] 1: falling edges can
//                      be timestamped (FALLING, EVT[8]); other bits 0
//   0x08 FREQ      ro  timestamp units per second: 4 x the counter clock (1600000000), whatever
//                      the reference
//   0x0C STATUS    ro  [0] counter PLL locked, [1] counter clock switch under way, [2] the last
//                      switch failed (the reference was not present or the PLL did not lock;
//                      the counter clock is then on CLKCUR), [3] the counter PLL has lost its
//                      lock since the last switch, [6:4] CLKCUR: the reference the counter clock
//                      is on, [7] a NOW_LO read has failed since the last CLEAR, [15:8] FIFO
//                      level, [16] the references have been measured (REFOK is meaningful).
//                      [2] and [6:4] are those of the last switch to end: they do not change
//                      while one is under way.
//   0x10 CTRL      rw  [0] interrupt enable
//   0x14 CLEAR     wo  write 1 in [0]: empty the FIFO, zero every missed count, clear
//                      STATUS[7] (reads 0)
//   0x18 ENABLE    rw  [NCH-1:0] channel enables: bit n, channel n timestamps rising edges
//   0x1C INTERNAL  ro  bit n: channel n is internal, not on a header
//   0x20 NOW_LO    ro  reading it takes a snapshot of the counter (the read waits for it) and
//                      returns bits 31:0; NOW_HI then returns bits 63:32 of the same snapshot.
//                      All ones: no snapshot (see above).
//   0x24 NOW_HI    ro
//   0x28 EVT       ro  reading it takes the oldest event off the FIFO: [31] valid (0: FIFO was
//                      empty), [8] 1: a falling edge, [7:0] channel; EVT_LO and EVT_HI then
//                      hold its timestamp
//   0x2C EVT_LO    ro
//   0x30 EVT_HI    ro
//   0x34 CLKSEL    rw  [2:0] write: switch the counter clock to this reference (ignored while a
//                      switch is under way, or if above NREF); read: the last written
//   0x38 REFOK     ro  bit k-1: reference k is present (a steady 10 MHz, measured every 10 ms)
//   0x3C FALLING   rw  [NCH-1:0] bit n: channel n timestamps falling edges; written as ENABLE
//   0x40+4k MISSED[k] ro  missed-edge counts of channels 4k..4k+3, 8 bits each, lowest channel
//                      in [7:0], wrapping
//   0x60 REFINFO   ro  byte k-1 for reference k: [4:0] the channel it is on, [7:6] its kind
//                      (1: an external input, 2: an oscillator input); 0: none
//   0x64 REFFREQ   ro  the references' nominal frequency in Hz (10000000)
//   0x68 DIVMASK   ro  bit n: channel n has a divider (PRESCALE)
//   0x6C PEROUT    rw  the periodic output (reads 0 if there is none). Write: [0] ARM (1: arm,
//                      taken only with EN, with neither ARM nor BUSY set and no switch under way;
//                      0: disarm), [1] EN (0: output low, disarmed), [5] IE (the output's
//                      interrupt enabled), [6] write 1 to clear PEND: such a write does that and
//                      nothing else ([0], [1] and [5] are ignored). Read: [0] ARM, [1] EN,
//                      [2] BUSY: disarmed, and the counter side has not yet followed, [3] FIRED:
//                      a pulse has begun since ARM was last set, [4] the output's level, [5] IE,
//                      [6] PEND: a pulse has begun since PEND was last cleared (a pulse that
//                      begins as it is cleared sets it again; clear while EN is clear),
//                      [12:8] 0, [23:16] COUNT: pulses begun, wrapping, [31] 1: there is an
//                      output
//   0x70 PEROUT_T_LO rw  the target: the counter value (timestamp units) at which the output
//   0x74 PEROUT_T_HI rw  rises; a write is ignored while ARM or BUSY is set
//   0x78 PEROUT_W_LO rw  the width: how long the output stays high (timestamp units); as
//   0x7C PEROUT_W_HI rw  PEROUT_T
//   0x80+4n DIV[n] rw  n < 21: [DIV_W-1:0] channel n's divider, N - 1 (DIV_DEF after reset); 0 for a
//                      channel without one; written byte by byte; ignored while enabled
//   0xD4 CAL       rw  write [8] START with [4:0] channel (both bytes enabled). Ignored if
//                      BUSY, invalid, enabled, switching clocks or unlocked. Read [4:0] channel,
//                      [9] BUSY (its enables are held off), [10] DONE (counts valid until next
//                      start or reset), [19:16] number of steps (4). Loss of lock or a clock
//                      switch aborts a burst without DONE.
//   0xD8+4k CAL_COUNT[k] ro  rising edges in step k of the last completed burst, k = 0..3
//   other offsets read 0.
// A timestamp is 16 to 17 quarters (10.0 to 10.6 ns) later than the edge's (rising or falling)
// arrival at the samplers, on the counter's own scale (value 4k from the clock edge that loads k, as NOW and the
// hubs see it): a constant delay, the same on every channel. (The bench's form: 20 + the number
// of sampling instants, every quarter period from the first clock edge, before the edge.)
/* verilator lint_off UNUSEDSIGNAL */  // address[1:0], most write data bits, now_s[31:0]
/* verilator lint_off SYNCASYNCNET */  // pll_locked: synchronised for STATUS, and the output's clear
module ts #(
    parameter int NCH = 17,
    parameter int FIFO_AW = 6,
    parameter int FREQ_HZ = 1_600_000_000,   // timestamp units per second: 4 x clk_f
    parameter logic [31:0] INTERNAL = 32'h0001_0000,
    parameter logic [31:0] CAP_B = 32'h0000_0000, // channels sampled by u_cap_b, the rest by u_cap_a
    parameter int NREF = 0,                  // references besides 0 (0: no clock control)
    parameter logic [31:0] REF_INFO = 32'd0, // REFINFO
    parameter int REF_HZ = 10_000_000,       // REFFREQ
    parameter logic [31:0] PRESCALE = 32'd0, // channels with a divider
    parameter int DIV_W = 24,
    parameter int DIV_DEF = 9_999_999,       // a divider's value after reset: 1 Hz from 10 MHz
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
    output logic [63:0]     cnt_out,          // the counter x 4, on clk_f, for the SMTG hubs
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
    initial assert (NREF >= 0 && NREF <= 7) else $fatal(1, "NREF must be 0 to 7");
    localparam logic [NCH-1:0] PRE = NCH'(PRESCALE);

    // System side registers that the fast side reads (declared here, before their first use).
    logic [NCH-1:0] en_s = '0;            // ENABLE: rising edges
    logic [NCH-1:0] fall_s = '0;          // FALLING: falling edges
    logic [DIV_W-1:0] div_s [NCH];        // read by the fast side: written only while disabled
    initial for (int i = 0; i < NCH; i++) div_s[i] = PRE[i] ? DIV_W'(DIV_DEF) : '0;

    // ---------------------------------------------------------------- fast side
    logic [63:0] cnt_f = '0;
    always_ff @(posedge clk_f) cnt_f <= cnt_f + 64'd1;
    // A copy of the counter for the hubs (always equal to cnt_f), so that the path into the HPS
    // starts on registers of its own; in timestamp units (quarter periods).
    logic [61:0] cnt_hub = '0;
    always_ff @(posedge clk_f) cnt_hub <= cnt_f[61:0] + 62'd1;
    assign cnt_out = {cnt_hub, 2'b00};

    // Calibration. Keep the switch as one cell per channel: the route AFTER the
    // switch, including where it branches to the four samplers, must be common to
    // real and calibration edges. The oscillator is data, never a clock.
    localparam int STEPS = 4;
    initial assert ((PRESCALE >> 21) == 0) else $fatal(1, "DIV would overlap CAL");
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

    // Four-phase sampling (see the header). a*: one sample per phase, on the sampler clocks.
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
    wire         clk_busy = (creq != cd_d);   // until after the resync (cd_d != cd_s)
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
        R_DIV = 6'h20, R_CAL = 6'h35, R_CAL_COUNT = 6'h36;
    wire rd_now = avs_read && reg_i == R_NOW_LO;
    wire rd_evt = avs_read && reg_i == R_EVT;
    wire clear  = avs_write && reg_i == R_CLEAR && avs_byteenable[0] && avs_writedata[0];

    // ENABLE written byte by byte as the byte enables say.
    logic [31:0] en_mask;
    always_comb for (int b = 0; b < 4; b++) en_mask[8*b +: 8] = {8{avs_byteenable[b]}};


    logic [NCH-1:0] hit, falling, edg_f, req_s, ack_s, miss, cal_mask;
    logic [1:0] phase [NCH];
    logic [63:0] ts_f [NCH];
    logic [7:0] missed [NCH];
    logic [FIFO_AW:0] level;
    logic empty, now_bad, pending, cal_busy, cal_done;
    logic [31:0] evt, now_lo, now_hi, pout_status;
    logic [63:0] evt_ts, pt_s, pw_s;
    logic [4:0] cal_ch;
    logic [18:0] cal_count [STEPS];

    ts_decode #(.NCH(NCH)) u_decode (
        .clk_f, .clk_f90, .a0, .a1, .a2, .a3, .hit, .falling, .phase);

    ts_capture #(.NCH(NCH), .DIV_W(DIV_W), .PRE(PRE)) u_capture (
        .clk_f, .clk_s, .en_s, .fall_s, .ack_s, .hit, .falling, .div_s,
        .tick(cnt_f[61:0]), .phase, .ts_f, .edg_f, .req_s, .miss);

    ts_fifo #(.NCH(NCH), .FIFO_AW(FIFO_AW)) u_fifo (
        .clk_s, .rst_s_n, .clear, .clk_busy, .resync, .rd_evt,
        .req_s, .edg_f, .miss, .ts_f, .ack_s, .missed, .level, .empty, .evt, .evt_ts);

    ts_snapshot #(.NOW_TO(NOW_TO)) u_snapshot (
        .clk_s, .clk_f, .rst_s_n, .clk_busy, .clear, .rd_now,
        .tick(cnt_f[61:0]), .avs_waitrequest, .now_bad, .now_lo, .now_hi);

    ts_cal #(.NCH(NCH), .STEPS(STEPS)) u_cal (
        .clk_s, .clk_f, .rst_s_n, .clk_busy, .locked(lock_m[1]),
        .start(avs_write && reg_i == R_CAL && &avs_byteenable[1:0] && avs_writedata[8]),
        .cal_wch(avs_writedata[4:0]), .en_s, .fall_s, .hit, .falling, .phase,
        .cal_mux_s, .cal_mask, .cal_run_s, .cal_busy, .cal_done, .cal_ch, .cal_count);

    ts_perout #(.HAS_PEROUT(HAS_PEROUT)) u_perout (
        .clk_s, .clk_f, .rst_s_n, .pll_locked, .clk_busy,
        .wr_ctrl(avs_write && reg_i == R_PEROUT && avs_byteenable[0]),
        .wr_pt_lo(avs_write && reg_i == R_PT_LO), .wr_pt_hi(avs_write && reg_i == R_PT_HI),
        .wr_pw_lo(avs_write && reg_i == R_PW_LO), .wr_pw_hi(avs_write && reg_i == R_PW_HI),
        .avs_writedata, .en_mask, .pt_s, .pw_s, .status(pout_status), .pending, .pout);

    always_ff @(posedge clk_s) begin
        avs_readdatavalid <= avs_read && !avs_waitrequest;
        avs_readdata      <= rdata;

        // A counter clock switch: asked for by a write to CLKSEL. When it is over the fast
        // side has been stopped and started again: take whatever it now holds as taken.
        if (avs_write && reg_i == R_CLKSEL && avs_byteenable[0] && NREF > 0 && !clk_busy
            && avs_writedata[2:0] <= 3'(NREF)) begin
            clksel <= avs_writedata[2:0];
            creq   <= ~creq;
        end
        if (resync) begin
            cur_l  <= cur_s;
            fail_l <= fail_s;
        end

        if (!rst_s_n) begin
            en_s <= '0;
            fall_s <= '0;
            irq_en <= 1'b0;
            irq <= 1'b0;
            avs_readdatavalid <= 1'b0;
            for (int i = 0; i < NCH; i++) div_s[i] <= PRE[i] ? DIV_W'(DIV_DEF) : '0;
        end else begin
            if (avs_write && reg_i == R_CTRL && avs_byteenable[0])
                irq_en <= avs_writedata[0];
            if (avs_write && reg_i == R_ENABLE)
                en_s <= NCH'((32'(en_s) & ~en_mask) | (avs_writedata & en_mask)) & ~cal_mask;
            if (avs_write && reg_i == R_FALLING)
                fall_s <= NCH'((32'(fall_s) & ~en_mask) | (avs_writedata & en_mask)) & ~cal_mask;
            for (int i = 0; i < NCH; i++)
                if (PRE[i] && !en_s[i] && !fall_s[i] && avs_write && reg_i == R_DIV + 6'(i))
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
            R_ID:       rdata = 32'h4D43_5443;
            R_INFO:     rdata = {11'd0, 1'b1, 4'(NREF), 8'(FIFO_AW), 8'(NCH)};
            R_FREQ:     rdata = 32'(FREQ_HZ);
            R_STATUS:   rdata = {15'd0, cst_s[1], 8'(level), now_bad, cur_l, cst_s[0], fail_l, clk_busy, lock_m[1]};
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
            R_CAL:      rdata = {12'd0, 4'(STEPS), 5'd0, cal_done, cal_busy, 4'd0, cal_ch};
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
                for (int i = 0; i < NCH; i++)
                    if (PRE[i] && reg_i == R_DIV + 6'(i)) rdata = 32'(div_s[i]);
                for (int k = 0; k < STEPS; k++)
                    if (reg_i == R_CAL_COUNT + 6'(k)) rdata = 32'(cal_count[k]);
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
