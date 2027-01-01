// Test bench for src/ts.sv (Verilator 5, --binary --timing).
//
// Pulses at random times on channels 0 to 16, which timestamp rising edges (0 to 5), both edges
// (6 to 11) or falling edges (12 to 16). The bench counts the sampling instants itself
// (both edges of every sampler clock), so it knows the exact
// timestamp each edge must get: the first sampling instant starts tick 1, bin 0. Events are read through the registers as Linux would and checked against that.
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
`timescale 1ps/1ps
module tb_ts #(parameter int PHASES = 12);
    localparam int NCH = 21;              // as the design: edges on 0 to 16, 17 to 20 idle
    localparam logic [31:0] INTERNAL = 32'h0010_0000, CAP_B = 32'h000c_ff00;
    // Rising edges: channels 0 to 11 (and the idle ones); falling edges: 6 to 16.
    localparam logic [31:0] EN_M = 32'h001e_0fff, FL_M = 32'h0001_ffc0;
    localparam int MW = (NCH + 3) / 4;
    localparam int TF2 = 1250;            // half period of the fast clock: 400 MHz
    localparam int TS2 = 5019;            // half period of the system clock: about 99.6 MHz

    localparam int HALF = PHASES/2;
    logic [HALF-1:0] clocks = '0;
    for (genvar k = 0; k < HALF; k++) begin : phase
        initial begin
            #(TF2 + k*TF2/HALF);
            forever begin
                clocks[k] = ~clocks[k];
                #TF2;
            end
        end
    end
    wire clk_f = clocks[0];
    logic clk_s = 0, rst_s_n = 0;
    always #TS2 clk_s = ~clk_s;

    logic [7:0]  address = 0;
    logic        read = 0, write = 0;
    logic [31:0] writedata = 0;
    logic [3:0]  byteenable = 4'hf;
    logic [31:0] readdata;
    logic        readdatavalid, waitrequest;
    wire cal_run;
    logic cal_in = 0;
    logic [NCH-1:0] tin = 0;
    logic        irq, pout;
    wire [1:0] mode;
    wire power, level, internal_signal;
    ts_skew_div source (.ring_clk(cal_in), .run(mode[0]), .fixed_div(mode[1]),
        .burst(cal_run), .ethernet(tin[20]), .power, .level, .sample(internal_signal));
    wire [NCH-1:0] pins = {internal_signal, tin[19:1], tin[0] | level};

    wire [NCH-1:0] sample_data, hit, direction;
    wire [63:0] cnt_f, tick [NCH];
    wire [$clog2(PHASES)-1:0] bin [NCH];
    ts_multiphase #(.PHASES(PHASES), .NCH(NCH), .CAP_B(CAP_B), .CAP_C(INTERNAL)) sampler (
        .clk_f, .clk_f90(clocks[PHASES/4]), .clk_s(clocks),
        .sample_in(sample_data), .cnt_f, .hit, .falling(direction), .tick, .bin);

    ts #(.BINS(PHASES), .NCH(NCH), .INTERNAL(INTERNAL), .HAS_SKEW(1), .HAS_PEROUT(1'b1)) dut (
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(address), .avs_read(read), .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(byteenable), .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest),
        .skew_mode(mode), .cal_run, .cal_in,
        .clk_f, .cnt_f, .sample_data, .hit, .falling(direction), .tick, .bin,
        .pll_locked(1'b1), .tin(pins), .irq(irq), .pout(pout),
        .clk_sel(), .clk_req(), .clk_done(1'b0), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b0));

    // The bench's own count of fast clock edges.
    longint unsigned kf = 0;
    always @(posedge clk_f) kf <= kf + 1;
    // The bench's count of sampling instants (both edges of every clock).
    longint unsigned kq = 0;
    always @(clocks) if ($time > 0) kq++;   // not the initial values at time 0
    // The counter copy for the SMTG hubs must equal the counter on every clock.
    int hub_mismatch = 0;
    always @(negedge clk_f) if (dut.cnt_out != dut.cnt_f) hub_mismatch++;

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
        irq_want = dut.u_raw.irq_en && (dut.u_raw.u_fifo.wp != dut.u_raw.u_fifo.rp || (dut.u_raw.u_perout.pie && dut.u_raw.u_perout.ppend));
    end

    // Drive the internal register port directly. tb_axi covers the adapter.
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
            expv[ch][qt[ch] % QN] = kq + PHASES - 1; expe[ch][qt[ch] % QN] = !v; qt[ch]++;
            generated[ch]++;
        end
    endtask
    function automatic bit on_sample(longint unsigned t);
        for (int k = 0; k < HALF; k++)
            if (t % TF2 == k*TF2/HALF) return 1;
        return 0;
    endfunction
    task automatic edges(int ch);
        int unsigned w;
        forever begin
            w = 600_000 + ($urandom % 5_400_000);     // 0.6 to 6 us low: the channels then give
                                                      // about two thirds of the rate drain() can read
            if (on_sample(w + $time)) w++;         // never exactly on a sampling instant
            #(w);
            if (stop_edges) break;
            drive(ch, 1);
            w = 20_000 + ($urandom % 200_000);         // 20 to 220 ns high
            if (on_sample(w + $time)) w++;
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
            if (e[23:16] >= NCH) fail($sformatf("bad channel %0d", e[23:16]));
            else begin
                int k;
                k = (int'(e[15:0]) * PHASES) >> 16;
                if (e[15:0] != ((2*k+1)*32768 + PHASES/2)/PHASES) fail("wrong default fraction");
                check_event(int'(e[23:16]), PHASES * {hi, lo} + k, e[30]);
            end
            if (e[29:24] != 0) fail($sformatf("EVT %h: reserved bits", e));
        end
    endtask

    task automatic check_now();
        logic [31:0] lo, hi;
        longint unsigned k0, k1, v;
        k0 = kf;
        rd(A_NOW_LO, lo); rd(A_NOW_HI, hi);
        k1 = kf;
        v = {hi, lo};
        if (v < k0 || v > k1) fail($sformatf("NOW %0d outside [%0d, %0d]", v, k0, k1));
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
    always @(dut.u_raw.u_perout.pfire_f) begin po_begin_cnt = dut.cnt_f; po_begins++; po_merged = pout_q; end
    int po_unequal = 0;
    always @(negedge clk_f) if (dut.u_raw.u_perout.pout_r !== dut.u_raw.u_perout.plv_f) po_unequal++;
    int cntp_bad = 0;
    always @(negedge clk_f) if (dut.u_raw.u_perout.cnt_p != dut.cnt_f + 64'd3) cntp_bad++;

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
    // One pulse at t (ticks) of width w: armed, waited for, checked.
    task automatic po_pulse(longint unsigned t, longint unsigned w, bit wait_fall);
        logic [31:0] d;
        longint unsigned wc;
        int r0, f0;
        logic [7:0] c0;
        r0 = po_begins; f0 = po_falls;
        rd(A_PEROUT, d); c0 = d[23:16];
        po_arm(t, w);
        while (po_begins == r0) @(posedge clk_f);
        if (po_begin_cnt != t)
            fail($sformatf("pulse began at count %0d, target %0d", po_begin_cnt, t));
        if (!po_merged && po_rise_cnt != t)
            fail($sformatf("output rose at count %0d, target %0d", po_rise_cnt, t));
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
            wc = (w < 4) ? 4 : w;
            while (po_falls == f0) @(posedge clk_f);
            if (po_fall_cnt != t + wc)
                fail($sformatf("output fell at count %0d, expected %0d", po_fall_cnt, t + wc));
        end
    endtask

    localparam logic [7:0] A_CHSEL = 8'h8c, A_CAL = 8'h98, A_BIN = 8'h9c, A_COUNT = 8'ha0,
        A_CAL_LO = 8'ha4, A_CAL_HI = 8'ha8;
    // Count actual ring edges, including two clocks of reset release.
    task automatic turns(int n);
        repeat (n) begin
            #3011 cal_in = 1;
            #3011 cal_in = 0;
        end
    endtask

    task automatic skew_source();
        logic [31:0] d;
        logic [20:0] seen;
        byteenable = 2; wr('hbc, 1); byteenable = 'hf;
        rd('hbc, d); if (d != 0) fail("skew byte mask");
        for (int m = 1; m <= 3; m += 2) begin
            wr('hbc, m);
            rd('hbc, d); if (d != m || !power || level) fail("skew start");
            wr(A_CAL, 256);
            rd(A_CAL, d); if (d || cal_run) fail("calibration during skew");
            wr(A_ENABLE, INTERNAL | 1);
            wr('hbc, 0);
            rd('hbc, d); if (d != m) fail("changed source during capture");
            turns(65537);
            if (level) fail("early skew edge");
            turns(1);
            if (!level || !internal_signal) fail("missing divided edge");
            repeat (30) @(posedge clk_s);
            seen = 0;
            repeat (2) begin
                rd(A_EVT, d);
                if (!d[31] || d[30]) fail("missing rising event");
                seen[d[20:16]] = 1;
            end
            if (seen != (INTERNAL | 1)) fail("wrong jumper pair");
            turns(m == 1 ? 65534 : 65535);
            if (!level) fail("short high half");
            turns(1);
            if (level) fail("long high half");
            turns(m == 1 ? 65534 : 65536);
            if (!level) fail("missing second rise");
            wr(A_ENABLE, 0);
            repeat (32) @(posedge clk_s);
            wr('hbc, 0);
            rd('hbc, d);
            if (d || level || power || internal_signal) fail("stop with stationary ring");
            wr(A_CLEAR, 1);
        end
    endtask

    // Put a known, unequal number of edges in each interval between
    // successive sampling clocks. An edge after the last phase belongs to
    // the final bin even though its first high sample is phase 0 of the next period.
    task automatic burst(int ch, int n);
        logic [31:0] d;
        int want;
        tin[ch] = 1;
        wr(A_CAL, 256 + ch);
        rd(A_CAL, d);
        if (d != 32'h200 + ch) fail($sformatf("CAL start %h", d));
        wr(8'hbc, 1);
        if (mode != 0 || !power) fail("skew during calibration");
        wr(A_CAL, 257);    // cannot replace a burst
        wr(A_ENABLE, (1 << ch) | 1);
        wr(A_FALLING, 1 << ch);
        rd(A_ENABLE, d); if (d != 1) fail("enabled during calibration");
        rd(A_FALLING, d); if (d != 0) fail("falling during calibration");
        rd(A_CAL, d); if (d != 32'h200 + ch) fail("second start");
        repeat (32) @(posedge clk_s);
        if (!cal_run) fail("calibration source disabled during burst");
        tin[0] = 1;
        for (int k = 0; k < PHASES; k++) begin
            want = n * (k + 1);
            repeat (want) begin
                @(posedge clk_f);
                #((2*k+1)*TF2/PHASES);
                cal_in = 1'b1;
                #6100;
                cal_in = 1'b0;
                #6100;
            end
        end
        rd(A_EVT, d); if ((d >> 16) != 32'h8000) fail("other channel lost");
        tin[0] = 0;
        check_now();
        repeat (800) begin
            #1000000;
            rd(A_CAL, d);
            if (!d[9]) break;
        end
        if (cal_run) fail("calibration source still enabled after burst");
        if (d != 32'h400 + ch) fail($sformatf("CAL completion %h", d));
        for (int k = 0; k < PHASES; k++) begin
            wr(A_BIN, k); rd(A_COUNT, d);
            if (d != n * (k + 1)) fail($sformatf("step %0d got %0d want %0d", k, d, n*(k+1)));
        end
        wr(A_ENABLE, 1 << ch);
        wr(A_FALLING, 1 << ch);
        repeat (10) @(posedge clk_s);
        rd(A_EVT, d); if (d != 0) fail("calibration leaked into FIFO");
        rd(A_MISSED + 8'(4*(ch/4)), d); if (d != 0) fail("calibration counted as missed");
        tin[ch] = 0;
        repeat (12) @(posedge clk_s);
        rd(A_EVT, d); if ((d >> 16) != 32'hc000 + ch) fail("input not restored");
        wr(A_FALLING, 0);
        wr(A_ENABLE, 0);
        repeat (20) @(posedge clk_s);
        wr(A_CAL, 2048 + ch);
        rd(A_CAL, d); if (d != 1024 + ch) fail("default command");
        $display("calibration: channel %0d, %0d rising edges", ch, PHASES*(PHASES+1)/2*n);
    endtask

    // Choose Q16 fractions a quarter and three quarters into each bin.
    // At 400 MHz, one Q16 step is 2.5 * 2^16 units of Q32 ns.
    function automatic logic [15:0] test_fraction(int ch, int k);
        return 16'((k * 65536 + (ch == 4 ? 16384 : 49152)) / PHASES);
    endfunction
    function automatic logic [63:0] test_center(int ch, int k);
        return 64'd163840 * test_fraction(ch, k);
    endfunction

    // Channels 4 and 20 differ only in address bit 4. Make these the first
    // replacements on both so they use the same bank. A truncated address
    // would then let the second table overwrite the first.
    task automatic calibration_tables();
        logic [31:0] d, lo, hi;
        logic [63:0] center;
        for (int ch = 4; ch <= 20; ch += 16) begin
            wr(A_CHSEL, ch);
            for (int k = 0; k < PHASES; k++) begin
                center = test_center(ch, k);
                wr(A_BIN, k);
                wr(A_CAL_LO, center[31:0]);
                wr(A_CAL_HI, center[63:32]);
            end
            wr(A_CAL, 32'h1000 | ch);
            repeat (100 * PHASES) begin
                rd(A_CAL, d);
                if (!d[9]) break;
            end
            if (d != 32'h400 + ch) fail($sformatf("ch%0d REPLACE: CAL %h", ch, d));
        end
        for (int ch = 4; ch <= 20; ch += 16) begin
            wr(A_CHSEL, ch);
            for (int k = 0; k < PHASES; k++) begin
                wr(A_BIN, k);
                rd(A_CAL_LO, lo); rd(A_CAL_HI, hi);
                if ({hi, lo} != test_center(ch, k))
                    fail($sformatf("ch%0d bin %0d: center %h expected %h", ch, k, {hi, lo}, test_center(ch, k)));
            end
        end
        wr(A_ENABLE, (1 << 4) | (1 << 20));
        repeat (12) @(posedge clk_s);
        for (int k = 0; k < PHASES; k++) begin
            for (int ch = 4; ch <= 20; ch += 16) begin
                @(posedge clk_f);
                #((2*k+1)*TF2/PHASES);
                tin[ch] = 1; #100_000;
                tin[ch] = 0;
                rd(A_EVT, d);
                if (d != {8'h80, 8'(ch), test_fraction(ch, k)})
                    fail($sformatf("ch%0d bin %0d: EVT %h expected fraction %h", ch, k, d, test_fraction(ch, k)));
            end
        end
        wr(A_ENABLE, 0);
        repeat (20) @(posedge clk_s);
        rd(A_EVT, d); if (d != 0) fail("extra event after calibrated edges");
        for (int ch = 4; ch <= 20; ch += 16) begin
            wr(A_CAL, 32'h800 | ch);
            rd(A_CAL, d); if (d != 32'h400 + ch) fail($sformatf("ch%0d DEFAULT: CAL %h", ch, d));
        end
        $display("calibration: checked readback and EVT fractions in all %0d bins on channels 4 and 20", PHASES);
    endtask

    // Fill with channel 20, leaving the cursor at 0. Then keep every
    // channel waiting. After each pop give the winner enough time to
    // request again before the next slot opens. Fixed priority would
    // keep granting channel 0. Read through the original backlog and
    // two full rotations, checking the actual bus-visible order.
    task automatic congestion();
        logic [31:0] d;
        int want;
        wr(A_ENABLE, ALL);
        repeat (12) @(posedge clk_s);
        @(posedge clk_f); #300;
        repeat (64) begin
            tin[NCH-1] = 1; #100_000;
            tin[NCH-1] = 0; #100_000;
        end
        rd(A_STATUS, d);
        if (d[28:16] != 64) fail("congestion: backlog not full");
        for (int j = 0; j < 64 + 2*NCH; j++) begin
            // Allow the refill and its acknowledgement back to clk_f.
            repeat (4) @(posedge clk_s);
            @(posedge clk_f); #300;
            tin = '1; #100_000;
            tin = '0; #100_000;
            if ((dut.u_raw.u_fifo.req_s ^ dut.u_raw.u_fifo.ack_s) !== '1)
                fail($sformatf("congestion: not all channels waiting before pop %0d", j));
            rd(A_EVT, d);
            want = j < 64 ? NCH - 1 : (j - 64) % NCH;
            if (d[31:16] != (16'h8000 | 16'(want)))
                fail($sformatf("congestion: pop %0d expected ch%0d got EVT %h", j, want, d));
        end
        wr(A_ENABLE, 0);
        repeat (12) @(posedge clk_s);
        // Flush the backlog plus at most one outstanding hit per input.
        repeat (64 + NCH + 1) rd(A_EVT, d);
        if (d != 0) fail("congestion: queue did not empty");
        wr(A_CLEAR, 1);
        $display("congestion: two complete rotations under sustained contention");
    endtask

    // One resolved edge per fast clock, several misses per system clock.
    // Drain only after the queue has filled, including a pending transfer.
    task automatic back_to_back();
        logic [31:0] d;
        int taken = 0;
        wr(A_ENABLE, 1);
        wr(A_FALLING, 1);
        repeat (10) @(posedge clk_s);
        @(posedge clk_f);
        #300;
        repeat (2048) begin
            tin[0] = ~tin[0];
            #(2*TF2);
        end
        repeat (12) @(posedge clk_s);
        wr(A_ENABLE, 0);
        wr(A_FALLING, 0);
        repeat (12) @(posedge clk_s);
        rd(A_STATUS, d); if (d[28:16] != 64) fail("rapid edges did not fill FIFO");
        repeat (66) begin
            rd(A_EVT, d);
            if (!d[31]) break;
            taken++;
        end
        rd(A_MISSED, d);
        if (taken != 65 || d != ((2048 - taken) % 256))
            fail($sformatf("rapid edges: %0d received, MISSED %0d", taken, d));
        wr(A_CLEAR, 1);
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

        rd(A_ID, d); if (d != 32'h4D435431) fail($sformatf("ID %h", d));
        rd(A_INFO, d); if (d != {8'd0, 4'b1111, 4'd0, 8'd6, 8'(NCH)}) fail($sformatf("INFO %h", d));
        rd(A_CTRL, d); if (d != 0) fail($sformatf("CTRL %h after reset", d));
        rd(A_ENABLE, d); if (d != 0) fail($sformatf("ENABLE %h after reset", d));
        rd(A_INTERNAL, d); if (d != 32'h0010_0000) fail($sformatf("INTERNAL %h", d));
        rd(A_FREQ, d); if (d != 400_000_000) fail($sformatf("FREQ %0d", d));
        rd(A_STATUS, d); if (d[0] != 1 || d[28:16] != 0) fail($sformatf("STATUS %h", d));
        if (!d[9]) fail("missing RESET");
        wr(A_CLEAR, 1);
        rd(A_STATUS, d); if (d[9]) fail("sticky RESET after CLEAR");
        rd(8'h80, d); if (d != 3) fail("VERSION");
        rd(8'h84, d); if (d != ALL) fail("IDLE");
        rd(8'h88, d); if (d != 0) fail("UNCERTAIN");
        for (int i = 0; i < 32; i++) begin
            wr(A_CHSEL, i);
            rd(8'h90, d); if (d != (i < NCH ? 32'h10000 + PHASES : 0)) fail("CHINFO");
        end
        wr(8'h9c, 65535);
        rd(A_COUNT, d); if (d != 0) fail("invalid CALBIN");
        rd(A_CLEAR, d); if (d != 0) fail($sformatf("CLEAR reads %h", d));
        rd(A_FALLING, d); if (d != 0) fail($sformatf("FALLING %h after reset", d));
        rd(A_MISSED + 8'(4 * MW), d); if (d != 0) fail($sformatf("past MISSED reads %h", d));
        rd(A_CAL, d); if (d != 32'h0) fail("CAL after reset");
        wr(A_CAL, 287);                  // channel 31 does not exist
        wr(A_ENABLE, 1); wr(A_CAL, 256);
        wr(A_ENABLE, 0);
        wr(A_FALLING, 2); wr(A_CAL, 257);
        wr(A_FALLING, 0);
        byteenable = 4'b0010; wr(A_CAL, 256); byteenable = 4'hf;
        rd(A_CAL, d); if (d != 32'h0) fail("invalid CAL start");
        skew_source();
        congestion();
        back_to_back();
        calibration_tables();
        burst(8, 200);
        burst(20, 125);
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
        if (d[28:16] != 64) fail($sformatf("FIFO level %0d after the pause, expected 64", d[28:16]));
        if (!irq) fail("no interrupt with a full FIFO");
        wr(A_CTRL, 32'h0);
        rd(A_CTRL, d);                    // read back after the write
        repeat (2) @(posedge clk_s);
        if (irq) fail("interrupt still raised after IRQ_CTRL = 0");
        wr(A_CTRL, 32'h1);
        rd(A_CTRL, d);                    // read back after the write
        repeat (2) @(posedge clk_s);
        if (!irq) fail("no interrupt after IRQ_CTRL = 1 with a full FIFO");
        // Phase 3: read again.
        repeat (200) begin drain(); #1_000_000; end
        // Let every generator exit, drain pending records and freeze
        // the expected miss totals before the final pulse.
        stop_edges = 1;
        #8_000_000;
        drain();
        read_missed(nmiss);
        // check_event infers misses from gaps before a received event.
        // A last, short random pulse can itself lose its falling edge.
        // End each stream with a pulse that must get through both ways
        // where enabled, so even a trailing gap is checked against MISSED.
        @(posedge clk_f); #1;
        for (int i = 0; i <= 16; i++) drive(i, 1);
        #1_000_000;
        for (int i = 0; i <= 16; i++) drive(i, 0);
        #1_000_000;
        drain();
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
        rd(A_STATUS, d); if (d[28:16] == 0) fail("no events before the clear test");
        wr(A_CLEAR, 32'h1);
        rd(A_STATUS, d); if (d[28:16] > 1) fail($sformatf("FIFO level %0d after clear", d[28:16]));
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
                w = 3_000_000 + ($urandom % 1000); if (on_sample(w + $time)) w++;
                #(w); drive(6, 1);
                w = 1_000_000; if (on_sample(w + $time)) w++;
                #(w); drive(6, 0);
                drain();
            end
            #1_000_000; drain();
            read_missed(nmiss);
            if (received[6] != r0 + 100 || nmiss[6] != f0 || qsize(6) != 0)
                fail($sformatf("1 us pulses: %0d of 100 edges received, %0d missed", received[6] - r0, nmiss[6] - f0));
            wr(A_ENABLE, 32'h0);              // no channel: the interrupt is the output's alone
            wr(A_FALLING, 32'h0);
            wr(A_CLEAR, 32'h1);
            rd(A_STATUS, d); if (d[28:16] != 0) fail("events left before the output's phase");
            if (irq) fail("interrupt raised with the FIFO empty and the output at rest");
            for (int i = 0; i < NCH; i++) begin qh[i] = qt[i]; end
            rd(A_PEROUT, d);
            if (d != 0) fail($sformatf("PEROUT %h at rest", d));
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
            #110_000_000;
            if (po_begins != r0) fail("a cancelled pulse began");
            // A target already passed: never fires.
            now(n0);
            po_arm(n0 - 4000, 400);
            #20_000_000;
            rd(A_PEROUT, d); if (!d[0] || d[3]) fail($sformatf("PEROUT %h with a target in the past", d));
            if (po_begins != r0) fail("a target in the past fired");
            wr(A_PEROUT, 32'h0);
            repeat (8) @(posedge clk_s);
            rd(A_STATUS, d); if (d[28:16] != 0) fail("events in the FIFO after the output's phase");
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
