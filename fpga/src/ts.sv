// Timestamper: timestamps edges (rising, falling or both, chosen for each channel) on NCH
// inputs against a free-running 64-bit counter on a fast clock, and hands them to Linux through
// a FIFO behind Avalon-MM registers on the system clock.
//
// Fast side (clk_f, 500 MHz from its own PLL): the counter; per channel a four-phase sampler,
// edge detect and a timestamp register. A captured timestamp is held until the system
// side has taken it (toggle handshake); an edge that arrives while its channel is still held is
// counted as missed. The counter also goes out (cnt_out) to the SMTG hubs.
//
// Four-phase capture: each input is sampled four times a period, at 0, 90, 180 and 270 degrees,
// by four flip-flops (in ts_capv, two instances: u_cap_a for the channels not in CAP_B, u_cap_b
// for those in it, so that the .qsf can give each group a placement region near its pins) on two
// sampler clocks clk_a0 and clk_a90 from the same PLL, both edges of each. Move the
// 270 degree sample via 180 and 112.5 degrees, the 180 degree sample via 112.5 degrees.
// Only alignment uses the 112.5 degree clock. The
// four of one period give the edge's quarter: q = number of 0 samples. An edge is a period whose
// last (270 degree) sample is 1 after one whose last sample was 0, so a sample that resolved the
// wrong way near the edge can move the timestamp by a quarter but never makes two edges.
// Timestamps, NOW and cnt_out are all in quarter periods (500 ps): 4 x counter + quarter.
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
//   0x08 FREQ      ro  timestamp units per second: 4 x the counter clock (2000000000), whatever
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
// A timestamp is 16 to 17 quarters (8.0 to 8.5 ns) later than the edge's (rising or falling)
// arrival at the samplers, on the counter's own scale (value 4k from the clock edge that loads k, as NOW and the
// hubs see it): a constant delay, the same on every channel. (The bench's form: 20 + the number
// of sampling instants, every quarter period from the first clock edge, before the edge.)
/* verilator lint_off UNUSEDSIGNAL */  // address[1:0], most write data bits, now_s[31:0]
/* verilator lint_off SYNCASYNCNET */  // pll_locked: synchronised for STATUS, and the output's clear
module ts #(
    parameter int NCH = 17,
    parameter int FIFO_AW = 6,
    parameter int FREQ_HZ = 2_000_000_000,   // timestamp units per second: 4 x clk_f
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
    input  logic            clk_align,        // alignment only, 112.5 degrees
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
    localparam int CW = (NCH > 1) ? $clog2(NCH) : 1;
    initial assert (NREF >= 0 && NREF <= 7) else $fatal(1, "NREF must be 0 to 7");
    localparam logic [NCH-1:0] PRE = NCH'(PRESCALE);

    // System side registers that the fast side reads (declared here, before their first use).
    logic [NCH-1:0] en_s = '0;            // ENABLE: rising edges
    logic [NCH-1:0] fall_s = '0;          // FALLING: falling edges
    logic [NCH-1:0] ack_s = '0;           // never reset: it must stay in step with req_f
    logic           snap_req_s = 1'b0;    // never reset: the fast side follows its level
    logic [DIV_W-1:0] div_s [NCH];        // read by the fast side: written only while disabled
    initial for (int i = 0; i < NCH; i++) div_s[i] = PRE[i] ? DIV_W'(DIV_DEF) : '0;
    // The periodic output's: the target and target + width are read by the fast side only
    // while armed, and change only while it is not.
    logic [63:0] pt_s = '0, pw_s = '0;    // PEROUT_T, PEROUT_W
    logic [61:0] pf_s = '0;               // target + width, in counter clocks
    logic        parm_s = 1'b0;           // armed, to the fast side: up until acknowledged
    logic        pen_s = 1'b0;            // EN

    // ---------------------------------------------------------------- fast side
    // Predict the low word's carry one cycle early. Both words and
    // the copy for the timestamp hubs still advance on the same edge.
    logic [63:0] cnt_f = '0;
    logic [61:0] cnt_hub = '0;
    logic carry_f = 1'b0;
    always_ff @(posedge clk_f) begin
        carry_f <= cnt_f[31:0] == 32'hffff_fffe;
        cnt_f[31:0] <= cnt_f[31:0] + 1'b1;
        cnt_f[63:32] <= cnt_f[63:32] + 32'(carry_f);
        cnt_hub[31:0] <= cnt_f[31:0] + 1'b1;
        cnt_hub[61:32] <= cnt_f[61:32] + 30'(carry_f);
    end
    assign cnt_out = {cnt_hub, 2'b00};

    // Calibration. Keep the switch as one cell per channel: the route AFTER the
    // switch, including where it branches to the four samplers, must be common to
    // real and calibration edges. The oscillator is data, never a clock.
    localparam int STEPS = 4;
    initial assert ((PRESCALE >> 21) == 0) else $fatal(1, "DIV would overlap CAL");
    logic [NCH-1:0] cal_mux_s = '0;
    logic cal_run_s = 1'b0;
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
    // Into clk_f's domain, all four samples of one period arriving on the same clock.
    // The last sample goes via 180 and 112.5 degrees. The 180 degree sample
    // takes the same route from 112.5 degrees onward, one cycle earlier.
    // Both reach v1 three periods after phase 0, as do phases 0 and 90.
    logic [NCH-1:0] m3 = '0, b3 = '0, b2 = '0;
    always_ff @(negedge clk_f) m3 <= a3;
    always_ff @(posedge clk_align) begin
        b2 <= a2;
        b3 <= m3;
    end
    logic [NCH-1:0] a0d = '0, a0dd = '0, b1 = '0, b1d = '0, b2d = '0;
    always_ff @(posedge clk_f) begin
        a0d <= a0; a0dd <= a0d;
        b1 <= a1;  b1d <= b1;
        b2d <= b2;
    end
    // v1, v2: the samples of one period in time order (bit 0 = 0 degrees).
    logic [3:0]     v1 [NCH], v2 [NCH];
    logic [NCH-1:0] last_f = '0;          // the 270 degree sample of the period before v2's
    always_ff @(posedge clk_f)
        for (int i = 0; i < NCH; i++) begin
            v1[i] <= {b3[i], b2d[i], b1d[i], a0dd[i]};
            v2[i] <= v1[i];
            last_f[i] <= v2[i][3];
        end
    function automatic logic [1:0] quarter(input logic [3:0] x);   // x[3] = 1: 4 - popcount
        return 2'(3'd4 - (3'(x[0]) + 3'(x[1]) + 3'(x[2]) + 3'(x[3])));
    endfunction

    // Tap the same samples and edge detector as the timestamp path. Pipeline
    // channel selection and decoding so that neither limits the counter clock.
    // The one-hot selection settles well before the gate opens. The gate's
    // falling edge freezes the counts until the next burst.
    logic [NCH-1:0] cal_sel_m1 = '0, cal_sel_f = '0;
    logic cal_gate_s = 1'b0, cal_gate_m1 = 1'b0, cal_gate_f = 1'b0, cal_ack_f = 1'b0;
    logic [NCH-1:0] cal_hit [STEPS];
    logic [STEPS-1:0] cal_inc;
    logic [18:0] cal_count_f [STEPS];
    always_ff @(posedge clk_f) begin
        cal_sel_m1 <= cal_mux_s;
        cal_sel_f <= cal_sel_m1;
        cal_gate_m1 <= cal_gate_s;
        cal_gate_f <= cal_gate_m1;
        cal_ack_f <= cal_gate_f;
        for (int k = 0; k < STEPS; k++) begin
            for (int i = 0; i < NCH; i++)
                cal_hit[k][i] <= cal_sel_f[i] && !last_f[i] && v2[i][3]
                                  && quarter(v2[i]) == 2'(k + 1);
            cal_inc[k] <= |cal_hit[k];
            if (cal_gate_f && !cal_ack_f)
                cal_count_f[k] <= 19'(cal_inc[k]);
            else if (cal_gate_f && cal_inc[k])
                cal_count_f[k] <= cal_count_f[k] + 1'b1;
        end
    end

    // Signals from the system side, synchronised.
    logic [NCH-1:0] en_m1 = '0, en_f = '0;
    logic [NCH-1:0] fall_m1 = '0, fall_f = '0;
    logic [NCH-1:0] ack_m1 = '0, ack_f = '0;
    logic           snap_m1 = 1'b0, snap_f = 1'b0;

    // Per channel: edge detect, held timestamp.
    logic [NCH-1:0] req_f = '0;           // toggles when a timestamp is captured
    logic [NCH-1:0] miss_f = '0;          // toggles when an edge is missed
    logic [63:0]    ts_f [NCH];
    logic [NCH-1:0] edg_f = '0;           // the held timestamp's edge (1: falling), held as ts_f
    logic [63:0]    now_f = '0;
    logic           snap_ack_f = 1'b0;
    logic [DIV_W-1:0] pre_f [NCH];        // edges still to pass before the next timestamp
    // Keep the zero test off the high fan-out timestamp enable. On a
    // decrement the next count is zero iff the current count is one.
    logic [NCH-1:0] due_f = '1;
    initial for (int i = 0; i < NCH; i++) pre_f[i] = '0;

    always_ff @(posedge clk_f) begin
        en_m1  <= en_s;   en_f  <= en_m1;
        fall_m1 <= fall_s; fall_f <= fall_m1;
        ack_m1 <= ack_s;  ack_f <= ack_m1;
        snap_m1 <= snap_req_s; snap_f <= snap_m1;

        // An edge: the period's last sample differs from the one before's, which says which
        // edge it is (0: rising, 1: falling). A falling edge's quarter is that of the samples
        // inverted.
        for (int i = 0; i < NCH; i++) begin
            if (v2[i][3] != last_f[i] && (last_f[i] ? fall_f[i] : en_f[i])) begin
                if (!PRE[i] || due_f[i]) begin
                    if (req_f[i] == ack_f[i]) begin
                        ts_f[i]  <= {cnt_f[61:0], quarter(last_f[i] ? ~v2[i] : v2[i])};
                        edg_f[i] <= last_f[i];
                        req_f[i] <= ~req_f[i];
                    end else begin
                        miss_f[i] <= ~miss_f[i];
                    end
                    if (PRE[i]) begin
                        pre_f[i] <= div_s[i];    // held still while the channel is enabled
                        due_f[i] <= div_s[i] == '0;
                    end
                end else begin
                    pre_f[i] <= pre_f[i] - 1'b1;
                    due_f[i] <= pre_f[i] == 1;
                end
            end else if (!en_f[i] && !fall_f[i]) begin
                pre_f[i] <= '0;
                due_f[i] <= 1'b1;
            end
        end

        // The snapshot: the acknowledgement follows the request's level, so the two can be
        // out of step only while a snapshot is in flight.
        if (snap_f != snap_ack_f) begin
            now_f      <= {cnt_f[61:0], 2'b00};
            snap_ack_f <= snap_f;
        end
    end

    // The periodic output. cnt_p is always cnt_f + 3: a comparison takes two clocks (eight
    // parts, then all of them) and the output register one, so the output changes on the clock
    // edge that loads the compared value into cnt_f.
    logic [61:0] cnt_p = 62'd3;
    logic carry_p = 1'b0;
    always_ff @(posedge clk_f) begin
        carry_p <= cnt_p[31:0] == 32'hffff_fffe;
        cnt_p[31:0] <= cnt_p[31:0] + 1'b1;
        cnt_p[61:32] <= cnt_p[61:32] + 30'(carry_p);
    end
    function automatic logic [7:0] eq8(input logic [61:0] a, input logic [61:0] b);
        logic [63:0] x;
        x = {2'b00, a ^ b};
        for (int j = 0; j < 8; j++) eq8[j] = (x[8*j +: 8] == 8'd0);
    endfunction
    logic        parm_m1 = 1'b0, parm_f = 1'b0, pen_m1 = 1'b0, pen_f = 1'b0;
    logic [7:0]  eqr = '0, eqf = '0;
    logic        rise_hit = 1'b0, fall_hit = 1'b0;
    logic [61:0] pf_f = '0;               // when the pulse under way ends
    logic        pdone_f = 1'b0;          // this arming has fired
    logic        pfire_f = 1'b0;          // toggles when a pulse begins
    wire         fire = rise_hit && parm_f && pen_f && !pdone_f;
    always_ff @(posedge clk_f) begin
        parm_m1 <= parm_s; parm_f <= parm_m1;
        eqr      <= eq8(cnt_p, pt_s[63:2]);
        rise_hit <= &eqr;
        // A pulse that begins drops any fall still in the pipeline: it was the pulse before's.
        eqf      <= fire ? 8'd0 : eq8(cnt_p, pf_f);
        fall_hit <= !fire && (&eqf);
        if (!parm_f)   pdone_f <= 1'b0;
        else if (fire) pdone_f <= 1'b1;
        if (fire) begin
            pf_f    <= pf_s;
            pfire_f <= ~pfire_f;
        end
    end
    // Two registers, always equal: pout_r drives the pin and nothing else, plv_f is the level
    // that PEROUT[4] reads. Low at once when the PLL is not locked, whether or not the clock runs; the
    // enable's synchroniser too, so that a stopped clock leaves no enable behind in it.
    (* preserve, dont_merge *) logic pout_r = 1'b0;
    (* preserve, dont_merge *) logic plv_f = 1'b0;
    always_ff @(posedge clk_f or negedge pll_locked)
        if (!pll_locked) begin
            pen_m1 <= 1'b0; pen_f <= 1'b0;
        end else begin
            pen_m1 <= pen_s; pen_f <= pen_m1;
        end
    always_ff @(posedge clk_f or negedge pll_locked)
        if (!pll_locked) begin
            pout_r <= 1'b0; plv_f <= 1'b0;
        end else if (!pen_f) begin
            pout_r <= 1'b0; plv_f <= 1'b0;
        end else if (fire) begin
            pout_r <= 1'b1; plv_f <= 1'b1;
        end else if (fall_hit) begin
            pout_r <= 1'b0; plv_f <= 1'b0;
        end
    assign pout = pout_r;

    // ---------------------------------------------------------------- system side
    logic [NCH-1:0] req_m1 = '0, req_s = '0;
    logic [NCH-1:0] miss_m1 = '0, miss_m2 = '0, miss_s = '0;
    logic           snap_ack_m1 = 1'b0, snap_ack_s = 1'b0;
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
    // From the periodic output: the fast side's armed level back again (the acknowledgement),
    // four stages, and its pulse toggle, three, so that a pulse that began as the output was
    // disarmed is counted before BUSY clears; the output's level. parm_s rises only with
    // everything from it to pack_d low, and falls only with pack_d high, so each change passes
    // the whole way before the next: with parm_p, parm_s and pack_d low, the fast side is not
    // armed and no pulse's toggle is on its way.
    logic           pack_m1 = 1'b0, pack_m2 = 1'b0, pack_s = 1'b0, pack_d = 1'b0;
    logic           pfr_m1 = 1'b0, pfr_s = 1'b0, pfr_d = 1'b0;
    logic           plv_m1 = 1'b0, plv_s = 1'b0;

    always_ff @(posedge clk_s) begin
        req_m1 <= req_f;  req_s <= req_m1;
        miss_m1 <= miss_f; miss_m2 <= miss_m1; miss_s <= miss_m2;
        snap_ack_m1 <= snap_ack_f; snap_ack_s <= snap_ack_m1;
        lock_m <= {lock_m[0], pll_locked};
        cd_m1 <= clk_done; cd_m2 <= cd_m1; cd_s <= cd_m2; cd_d <= cd_s;
        cur_m1 <= clk_cur;   cur_s <= cur_m1;
        fail_m1 <= clk_fail; fail_s <= fail_m1;
        rok_m1 <= ref_ok;    rok_s <= rok_m1;
        cst_m1 <= {ref_valid, clk_lost}; cst_s <= cst_m1;
        pack_m1 <= parm_f; pack_m2 <= pack_m1; pack_s <= pack_m2; pack_d <= pack_s;
        pfr_m1 <= pfire_f; pfr_s <= pfr_m1; pfr_d <= pfr_s;
        plv_m1 <= plv_f;   plv_s <= plv_m1;
    end

    // FIFO of {channel, edge, timestamp}.
    localparam int DEPTH = 1 << FIFO_AW;
    logic [CW+64:0]    fifo_mem [DEPTH];
    logic [FIFO_AW:0]  wp, rp;
    wire  [FIFO_AW:0]  level = wp - rp;
    wire               full  = level[FIFO_AW];
    wire               empty = (level == '0);

    // Lowest channel with a timestamp waiting; none is taken during a counter clock switch.
    logic          take;
    logic [CW-1:0] take_ch;
    always_comb begin
        take = 1'b0; take_ch = '0;
        for (int i = NCH - 1; i >= 0; i--)
            if (req_s[i] != ack_s[i]) begin take = 1'b1; take_ch = CW'(i); end
    end

    logic [7:0]  missed [NCH];
    logic [2:0]  clksel = '0;
    logic        creq = 1'b0;             // never reset: in step with the controller's done
    wire         clk_busy = (creq != cd_d);   // until after the resync (cd_d != cd_s)
    wire         resync = (cd_d != cd_s);
    wire         take_ok = take && !full && !clk_busy;
    assign clk_sel = clksel;
    assign clk_req = creq;
    logic [31:0] rdata;
    logic [63:0] evt_ts, now_s;
    logic        snap_busy;
    logic        irq_en;
    localparam int NTW = $clog2(NOW_TO + 1);
    logic [NTW-1:0] now_w = '0;           // clocks the NOW_LO read under way has waited
    logic        now_bad = 1'b0;          // STATUS[7]
    logic        parm_p = 1'b0;           // PEROUT ARM
    logic        pfired = 1'b0;           // PEROUT FIRED
    logic [7:0]  pcount = '0;             // PEROUT COUNT
    logic        pie = 1'b0;              // PEROUT IE
    logic        ppend = 1'b0;            // PEROUT PEND
    wire         p_idle = !parm_p && !parm_s && !pack_d;
    wire [61:0]  pw_clk = (pw_s[63:2] < 62'd4) ? 62'd4 : pw_s[63:2];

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
    wire now_ok = snap_busy && snap_ack_s == snap_req_s;   // the snapshot is in
    wire now_to = 32'(now_w) >= NOW_TO;                     // given up
    assign avs_waitrequest = rd_now && !now_ok && !now_to;

    // Burst timing uses the system clock, so even a stopped counter clock
    // cannot leave the ring running. Allow 16 clocks for the mux and sampler
    // pipeline at each end. Check that the gate reached the fast side and
    // came back down before publishing the held counts.
    localparam int CAL_OPEN = 16, CAL_CLOSE = CAL_OPEN + 65536;
    localparam int CAL_RESTORE = CAL_CLOSE + 8, CAL_FINISH = CAL_RESTORE + 16;
    logic [4:0] cal_ch = '0;
    logic [NCH-1:0] cal_mask = '0;
    logic cal_busy = 1'b0, cal_done = 1'b0;
    logic cal_ack_m1 = 1'b0, cal_ack_s = 1'b0;
    logic [16:0] cal_time = '0;
    logic [18:0] cal_count [STEPS];
    wire [4:0] cal_wch = avs_writedata[4:0];
    wire [NCH-1:0] cal_wmask = NCH'(1) << cal_wch;
    always_ff @(posedge clk_s) begin
        cal_ack_m1 <= cal_ack_f;
        cal_ack_s <= cal_ack_m1;
        if (cal_busy) begin
            cal_time <= cal_time + 1'b1;
            if (cal_time == 17'(CAL_OPEN)) cal_gate_s <= 1'b1;
            if (cal_time == 17'(CAL_CLOSE)) cal_gate_s <= 1'b0;
            if (cal_time == 17'(CAL_RESTORE)) begin
                cal_run_s <= 1'b0;
                cal_mux_s <= '0;
            end
            if (cal_time == 17'(CAL_FINISH)) begin
                cal_busy <= 1'b0;
                cal_mask <= '0;
                cal_done <= !cal_ack_s;
                for (int k = 0; k < STEPS; k++) cal_count[k] <= cal_count_f[k];
            end
            if (clk_busy || !lock_m[1] || (cal_time == 17'(CAL_CLOSE) && !cal_ack_s)) begin
                cal_gate_s <= 1'b0;
                cal_run_s <= 1'b0;
                cal_mux_s <= '0;
                cal_mask <= '0;
                cal_busy <= 1'b0;
                cal_done <= 1'b0;
            end
        end else if (avs_write && reg_i == R_CAL && &avs_byteenable[1:0] &&
                     avs_writedata[8] && !clk_busy && lock_m[1] && !cal_ack_s &&
                     |cal_wmask && ~|(cal_wmask & (en_s | fall_s))) begin
            cal_ch <= cal_wch;
            cal_mask <= cal_wmask;
            cal_mux_s <= cal_wmask;
            cal_time <= '0;
            cal_run_s <= 1'b1;
            cal_busy <= 1'b1;
            cal_done <= 1'b0;
        end
        if (!rst_s_n) begin
            cal_ch <= '0;
            cal_mask <= '0;
            cal_mux_s <= '0;
            cal_gate_s <= 1'b0;
            cal_run_s <= 1'b0;
            cal_busy <= 1'b0;
            cal_done <= 1'b0;
            for (int k = 0; k < STEPS; k++) cal_count[k] <= '0;
        end
    end

    // ENABLE written byte by byte as the byte enables say.
    logic [31:0] en_mask;
    always_comb for (int b = 0; b < 4; b++) en_mask[8*b +: 8] = {8{avs_byteenable[b]}};

    always_ff @(posedge clk_s) begin
        // Take one waiting timestamp per clock (ts_f and edg_f are stable: they are not
        // changed again until this side's ack reaches the fast side).
        if (take_ok) begin
            fifo_mem[wp[FIFO_AW-1:0]] <= {take_ch, edg_f[take_ch], ts_f[take_ch]};
            ack_s[take_ch] <= ~ack_s[take_ch];
        end

        // The counter snapshot for NOW_LO: started only when the last one is in (after a
        // timeout one may still be on its way) and no switch is under way; given up after
        // NOW_TO clocks.
        now_w <= (rd_now && !now_ok && !now_to) ? now_w + 1'b1 : '0;
        if (rd_now && now_to) begin
            now_s     <= '1;
            now_bad   <= 1'b1;
            snap_busy <= 1'b0;
        end else if (rd_now && now_ok) begin
            now_s     <= now_f;
            snap_busy <= 1'b0;
        end else if (rd_now && rst_s_n && !snap_busy && !clk_busy && snap_ack_s == snap_req_s) begin
            snap_req_s <= ~snap_req_s;
            snap_busy  <= 1'b1;
        end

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
            ack_s  <= req_s;                  // dropped: counted as missed below
            cur_l  <= cur_s;
            fail_l <= fail_s;
        end

        // The periodic output. ARM reaches the fast side a clock after it is set, so the
        // target and target + width have been still for a clock or more by then.
        if (!parm_s)                    parm_s <= parm_p;
        else if (!parm_p && pack_d)     parm_s <= 1'b0;
        pf_s   <= pt_s[63:2] + pw_clk;
        // A write with [6] set clears PEND and does nothing else: the
        // driver can clear it without knowing whether the output is still armed.
        if (HAS_PEROUT && avs_write && reg_i == R_PEROUT && avs_byteenable[0]) begin
            if (avs_writedata[6]) begin
                ppend <= 1'b0;
            end else begin
                pen_s <= avs_writedata[1];
                pie   <= avs_writedata[5];
                if (avs_writedata[1:0] != 2'b11) begin
                    parm_p <= 1'b0;
                end else if (p_idle && !clk_busy) begin
                    parm_p <= 1'b1;
                    pfired <= 1'b0;
                end
            end
        end
        if (HAS_PEROUT && p_idle && avs_write) begin
            if (reg_i == R_PT_LO) pt_s[31:0]  <= (pt_s[31:0]  & ~en_mask) | (avs_writedata & en_mask);
            if (reg_i == R_PT_HI) pt_s[63:32] <= (pt_s[63:32] & ~en_mask) | (avs_writedata & en_mask);
            if (reg_i == R_PW_LO) pw_s[31:0]  <= (pw_s[31:0]  & ~en_mask) | (avs_writedata & en_mask);
            if (reg_i == R_PW_HI) pw_s[63:32] <= (pw_s[63:32] & ~en_mask) | (avs_writedata & en_mask);
        end
        if (pfr_s != pfr_d) begin             // a pulse has begun: disarmed until armed again
            pcount <= pcount + 1'b1;
            pfired <= 1'b1;
            parm_p <= 1'b0;
            ppend  <= 1'b1;                   // after the write above: a pulse is not lost
        end
        if (!pen_s) ppend <= 1'b0;            // with EN clear (so after a switch too): none
        if (clk_busy || !rst_s_n) begin       // a switch (or a reset): off
            parm_p <= 1'b0; pen_s <= 1'b0;
        end

        if (!rst_s_n) begin
            wp <= '0; rp <= '0;
            en_s <= '0;
            fall_s <= '0;
            irq_en <= 1'b0;
            irq <= 1'b0;
            snap_busy <= 1'b0;
            now_w <= '0;
            avs_readdatavalid <= 1'b0;
            evt_ts <= '0; now_s <= '0;
            pt_s <= '0; pw_s <= '0; pfired <= 1'b0; pcount <= '0;
            pie <= 1'b0; ppend <= 1'b0;
            for (int i = 0; i < NCH; i++) missed[i] <= '0;
            for (int i = 0; i < NCH; i++) div_s[i] <= PRE[i] ? DIV_W'(DIV_DEF) : '0;
        end else begin
            if (take_ok) wp <= wp + 1'b1;
            if (rd_evt && !empty) begin
                evt_ts <= fifo_mem[rp[FIFO_AW-1:0]][63:0];
                rp <= rp + 1'b1;
            end
            if (avs_write && reg_i == R_CTRL && avs_byteenable[0])
                irq_en <= avs_writedata[0];
            if (avs_write && reg_i == R_ENABLE)
                en_s <= NCH'((32'(en_s) & ~en_mask) | (avs_writedata & en_mask)) & ~cal_mask;
            if (avs_write && reg_i == R_FALLING)
                fall_s <= NCH'((32'(fall_s) & ~en_mask) | (avs_writedata & en_mask)) & ~cal_mask;
            for (int i = 0; i < NCH; i++)
                if (PRE[i] && !en_s[i] && !fall_s[i] && avs_write && reg_i == R_DIV + 6'(i))
                    div_s[i] <= DIV_W'((32'(div_s[i]) & ~en_mask) | (avs_writedata & en_mask));
            for (int i = 0; i < NCH; i++)             // wraps; a drop at the resync is a miss
                missed[i] <= missed[i] + 8'(miss_s[i] != miss_m2[i])
                                       + 8'(resync && req_s[i] != ack_s[i]);
            if (clear) begin
                rp <= wp + {{FIFO_AW{1'b0}}, take_ok};
                for (int i = 0; i < NCH; i++) missed[i] <= '0;
                now_bad <= 1'b0;
            end
            irq <= irq_en && (!empty || (pie && ppend));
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
            R_PEROUT:   rdata = !HAS_PEROUT ? 32'd0 :
                                {1'b1, 7'd0, pcount, 9'd0, ppend, pie, plv_s, pfired,
                                 !parm_p && !p_idle, pen_s, parm_p};
            R_PT_LO:    rdata = pt_s[31:0];
            R_PT_HI:    rdata = pt_s[63:32];
            R_PW_LO:    rdata = pw_s[31:0];
            R_PW_HI:    rdata = pw_s[63:32];
            R_CAL:      rdata = {12'd0, 4'(STEPS), 5'd0, cal_done, cal_busy, 4'd0, cal_ch};
            R_CTRL:     rdata = {31'd0, irq_en};
            R_ENABLE:   rdata = 32'(en_s);
            R_FALLING:  rdata = 32'(fall_s);
            R_INTERNAL: rdata = INTERNAL & 32'((64'd1 << NCH) - 1);
            R_NOW_LO:   rdata = now_to ? '1 : now_f[31:0];  // when the read completes (see waitrequest)
            R_NOW_HI:   rdata = now_s[63:32];
            R_EVT:      rdata = empty ? 32'd0 : {1'b1, 22'd0, fifo_mem[rp[FIFO_AW-1:0]][64],
                                                  8'(fifo_mem[rp[FIFO_AW-1:0]][CW+64:65])};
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
