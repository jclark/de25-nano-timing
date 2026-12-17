// Test bench for src/ts.sv (Verilator 5, --binary --timing).
//
// Pulses at random times on channels 0 to 16, which timestamp rising edges (0 to 5), both edges
// (6 to 11) or falling edges (12 to 16). The bench counts the sampling instants itself
// (every eighth of a period: both edges of the 0 and 90 degree clocks), so it knows the exact
// timestamp each edge must get: the number of instants before it, plus 40. Events are read through the registers as Linux would and checked against that.
// Phases: 1. read whenever the interrupt is raised (as a driver would); 2. stop reading, so the
// FIFO fills and edges are missed; 3. read again (polling). The interrupt is checked on every
// system clock: one clock after the enable and a non-empty FIFO, and only then. Each channel's events must be its edges in order with some skipped, every
// received timestamp exact, and the skipped edges equal to the MISSED counts (mod 256: they wrap). NOW snapshots
// are checked against the bench's count at the time of the read. Then the clear bit, pulses of
// 1 us on a channel that timestamps both edges (every edge must arrive), and last
// the periodic output, with no channel enabled: pulses armed through the registers as the driver
// arms them, each checked for the clock on which it rises and falls and for its interrupt (PEND,
// raised with IE and cleared by writing it); a pulse armed while the one before is high;
// cancelling; a target already passed; the enable.
// Plusargs: +seed=N, +us=N (length of phase 1 in microseconds).
`timescale 1ps/1fs
module tb_ts;
    localparam int NCH = 21;              // as the design: edges on 0 to 16, 17 to 20 idle
    localparam logic [31:0] INTERNAL = 32'h0010_0000, CAP_B = 32'h000c_ff00;
    // Rising edges: channels 0 to 11 (and the idle ones); falling edges: 6 to 16.
    localparam logic [31:0] EN_M = 32'h001e_0fff, FL_M = 32'h0001_ffc0;
    localparam int MW = (NCH + 3) / 4;
    localparam int TF2 = 1250;            // half period of the fast clock: 400 MHz
    localparam int TS2 = 5019;            // half period of the system clock: about 99.6 MHz

    localparam int TQ = TF2 / 2;          // a quarter period
    logic clk_f = 0, clk_r0 = 0, clk_r90 = 0, clk_r135 = 0, clk_s = 0, rst_s_n = 0;
    always #TF2 clk_f = ~clk_f;
    initial begin #TQ; forever #TQ clk_r0 = ~clk_r0; end
    initial begin #(TQ + 312.5); forever #TQ clk_r90 = ~clk_r90; end
    initial begin #(TQ + 468.75); forever #TQ clk_r135 = ~clk_r135; end
    always #TS2 clk_s = ~clk_s;

    logic [7:0]  address = 0;
    logic        read = 0, write = 0;
    logic [31:0] writedata = 0;
    logic [3:0]  byteenable = 4'hf;
    logic [31:0] readdata;
    logic        readdatavalid, waitrequest;
    logic [NCH-1:0] tin = 0;
    logic        irq, pout;

`ifdef WITH_BRIDGE
    // The design's path: the bench drives the slave side of Platform Designer's generated
    // ts_bridge (an altera_avalon_mm_bridge, as fpga/tcl/ts_fabric.tcl makes it), whose
    // master side drives the timestamper.
    logic [7:0]  m_address;
    logic        m_read, m_write, m_readdatavalid, m_waitrequest;
    logic [31:0] m_writedata, m_readdata;
    logic [3:0]  m_byteenable;
    ts_bridge bridge (
        .clk(clk_s), .reset(!rst_s_n),
        .s0_waitrequest(waitrequest), .s0_readdata(readdata), .s0_readdatavalid(readdatavalid),
        .s0_burstcount(1'b1), .s0_writedata(writedata), .s0_address(address), .s0_write(write),
        .s0_read(read), .s0_byteenable(byteenable), .s0_debugaccess(1'b0),
        .m0_waitrequest(m_waitrequest), .m0_readdata(m_readdata),
        .m0_readdatavalid(m_readdatavalid), .m0_burstcount(), .m0_writedata(m_writedata),
        .m0_address(m_address), .m0_write(m_write), .m0_read(m_read),
        .m0_byteenable(m_byteenable), .m0_debugaccess());
    ts #(.NCH(NCH), .INTERNAL(INTERNAL), .CAP_B(CAP_B), .HAS_PEROUT(1'b1)) dut (
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(m_address), .avs_read(m_read), .avs_write(m_write),
        .avs_writedata(m_writedata), .avs_byteenable(m_byteenable), .avs_readdata(m_readdata),
        .avs_readdatavalid(m_readdatavalid), .avs_waitrequest(m_waitrequest),
        .clk_f(clk_f), .clk_r0, .clk_r90, .clk_r135, .pll_locked(1'b1), .tin(tin), .irq(irq), .pout(pout),
        .clk_sel(), .clk_req(), .clk_done(1'b0), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b0));
`else
    ts #(.NCH(NCH), .INTERNAL(INTERNAL), .CAP_B(CAP_B), .HAS_PEROUT(1'b1)) dut (
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(address), .avs_read(read), .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(byteenable), .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest),
        .clk_f(clk_f), .clk_r0, .clk_r90, .clk_r135, .pll_locked(1'b1), .tin(tin), .irq(irq), .pout(pout),
        .clk_sel(), .clk_req(), .clk_done(1'b0), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b0));
`endif

    // The bench's own count of fast clock edges.
    longint unsigned kf = 0;
    always @(posedge clk_f) kf <= kf + 1;
    // The bench's count of sampling instants (edges of either clock).
    longint unsigned kq = 0;
    always @(clk_r0 or clk_r90) if ($time > 0) kq++;   // not the initial values at time 0
    // The counter copy for the SMTG hubs must equal the counter on every clock.
    int hub_mismatch = 0;
    always @(negedge clk_f) if (dut.cnt_out != {dut.cnt_f[60:0], 3'b000}) hub_mismatch++;

    int errors = 0;
    task automatic fail(string s);
        errors++;
        if (errors <= 20) $display("ERROR at %0t: %s", $time, s);
    endtask

    // The interrupt must be, on each system clock, what the enable, FIFO-not-empty and the
    // periodic output's IE and PEND of the clock before make it. Sampled on the falling edge, between the DUT's updates.
    bit irq_want = 0;
    int irq_bad = 0, irq_hi = 0, irq_lo = 0;
    always @(negedge clk_s) if (rst_s_n) begin
        if (irq !== irq_want) irq_bad++;
        if (irq) irq_hi++; else irq_lo++;
        irq_want = dut.irq_en && (dut.wp != dut.rp || (dut.pie && dut.ppend));
    end

    // Avalon-MM master, as the bridge drives it.
    task automatic rd(input logic [7:0] a, output logic [31:0] d);
        @(posedge clk_s); #1;
        address = a; read = 1;
        do @(posedge clk_s); while (waitrequest);
        #1 read = 0;
        while (!readdatavalid) @(posedge clk_s);
        d = readdata;
    endtask
    task automatic wr(input logic [7:0] a, input logic [31:0] d);
        @(posedge clk_s); #1;
        address = a; write = 1; writedata = d;
        do @(posedge clk_s); while (waitrequest);
        #1 write = 0;
    endtask

    // Expected timestamps per channel, a ring per channel (an array of queues is mixed up
    // between channels by Verilator 5.032).
    localparam int QN = 8192;
    longint unsigned expv [NCH][QN];
    bit expe [NCH][QN];                   // the edge expected: 1 falling
    int qh [NCH], qt [NCH];
    function automatic int qsize(int ch); return qt[ch] - qh[ch]; endfunction
    function automatic longint unsigned qfront(int ch); return expv[ch][qh[ch] % QN]; endfunction
    int generated [NCH], received [NCH], skipped [NCH];
    bit stop_edges = 0;

    // Drive channel ch's input to v now (never exactly on a sampling instant: the caller sees
    // to that), and expect its timestamp if the channel timestamps that edge.
    task automatic drive(int ch, bit v);
        tin[ch] = v;
        if (v ? EN_M[ch] : FL_M[ch]) begin
            expv[ch][qt[ch] % QN] = kq + 40; expe[ch][qt[ch] % QN] = !v; qt[ch]++;
            generated[ch]++;
        end
    endtask
    task automatic edges(int ch);
        int unsigned w;
        forever begin
            w = 600_000 + ($urandom % 5_400_000);     // 0.6 to 6 us low: the channels then give
                                                      // about two thirds of the rate drain() can read
            if (((w + $time) % TQ) == 0) w++;         // never exactly on a sampling instant
            #(w);
            if (stop_edges) break;
            drive(ch, 1);
            w = 20_000 + ($urandom % 200_000);         // 20 to 220 ns high
            if (((w + $time) % TQ) == 0) w++;
            #(w);
            drive(ch, 0);
        end
    endtask

    // Missed counts from the MISSED array.
    task automatic read_missed(output int m [NCH]);
        logic [31:0] d;
        for (int k = 0; k < MW; k++) begin
            rd(A_MISSED + 8'(4 * k), d);
            for (int j = 0; j < 4; j++) if (4 * k + j < NCH) m[4 * k + j] = int'(d[8*j +: 8]);
        end
    endtask

    task automatic check_event(int ch, longint unsigned ts, bit falling);
        int n = 0;
        while (qsize(ch) > 0 && qfront(ch) < ts) begin qh[ch]++; n++; end
        if (qsize(ch) == 0 || qfront(ch) != ts) begin
            fail($sformatf("ch%0d: timestamp %0d matches no edge (next expected %0d)", ch, ts, qfront(ch)));
            return;
        end
        if (expe[ch][qh[ch] % QN] != falling)
            fail($sformatf("ch%0d: timestamp %0d marked %s", ch, ts, falling ? "falling" : "rising"));
        qh[ch]++;
        received[ch]++;
        skipped[ch] += n;
    endtask

    localparam logic [7:0] A_ID = 8'h00, A_INFO = 8'h04, A_FREQ = 8'h08, A_STATUS = 8'h0c,
        A_CTRL = 8'h10, A_CLEAR = 8'h14, A_ENABLE = 8'h18, A_INTERNAL = 8'h1c,
        A_NOW_LO = 8'h20, A_NOW_HI = 8'h24, A_EVT = 8'h28, A_EVT_LO = 8'h2c, A_EVT_HI = 8'h30,
        A_FALLING = 8'h3c, A_MISSED = 8'h40;
    localparam logic [31:0] ALL = 32'((64'd1 << NCH) - 1);

    // Read the events in the FIFO, at most 256 (so that a busy bench cannot keep it here).
    task automatic drain();
        logic [31:0] e, lo, hi;
        repeat (256) begin
            rd(A_EVT, e);
            if (!e[31]) break;
            rd(A_EVT_LO, lo); rd(A_EVT_HI, hi);
            if (e[7:0] >= NCH) fail($sformatf("bad channel %0d", e[7:0]));
            else check_event(int'(e[7:0]), {hi, lo}, e[8]);
            if (e[30:9] != 0) fail($sformatf("EVT %h: reserved bits", e));
        end
    endtask

    // Compare with the counter at the start of the interval, independently
    // of the bench's sampling clocks. Step 7 borrows from the next period.
    task automatic check_delay();
        logic [31:0] evt, lo, hi;
        longint unsigned expected;
        for (int k = 0; k < 8; k++) begin
            for (int falling = 0; falling <= 1; falling++) begin
                @(posedge clk_f);
                #(312.5 * k + 156.25);
                expected = 8 * kf + k;
                tin[6] = !falling;
                #1_000_000;
                rd(A_EVT, evt); rd(A_EVT_LO, lo); rd(A_EVT_HI, hi);
                if (evt != (32'h80000006 | (falling << 8)) || {hi, lo} - 33 != expected)
                    fail($sformatf("delay: step %0d falling %0d event %h timestamp %0d expected %0d",
                                   k, falling, evt, {hi, lo} - 33, expected));
            end
        end
    endtask

    task automatic check_now();
        logic [31:0] lo, hi;
        longint unsigned k0, k1, v;
        k0 = kf;
        rd(A_NOW_LO, lo); rd(A_NOW_HI, hi);
        k1 = kf;
        v = {hi, lo};
        if (v[2:0] != 0 || v < 8 * k0 || v > 8 * k1) fail($sformatf("NOW %0d outside [%0d, %0d]", v, k0, k1));
    endtask

    // The periodic output. It changes on a clock edge, after that edge's samplers have sampled:
    // the instant of the edge itself is the last one before it.
    localparam logic [7:0] A_PEROUT = 8'h6c, A_PT_LO = 8'h70, A_PT_HI = 8'h74,
        A_PW_LO = 8'h78, A_PW_HI = 8'h7c;
    longint unsigned po_rise_cnt = 0, po_fall_cnt = 0;
    int po_rises = 0, po_falls = 0, po_merges = 0;
    always @(posedge pout) begin po_rise_cnt = dut.cnt_f; po_rises++; end
    always @(negedge pout) begin po_fall_cnt = dut.cnt_f; po_falls++; end
    // A pulse's beginning (the output may be high already: then there is no edge).
    longint unsigned po_begin_cnt = 0;
    int po_begins = 0;
    bit pout_q = 0, po_merged = 0;
    always @(negedge clk_f) pout_q = pout;
    always @(dut.pfire_f) begin po_begin_cnt = dut.cnt_f; po_begins++; po_merged = pout_q; end
    int po_unequal = 0;
    always @(negedge clk_f) if (dut.pout_r !== dut.plv_f) po_unequal++;
    int cntp_bad = 0;
    always @(negedge clk_f) if (dut.cnt_p != dut.cnt_f[60:0] + 61'd3) cntp_bad++;

    task automatic now(output longint unsigned v);
        logic [31:0] lo, hi;
        rd(A_NOW_LO, lo); rd(A_NOW_HI, hi);
        v = {hi, lo};
    endtask
    // Write a target and width and arm, as the driver does; fails if the hardware refuses.
    bit po_ie = 1;                        // with the output's interrupt enabled
    wire [31:0] po_en = {26'd0, po_ie, 3'd0, 2'b10};      // EN, and IE
    task automatic po_arm(longint unsigned t, longint unsigned w);
        logic [31:0] d;
        rd(A_PEROUT, d);
        if (d[0] || d[2]) fail($sformatf("PEROUT %h: armed or busy before arming", d));
        wr(A_PT_LO, t[31:0]); wr(A_PT_HI, t[63:32]);
        wr(A_PW_LO, w[31:0]); wr(A_PW_HI, w[63:32]);
        wr(A_PEROUT, po_en | 32'h1);
        rd(A_PEROUT, d);
        if (d[1:0] != 2'b11 && !d[3]) fail($sformatf("PEROUT %h after arming", d));
    endtask
    // One pulse at t (timestamp units) of width w: armed, waited for, checked.
    task automatic po_pulse(longint unsigned t, longint unsigned w, bit wait_fall);
        logic [31:0] d;
        longint unsigned wc;
        int r0, f0;
        logic [7:0] c0;
        r0 = po_begins; f0 = po_falls;
        rd(A_PEROUT, d); c0 = d[23:16];
        po_arm(t, w);
        while (po_begins == r0) @(posedge clk_f);
        if (po_begin_cnt != t / 8)
            fail($sformatf("pulse began at count %0d, target %0d / 8", po_begin_cnt, t));
        if (!po_merged && po_rise_cnt != t / 8)
            fail($sformatf("output rose at count %0d, target %0d / 8", po_rise_cnt, t));
        if (!pout) fail("the output is low after a pulse began");
        // The pulse's interrupt: up within a few system clocks (the toggle's three stages,
        // PEND, the interrupt's register), with no channel enabled and the FIFO empty.
        repeat (12) @(posedge clk_s);
        if (irq !== po_ie) fail($sformatf("interrupt %b after a pulse began, IE %b", irq, po_ie));
        rd(A_PEROUT, d);
        if (d[0] || !d[1] || d[2] || !d[3] || d[5] != po_ie || !d[6] || d[12:8] != 0
            || d[23:16] != 8'(c0 + 8'd1))
            fail($sformatf("PEROUT %h after a pulse (COUNT was %0d)", d, c0));
        if (po_merged) po_merges++;
        // Clearing PEND, as the driver does: nothing else changes, and the interrupt falls.
        wr(A_PEROUT, 32'h40);
        rd(A_PEROUT, d);
        if (d[0] || !d[1] || d[2] || !d[3] || d[5] != po_ie || d[6])
            fail($sformatf("PEROUT %h after PEND was cleared", d));
        if (irq) fail("interrupt still raised after PEND was cleared");
        rd(A_EVT, d); if (d != 0) fail($sformatf("EVT %h: an event in the output's phase", d));
        if (wait_fall) begin
            wc = (w / 8 < 4) ? 4 : w / 8;
            while (po_falls == f0) @(posedge clk_f);
            if (po_fall_cnt != t / 8 + wc)
                fail($sformatf("output fell at count %0d, expected %0d", po_fall_cnt, t / 8 + wc));
        end
    endtask

    // Put a known, unequal number of edges in each interval between
    // successive sampling clocks. An edge after phase 7 must count in
    // step 7 even though its first high sample is phase 0 of the next period.
    localparam logic [7:0] A_CAL = 8'hd4, A_COUNT = 8'hd8;
    task automatic burst(int ch, int n);
        logic [31:0] d;
        int want;
        tin[ch] = 1;
        wr(A_CAL, 256 + ch);
        rd(A_CAL, d);
        if (d != 32'h80200 + ch) fail($sformatf("CAL start %h", d));
        wr(A_CAL, 257);    // cannot replace a burst
        wr(A_ENABLE, (1 << ch) | 1);
        wr(A_FALLING, 1 << ch);
        rd(A_ENABLE, d); if (d != 1) fail("enabled during calibration");
        rd(A_FALLING, d); if (d != 0) fail("falling during calibration");
        rd(A_CAL, d); if (d != 32'h80200 + ch) fail("second start");
        repeat (32) @(posedge clk_s);
        tin[0] = 1;
        for (int k = 0; k < 8; k++) begin
            want = n * (k + 1);
            repeat (want) begin
                @(posedge clk_f);
                #(k * 312.5 + 156.25);
                force dut.cal_ring = 1'b1;
                #6100;
                force dut.cal_ring = 1'b0;
                #6100;
            end
        end
        rd(A_EVT, d); if (d != 32'h80000000) fail("other channel lost");
        tin[0] = 0;
        check_now();
        repeat (800) begin
            #1000000;
            rd(A_CAL, d);
            if (!d[9]) break;
        end
        if (d != 32'h80400 + ch) fail($sformatf("CAL completion %h", d));
        for (int k = 0; k < 8; k++) begin
            rd(A_COUNT + 8'(4*k), d);
            if (d != n * (k + 1)) fail($sformatf("step %0d got %0d want %0d", k, d, n*(k+1)));
        end
        rd(A_COUNT + 32, d); if (d != 0) fail("past CAL_COUNT");
        wr(A_ENABLE, 1 << ch);
        wr(A_FALLING, 1 << ch);
        repeat (10) @(posedge clk_s);
        rd(A_EVT, d); if (d != 0) fail("calibration leaked into FIFO");
        rd(A_MISSED + 8'(4*(ch/4)), d); if (d != 0) fail("calibration counted as missed");
        tin[ch] = 0;
        repeat (12) @(posedge clk_s);
        rd(A_EVT, d); if (d != 32'h80000100 + ch) fail("input not restored");
        wr(A_FALLING, 0);
        wr(A_ENABLE, 0);
        $display("calibration: channel %0d, %0d rising edges", ch, 36*n);
    endtask

    initial begin
        int unsigned seed, us;
        logic [31:0] d;
        int nmiss [NCH];
        int nirq, wrapped = 0;
        longint t0, t_end;
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        if (!$value$plusargs("us=%d", us)) us = 1000;
        void'($urandom(seed));
        for (int i = 0; i < NCH; i++) begin qh[i] = 0; qt[i] = 0; generated[i] = 0; received[i] = 0; skipped[i] = 0; end

        repeat (5) @(posedge clk_s);
        rst_s_n = 1;
        repeat (2) @(posedge clk_s);

        rd(A_ID, d); if (d != 32'h4D435443) fail($sformatf("ID %h", d));
        rd(A_INFO, d); if (d != {11'd0, 1'b1, 4'd0, 8'd6, 8'(NCH)}) fail($sformatf("INFO %h", d));
        rd(A_CTRL, d); if (d != 0) fail($sformatf("CTRL %h after reset", d));
        rd(A_ENABLE, d); if (d != 0) fail($sformatf("ENABLE %h after reset", d));
        rd(A_INTERNAL, d); if (d != 32'h0010_0000) fail($sformatf("INTERNAL %h", d));
        rd(A_FREQ, d); if (d != 32'd3_200_000_000) fail($sformatf("FREQ %0d", d));
        rd(A_STATUS, d); if (d[0] != 1 || d[15:8] != 0) fail($sformatf("STATUS %h", d));
        rd(A_CLEAR, d); if (d != 0) fail($sformatf("CLEAR reads %h", d));
        rd(A_FALLING, d); if (d != 0) fail($sformatf("FALLING %h after reset", d));
        rd(A_MISSED + 8'(4 * MW), d); if (d != 0) fail($sformatf("past MISSED reads %h", d));
        rd(A_CAL, d); if (d != 32'h80000) fail("CAL after reset");
        wr(A_CAL, 287);                  // channel 31 does not exist
        wr(A_ENABLE, 1); wr(A_CAL, 256);
        wr(A_ENABLE, 0);
        wr(A_FALLING, 2); wr(A_CAL, 257);
        wr(A_FALLING, 0);
        byteenable = 4'b0010; wr(A_CAL, 256); byteenable = 4'hf;
        rd(A_CAL, d); if (d != 32'h80000) fail("invalid CAL start");
        burst(8, 900);
        burst(20, 600);
        release dut.cal_ring;
        // ENABLE by bytes: byte 1 only, then the rest.
        byteenable = 4'b0010; wr(A_ENABLE, 32'hffff_ffff); byteenable = 4'hf;
        rd(A_ENABLE, d); if (d != (ALL & 32'h0000_ff00)) fail($sformatf("ENABLE %h after a byte-1 write", d));
        wr(A_ENABLE, EN_M);
        rd(A_ENABLE, d); if (d != EN_M) fail($sformatf("ENABLE %h", d));
        // FALLING likewise: byte 0 only, then the rest.
        byteenable = 4'b0001; wr(A_FALLING, 32'hffff_ffff); byteenable = 4'hf;
        rd(A_FALLING, d); if (d != (ALL & 32'h0000_00ff)) fail($sformatf("FALLING %h after a byte-0 write", d));
        wr(A_FALLING, FL_M);
        rd(A_FALLING, d); if (d != FL_M) fail($sformatf("FALLING %h", d));
        rd(A_ENABLE, d); if (d != EN_M) fail($sformatf("ENABLE %h after FALLING was written", d));
        // Edges before this time were ignored (channels disabled): none were generated.

        // One generator per channel (written out: Verilator 5.032 mixes up a fork in a loop).
        fork
            edges(0); edges(1); edges(2); edges(3); edges(4); edges(5); edges(6); edges(7);
            edges(8); edges(9); edges(10); edges(11); edges(12); edges(13); edges(14); edges(15);
            edges(16);
        join_none

        // Phase 1: interrupt driven. Events wait (interrupt off) for 20 us first; then on.
        #20_000_000;
        if (irq) fail("interrupt raised while disabled");
        wr(A_CTRL, 32'h1);
        rd(A_CTRL, d); if (d != 1) fail($sformatf("CTRL %h", d));
        nirq = 0;
        t_end = $time + 64'(us) * 1_000_000;
        while ($time < t_end) begin
            t0 = $time;
            while (!irq && $time - t0 < 20_000_000) @(posedge clk_s);
            if (!irq) begin fail("no interrupt for 20 us while edges arrive"); break; end
            nirq++;
            drain();
            check_now();
        end
        $display("phase 1: %0d interrupts", nirq);
        // Phase 2: stop reading for 1.2 ms: the FIFO fills and edges are missed, more than 256
        // on some channels, so the wrapping MISSED counts wrap.
        #1_200_000_000;
        rd(A_STATUS, d);
        if (d[15:8] != 64) fail($sformatf("FIFO level %0d after the pause, expected 64", d[15:8]));
        if (!irq) fail("no interrupt with a full FIFO");
        wr(A_CTRL, 32'h0);
        rd(A_CTRL, d);                    // the write has landed (a bridge delays it)
        repeat (2) @(posedge clk_s);
        if (irq) fail("interrupt still raised after IRQ_CTRL = 0");
        wr(A_CTRL, 32'h1);
        rd(A_CTRL, d);                    // the write has landed (a bridge delays it)
        repeat (2) @(posedge clk_s);
        if (!irq) fail("no interrupt after IRQ_CTRL = 1 with a full FIFO");
        // Phase 3: read again.
        repeat (200) begin drain(); #1_000_000; end
        // Stop the edges, let the last ones through, and read everything.
        stop_edges = 1;
        #7_000_000;  // let every generator finish its last low interval
        drain();
        // check_event recognizes misses by the following timestamp. End
        // each stream with an isolated pulse so even a last miss is seen.
        if ($time % TQ == 0) #1;
        for (int ch = 0; ch <= 16; ch++) drive(ch, 1);
        #1_000_000;
        for (int ch = 0; ch <= 16; ch++) drive(ch, 0);
        #1_000_000;
        drain();
        read_missed(nmiss);
        for (int i = 0; i < NCH; i++) begin
            if (qsize(i) != 0) fail($sformatf("ch%0d: %0d edges never arrived", i, qsize(i)));
            if (skipped[i] % 256 != nmiss[i])
                fail($sformatf("ch%0d: %0d edges skipped, MISSED says %0d", i, skipped[i], nmiss[i]));
            if (generated[i] != received[i] + skipped[i] + qsize(i))
                fail($sformatf("ch%0d: counts do not add up", i));
            $display("ch%0d: %0d edges, %0d received, %0d missed", i, generated[i], received[i], skipped[i]);
        end
        if (skipped[0] == 0) fail("phase 2 caused no missed edges");
        for (int i = 0; i < NCH; i++) if (skipped[i] >= 256) wrapped++;
        if (wrapped == 0) fail("no channel missed 256 edges or more: the wrap was not tested");

        // Clear: empties the FIFO and zeroes MISSED.
        stop_edges = 0;
        fork edges(1); join_none
        #20_000_000;
        rd(A_STATUS, d); if (d[15:8] == 0) fail("no events before the clear test");
        wr(A_CLEAR, 32'h1);
        rd(A_STATUS, d); if (d[15:8] > 1) fail($sformatf("FIFO level %0d after clear", d[15:8]));
        read_missed(nmiss);
        for (int i = 0; i < NCH; i++) if (nmiss[i] > 1) fail($sformatf("ch%0d: MISSED %0d after clear", i, nmiss[i]));
        rd(A_ENABLE, d); if (d != EN_M) fail($sformatf("ENABLE %h after clear", d));
        rd(A_FALLING, d); if (d != FL_M) fail($sformatf("FALLING %h after clear", d));
        rd(A_CTRL, d); if (d != 1) fail($sformatf("CTRL %h after clear", d));

        // ---- The periodic output.
        begin
            longint unsigned t, n0;
            int r0, f0;
            stop_edges = 1;
            #8_000_000;
            // Pulses of 1 us on a channel that timestamps both edges: every edge arrives.
            drain();
            read_missed(nmiss);
            r0 = received[6]; f0 = nmiss[6];
            repeat (50) begin
                int unsigned w;
                w = 3_000_000 + ($urandom % 1000); if ((($time + w) % TQ) == 0) w++;
                #(w); drive(6, 1);
                w = 1_000_000; if ((($time + w) % TQ) == 0) w++;
                #(w); drive(6, 0);
                drain();
            end
            #1_000_000; drain();
            read_missed(nmiss);
            if (received[6] != r0 + 100 || nmiss[6] != f0 || qsize(6) != 0)
                fail($sformatf("1 us pulses: %0d of 100 edges received, %0d missed", received[6] - r0, nmiss[6] - f0));
            check_delay();
            wr(A_ENABLE, 32'h0);              // no channel: the interrupt is the output's alone
            wr(A_FALLING, 32'h0);
            wr(A_CLEAR, 32'h1);
            rd(A_STATUS, d); if (d[15:8] != 0) fail("events left before the output's phase");
            if (irq) fail("interrupt raised with the FIFO empty and the output at rest");
            for (int i = 0; i < NCH; i++) begin qh[i] = qt[i]; end
            rd(A_PEROUT, d);
            if (d != 32'h8000_0000) fail($sformatf("PEROUT %h at rest", d));
            if (po_rises != 0) fail("the output rose before it was armed");
            // Armed without EN: refused.
            wr(A_PEROUT, 32'h1);
            rd(A_PEROUT, d); if (d[4:0] != 0) fail($sformatf("PEROUT %h after ARM without EN", d));
            // Without IE: a pulse sets PEND and raises no interrupt (po_pulse checks both);
            // then one whose PEND is left set: IE raises the interrupt, clearing EN clears PEND.
            po_ie = 0;
            wr(A_PEROUT, po_en);
            now(n0); po_pulse(n0 + 3000, 400, 1);
            r0 = po_begins;
            now(n0); po_arm(n0 + 3000, 400);
            while (po_begins == r0) @(posedge clk_f);
            repeat (12) @(posedge clk_s);
            rd(A_PEROUT, d); if (!d[6] || d[5]) fail($sformatf("PEROUT %h: PEND without IE", d));
            if (irq) fail("the output's interrupt raised without IE");
            wr(A_PEROUT, 32'h22);
            rd(A_PEROUT, d); if (d[6:5] != 2'b11) fail($sformatf("PEROUT %h after IE was set", d));
            if (!irq) fail("no interrupt after IE was set with PEND");
            wr(A_PEROUT, 32'h20);
            rd(A_PEROUT, d); if (d[6] || !d[5] || d[1]) fail($sformatf("PEROUT %h after EN was cleared", d));
            if (irq) fail("interrupt still raised after EN was cleared");
            po_ie = 1;
            wr(A_PEROUT, po_en);
            // Pulses of several widths, the target's low bits not zero; the width's floor.
            now(n0);
            po_pulse(n0 + 3001, 400, 1);
            now(n0); po_pulse(n0 + 2003, 0, 1);
            now(n0); po_pulse(n0 + 2002, 17, 1);
            now(n0); po_pulse(n0 + 2000, 64'h1_0000_0040, 0);   // long: still high below
            if (!pout) fail("a long pulse ended early");
            rd(A_PEROUT, d); if (!d[4]) fail($sformatf("PEROUT %h: level not high", d));
            // EN cleared: low within a few clocks, and stays.
            f0 = po_falls;
            wr(A_PEROUT, 32'h0);
            repeat (4) @(posedge clk_s);
            if (pout || po_falls != f0 + 1) fail("the output did not go low when disabled");
            // As the driver runs it: each pulse armed after the event of the one before,
            // random periods and widths, some pulses armed while the one before is high.
            wr(A_PEROUT, po_en);
            now(n0);
            t = n0 + 4000;
            repeat (60) begin
                longint unsigned w, gap;
                gap = 6000 + ($urandom % 20000);
                w = ($urandom % 4 == 0) ? gap + 4000 : 40 + ($urandom % 3000);
                po_pulse(t, w, 0);
                t = t + gap;
            end
            if (po_merges == 0) fail("no pulse began while the one before was high");
            // The last one's fall, then nothing more.
            wr(A_PEROUT, 32'h0);
            #1_000_000;
            if (pout) fail("the output is high at rest");
            wr(A_PEROUT, po_en);
            // Cancelled before its time: no pulse, BUSY clears, the target can be written.
            r0 = po_begins;
            now(n0);
            po_arm(n0 + 40_000, 400);
            wr(A_PT_LO, 32'h1234_5678);       // ignored while armed
            rd(A_PT_LO, d); if (d != 32'(n0 + 40_000)) fail("target written while armed");
            wr(A_PEROUT, po_en);
            rd(A_PEROUT, d); if (d[0]) fail($sformatf("PEROUT %h after a cancel", d));
            repeat (8) @(posedge clk_s);
            rd(A_PEROUT, d); if (d[2] || d[3] || d[6]) fail($sformatf("PEROUT %h: busy, fired or pending after a cancel", d));
            #40_000_000;
            if (po_begins != r0) fail("a cancelled pulse began");
            // A target already passed: never fires.
            now(n0);
            po_arm(n0 - 4000, 400);
            #20_000_000;
            rd(A_PEROUT, d); if (!d[0] || d[3]) fail($sformatf("PEROUT %h with a target in the past", d));
            if (po_begins != r0) fail("a target in the past fired");
            wr(A_PEROUT, 32'h0);
            repeat (8) @(posedge clk_s);
            rd(A_STATUS, d); if (d[15:8] != 0) fail("events in the FIFO after the output's phase");
            if (irq) fail("interrupt raised after the output's phase");
            if (po_unequal != 0) fail("the output's two registers differed");
            if (cntp_bad != 0) fail("the comparison counter was not the counter + 3");
            $display("periodic output: %0d pulses, %0d rising edges", po_begins, po_rises);
            wr(A_ENABLE, EN_M);
            wr(A_FALLING, FL_M);
            wr(A_CTRL, 32'h1);
            repeat (4) @(posedge clk_s);
        end

        if (irq_bad != 0) fail($sformatf("interrupt wrong on %0d clocks", irq_bad));
        if (irq_hi == 0 || irq_lo == 0) fail("interrupt never changed");
        $display("interrupt: high %0d clocks, low %0d", irq_hi, irq_lo);
        if (hub_mismatch != 0) fail($sformatf("cnt_out differed from the counter on %0d clocks", hub_mismatch));
        if (errors == 0) $display("PASS (seed %0d)", seed);
        else $fatal(1, "FAIL: %0d errors (seed %0d)", errors, seed);
        $finish;
    end
endmodule
