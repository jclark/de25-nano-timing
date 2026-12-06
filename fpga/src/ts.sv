// Timestamper: timestamps rising edges on NCH inputs against a free-running
// 64-bit counter on a fast clock, and hands them to Linux through a FIFO behind Avalon-MM
// registers on the system clock.
//
// Fast side (clk_f, 400 MHz from its own PLL): the counter; per channel a four-phase sampler,
// rising-edge detect and a timestamp register. A captured timestamp is held until the system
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
// System side (clk_s): takes held timestamps into a FIFO, one per clock, lowest channel first;
// while the FIFO is full nothing is taken, so a full FIFO shows as missed edges, never as
// wrong data.
//
// Interrupt: irq is a level, high while CTRL[0] is set and the FIFO holds an event (registered
// on clk_s). Reading EVT until it returns not valid lowers it.
//
// Dividers: a channel in PRESCALE (one with a 10 MHz reference on it) timestamps only every Nth
// rising edge, N = DIV[n] + 1: the first edge after it is enabled, then every Nth. A write to
// DIV while the channel is enabled is ignored. Edges between are not missed edges.
//
// Counter clock: with NREF > 0 the counter's PLL takes one of references 0 to NREF (0: made from
// the board's own oscillator; 1 to NREF: 10 MHz inputs), switched by a clock controller (tsclk)
// on another clock. Writing CLKSEL asks for a switch; while it runs the counter clock stops
// (the PLL is held in reset), then runs from the new reference. The counter's value is then
// meaningless; no timestamp is taken into the FIFO during the switch, and the ones still held
// at its end are dropped and counted as missed: switch before using the clock, then CLEAR.
//
// NOW_LO never holds the bus for long: if the counter side has not answered a snapshot within
// NOW_TO system clocks (a stopped counter clock, or a switch under way), the read returns all
// ones (NOW_HI too), a value the counter never reaches, and STATUS[7] is set.
//
// Registers (byte offsets, 32 bits, little endian; every access one 32-bit word):
//   0x00 ID        ro  0x54494300 ("TIC\0")
//   0x04 INFO      ro  [7:0] NCH, [15:8] log2 FIFO depth, [19:16] NREF; other bits 0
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
//   0x18 ENABLE    rw  [NCH-1:0] channel enables
//   0x1C INTERNAL  ro  bit n: channel n is internal, not on a header
//   0x20 NOW_LO    ro  reading it takes a snapshot of the counter (the read waits for it) and
//                      returns bits 31:0; NOW_HI then returns bits 63:32 of the same snapshot.
//                      All ones: no snapshot (see above).
//   0x24 NOW_HI    ro
//   0x28 EVT       ro  reading it takes the oldest event off the FIFO: [31] valid (0: FIFO was
//                      empty), [7:0] channel; EVT_LO and EVT_HI then hold its timestamp
//   0x2C EVT_LO    ro
//   0x30 EVT_HI    ro
//   0x34 CLKSEL    rw  [2:0] write: switch the counter clock to this reference (ignored while a
//                      switch is under way, or if above NREF); read: the last written
//   0x38 REFOK     ro  bit k-1: reference k is present (a steady 10 MHz, measured every 10 ms)
//   0x3C MACCLK    ro  (this SoC: the Ethernet MAC's PTP reference clock from the FPGA) [2:0]
//                      the reference it is on, chosen once after the reset, [8] chosen and
//                      locked, [9] its PLL locked now, [10] it has lost its lock since it was
//                      chosen, [11] no reference locked (left running on 0)
//   0x40+4k MISSED[k] ro  missed-edge counts of channels 4k..4k+3, 8 bits each, lowest channel
//                      in [7:0], wrapping
//   0x60 REFINFO   ro  byte k-1 for reference k: [4:0] the channel it is on, [7:6] its kind
//                      (1: an external input, 2: an oscillator on a timing board); 0: none
//   0x64 REFFREQ   ro  the references' nominal frequency in Hz (10000000)
//   0x68 DIVMASK   ro  bit n: channel n has a divider (PRESCALE)
//   0x80+4n DIV[n] rw  [DIV_W-1:0] channel n's divider, N - 1 (DIV_DEF after reset); 0 for a
//                      channel without one; written byte by byte; ignored while enabled
//   other offsets read 0.
// A timestamp is 16 to 17 quarters (10.0 to 10.6 ns) later than the edge's arrival at the
// samplers, on the counter's own scale (value 4k from the clock edge that loads k, as NOW and the
// hubs see it): a constant delay, the same on every channel. (The bench's form: 20 + the number
// of sampling instants, every quarter period from the first clock edge, before the edge.)
/* verilator lint_off UNUSEDSIGNAL */  // address[1:0], most write data bits, now_s[31:0]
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
    parameter int NOW_TO = 256               // system clocks a NOW_LO read waits at most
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
    output logic            irq,              // on clk_s: enabled and the FIFO not empty
    // Clock controller (tsclk), on its own clock: outputs on clk_s, inputs synchronised here
    output logic [2:0]      clk_sel,          // the reference wanted: stable while clk_req passes
    output logic            clk_req,          // toggles to ask for a switch
    input  logic            clk_done,         // toggles when it is over
    input  logic [2:0]      clk_cur,
    input  logic            clk_fail,
    input  logic            clk_lost,         // the counter PLL lost its lock since the switch
    input  logic [6:0]      ref_ok,
    input  logic            ref_valid,
    input  logic [2:0]      mac_src,
    input  logic            mac_chosen,
    input  logic            mac_locked,
    input  logic            mac_lost,
    input  logic            mac_dead
);
    localparam int MW = (NCH + 3) / 4;        // MISSED words
    initial assert (NCH >= 1 && NCH <= 32) else $fatal(1, "NCH must be 1 to 32");
    localparam int CW = (NCH > 1) ? $clog2(NCH) : 1;
    initial assert (NREF >= 0 && NREF <= 7) else $fatal(1, "NREF must be 0 to 7");
    localparam logic [NCH-1:0] PRE = NCH'(PRESCALE);

    // System side registers that the fast side reads (declared here, before their first use).
    logic [NCH-1:0] en_s = '0;
    logic [NCH-1:0] ack_s = '0;           // never reset: it must stay in step with req_f
    logic           snap_req_s = 1'b0;    // never reset: the fast side follows its level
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
            if (IN_B[i]) db[gpos(i)] = tin[i]; else da[gpos(i)] = tin[i];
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
    logic [NCH-1:0] b3 = '0;
    always_ff @(posedge clk_f90) b3 <= a3;                    // 270 -> 90: 180 degrees
    logic [NCH-1:0] a0d = '0, a0dd = '0, b1 = '0, b1d = '0, b2 = '0, b2d = '0, c3 = '0;
    always_ff @(posedge clk_f) begin
        a0d <= a0; a0dd <= a0d;                               //   0 -> 0: 360 degrees
        b1 <= a1;  b1d <= b1;                                 //  90 -> 0: 270 degrees
        b2 <= a2;  b2d <= b2;                                 // 180 -> 0: 180 degrees
        c3 <= b3;                                             //  90 -> 0: 270 degrees
    end
    // v1, v2: the samples of one period in time order (bit 0 = 0 degrees), two more stages.
    logic [3:0]     v1 [NCH], v2 [NCH];
    logic [NCH-1:0] last_f = '0;          // the 270 degree sample of the period before v2's
    always_ff @(posedge clk_f)
        for (int i = 0; i < NCH; i++) begin
            v1[i] <= {c3[i], b2d[i], b1d[i], a0dd[i]};
            v2[i] <= v1[i];
            last_f[i] <= v2[i][3];
        end
    function automatic logic [1:0] quarter(input logic [3:0] x);   // x[3] = 1: 4 - popcount
        return 2'(3'd4 - (3'(x[0]) + 3'(x[1]) + 3'(x[2]) + 3'(x[3])));
    endfunction

    // Signals from the system side, synchronised.
    logic [NCH-1:0] en_m1 = '0, en_f = '0;
    logic [NCH-1:0] ack_m1 = '0, ack_f = '0;
    logic           snap_m1 = 1'b0, snap_f = 1'b0;

    // Per channel: edge detect, held timestamp.
    logic [NCH-1:0] req_f = '0;           // toggles when a timestamp is captured
    logic [NCH-1:0] miss_f = '0;          // toggles when an edge is missed
    logic [63:0]    ts_f [NCH];
    logic [63:0]    now_f = '0;
    logic           snap_ack_f = 1'b0;
    logic [DIV_W-1:0] pre_f [NCH];        // edges still to pass before the next timestamp
    initial for (int i = 0; i < NCH; i++) pre_f[i] = '0;

    always_ff @(posedge clk_f) begin
        en_m1  <= en_s;   en_f  <= en_m1;
        ack_m1 <= ack_s;  ack_f <= ack_m1;
        snap_m1 <= snap_req_s; snap_f <= snap_m1;

        for (int i = 0; i < NCH; i++) begin
            if (en_f[i] && v2[i][3] && !last_f[i]) begin
                if (!PRE[i] || pre_f[i] == '0) begin
                    if (req_f[i] == ack_f[i]) begin
                        ts_f[i]  <= {cnt_f[61:0], quarter(v2[i])};
                        req_f[i] <= ~req_f[i];
                    end else begin
                        miss_f[i] <= ~miss_f[i];
                    end
                    if (PRE[i]) pre_f[i] <= div_s[i];    // held still while the channel is enabled
                end else
                    pre_f[i] <= pre_f[i] - 1'b1;
            end else if (!en_f[i])
                pre_f[i] <= '0;
        end

        // The snapshot: the acknowledgement follows the request's level, so the two can be
        // out of step only while a snapshot is in flight.
        if (snap_f != snap_ack_f) begin
            now_f      <= {cnt_f[61:0], 2'b00};
            snap_ack_f <= snap_f;
        end
    end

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
    logic [2:0]     cur_m1 = '0, cur_s = '0, msrc_m1 = '0, msrc_s = '0;
    logic           fail_m1 = 1'b0, fail_s = 1'b0;
    logic [6:0]     rok_m1 = '0, rok_s = '0;
    logic [5:0]     mch_m1 = '0, mch_s = '0;  // {ref_valid, clk_lost, mac_dead, mac_lost, mac_chosen, mac_locked}
    logic [2:0]     cur_l = '0;           // the reference and failure of the last switch to end
    logic           fail_l = 1'b0;

    always_ff @(posedge clk_s) begin
        req_m1 <= req_f;  req_s <= req_m1;
        miss_m1 <= miss_f; miss_m2 <= miss_m1; miss_s <= miss_m2;
        snap_ack_m1 <= snap_ack_f; snap_ack_s <= snap_ack_m1;
        lock_m <= {lock_m[0], pll_locked};
        cd_m1 <= clk_done; cd_m2 <= cd_m1; cd_s <= cd_m2; cd_d <= cd_s;
        cur_m1 <= clk_cur;   cur_s <= cur_m1;
        fail_m1 <= clk_fail; fail_s <= fail_m1;
        rok_m1 <= ref_ok;    rok_s <= rok_m1;
        msrc_m1 <= mac_src;  msrc_s <= msrc_m1;
        mch_m1 <= {ref_valid, clk_lost, mac_dead, mac_lost, mac_chosen, mac_locked}; mch_s <= mch_m1;
    end

    // FIFO of {channel, timestamp}.
    localparam int DEPTH = 1 << FIFO_AW;
    logic [CW+63:0]    fifo_mem [DEPTH];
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

    wire [5:0] reg_i = avs_address[7:2];
    localparam logic [5:0] R_ID = 6'h00, R_INFO = 6'h01, R_FREQ = 6'h02, R_STATUS = 6'h03,
        R_CTRL = 6'h04, R_CLEAR = 6'h05, R_ENABLE = 6'h06, R_INTERNAL = 6'h07,
        R_NOW_LO = 6'h08, R_NOW_HI = 6'h09, R_EVT = 6'h0a, R_EVT_LO = 6'h0b, R_EVT_HI = 6'h0c,
        R_CLKSEL = 6'h0d, R_REFOK = 6'h0e, R_MACCLK = 6'h0f,
        R_MISSED = 6'h10,                 // R_MISSED + k, k < 8
        R_REFINFO = 6'h18, R_REFFREQ = 6'h19, R_DIVMASK = 6'h1a,
        R_DIV = 6'h20;                    // R_DIV + n, n < 32
    wire rd_now = avs_read && reg_i == R_NOW_LO;
    wire rd_evt = avs_read && reg_i == R_EVT;
    wire clear  = avs_write && reg_i == R_CLEAR && avs_byteenable[0] && avs_writedata[0];
    wire now_ok = snap_busy && snap_ack_s == snap_req_s;   // the snapshot is in
    wire now_to = 32'(now_w) >= NOW_TO;                     // given up
    assign avs_waitrequest = rd_now && !now_ok && !now_to;

    // ENABLE written byte by byte as the byte enables say.
    logic [31:0] en_mask;
    always_comb for (int b = 0; b < 4; b++) en_mask[8*b +: 8] = {8{avs_byteenable[b]}};

    always_ff @(posedge clk_s) begin
        // Take one waiting timestamp per clock (ts_f is stable: it is not changed again
        // until this side's ack reaches the fast side).
        if (take_ok) begin
            fifo_mem[wp[FIFO_AW-1:0]] <= {take_ch, ts_f[take_ch]};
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

        if (!rst_s_n) begin
            wp <= '0; rp <= '0;
            en_s <= '0;
            irq_en <= 1'b0;
            irq <= 1'b0;
            snap_busy <= 1'b0;
            now_w <= '0;
            avs_readdatavalid <= 1'b0;
            evt_ts <= '0; now_s <= '0;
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
                en_s <= NCH'((32'(en_s) & ~en_mask) | (avs_writedata & en_mask));
            for (int i = 0; i < NCH; i++)
                if (PRE[i] && !en_s[i] && avs_write && reg_i == R_DIV + 6'(i))
                    div_s[i] <= DIV_W'((32'(div_s[i]) & ~en_mask) | (avs_writedata & en_mask));
            for (int i = 0; i < NCH; i++)             // wraps; a drop at the resync is a miss
                missed[i] <= missed[i] + 8'(miss_s[i] != miss_m2[i])
                                       + 8'(resync && req_s[i] != ack_s[i]);
            if (clear) begin
                rp <= wp + {{FIFO_AW{1'b0}}, take_ok};
                for (int i = 0; i < NCH; i++) missed[i] <= '0;
                now_bad <= 1'b0;
            end
            irq <= irq_en && !empty;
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
            R_ID:       rdata = 32'h5449_4300;
            R_INFO:     rdata = {12'd0, 4'(NREF), 8'(FIFO_AW), 8'(NCH)};
            R_FREQ:     rdata = 32'(FREQ_HZ);
            R_STATUS:   rdata = {15'd0, mch_s[5], 8'(level), now_bad, cur_l, mch_s[4], fail_l, clk_busy, lock_m[1]};
            R_CLKSEL:   rdata = {29'd0, clksel};
            R_REFOK:    rdata = 32'(rok_s) & 32'((64'd1 << NREF) - 1);
            R_MACCLK:   rdata = (NREF > 0) ? {20'd0, mch_s[3], mch_s[2], mch_s[0], mch_s[1] && mch_s[0], 5'd0, msrc_s} : 32'd0;
            R_REFINFO:  rdata = REF_INFO;
            R_REFFREQ:  rdata = (NREF > 0) ? 32'(REF_HZ) : 32'd0;
            R_DIVMASK:  rdata = 32'(PRE);
            R_CTRL:     rdata = {31'd0, irq_en};
            R_ENABLE:   rdata = 32'(en_s);
            R_INTERNAL: rdata = INTERNAL & 32'((64'd1 << NCH) - 1);
            R_NOW_LO:   rdata = now_to ? '1 : now_f[31:0];  // when the read completes (see waitrequest)
            R_NOW_HI:   rdata = now_s[63:32];
            R_EVT:      rdata = empty ? 32'd0 : {1'b1, 23'd0, 8'(fifo_mem[rp[FIFO_AW-1:0]][CW+63:64])};
            R_EVT_LO:   rdata = evt_ts[31:0];
            R_EVT_HI:   rdata = evt_ts[63:32];
            default: begin
                for (int k = 0; k < MW; k++)
                    if (reg_i == R_MISSED + 6'(k)) rdata = missed_w[k];
                for (int i = 0; i < NCH; i++)
                    if (reg_i == R_DIV + 6'(i)) rdata = 32'(div_s[i]);
            end
        endcase
    end
endmodule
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
