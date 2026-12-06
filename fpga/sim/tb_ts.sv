// Test bench for src/ts.sv (Verilator 5, --binary --timing).
//
// Rising edges at random times on all channels. The bench counts the sampling instants itself
// (every quarter period: both edges of the 0 and 90 degree clocks), so it knows the exact
// timestamp each edge must get: the number of instants before it, plus 20. Events are read through the registers as Linux would and checked against that.
// Phases: 1. read whenever the interrupt is raised (as a driver would); 2. stop reading, so the
// FIFO fills and edges are missed; 3. read again (polling). The interrupt is checked on every
// system clock: one clock after the enable and a non-empty FIFO, and only then. Each channel's events must be its edges in order with some skipped, every
// received timestamp exact, and the skipped edges equal to the MISSED counts (mod 256: they wrap). NOW snapshots
// are checked against the bench's count at the time of the read. The clear bit is tested last.
// Plusargs: +seed=N, +us=N (length of phase 1 in microseconds).
`timescale 1ps/1ps
module tb_ts;
    localparam int NCH = 17;
    localparam int MW = (NCH + 3) / 4;
    localparam int TF2 = 1250;            // half period of the fast clock: 400 MHz
    localparam int TS2 = 5019;            // half period of the system clock: about 99.6 MHz

    localparam int TQ = TF2 / 2;          // a quarter period
    logic clk_f = 0, clk_f90 = 0, clk_s = 0, rst_s_n = 0;
    always #TF2 clk_f = ~clk_f;
    initial begin #TQ; forever #TF2 clk_f90 = ~clk_f90; end
    always #TS2 clk_s = ~clk_s;

    logic [7:0]  address = 0;
    logic        read = 0, write = 0;
    logic [31:0] writedata = 0;
    logic [3:0]  byteenable = 4'hf;
    logic [31:0] readdata;
    logic        readdatavalid, waitrequest;
    logic [NCH-1:0] tin = 0;
    logic        irq;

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
    ts #(.NCH(NCH), .CAP_B(32'h0000_ff00)) dut (
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(m_address), .avs_read(m_read), .avs_write(m_write),
        .avs_writedata(m_writedata), .avs_byteenable(m_byteenable), .avs_readdata(m_readdata),
        .avs_readdatavalid(m_readdatavalid), .avs_waitrequest(m_waitrequest),
        .clk_f(clk_f), .clk_f90(clk_f90), .clk_a0(clk_f), .clk_a90(clk_f90), .pll_locked(1'b1), .tin(tin), .irq(irq),
        .clk_sel(), .clk_req(), .clk_done(1'b0), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b0), .mac_src(3'd0), .mac_chosen(1'b0), .mac_locked(1'b0),
        .mac_lost(1'b0), .mac_dead(1'b0));
`else
    ts #(.NCH(NCH), .CAP_B(32'h0000_ff00)) dut (
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(address), .avs_read(read), .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(byteenable), .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest),
        .clk_f(clk_f), .clk_f90(clk_f90), .clk_a0(clk_f), .clk_a90(clk_f90), .pll_locked(1'b1), .tin(tin), .irq(irq),
        .clk_sel(), .clk_req(), .clk_done(1'b0), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b0), .mac_src(3'd0), .mac_chosen(1'b0), .mac_locked(1'b0),
        .mac_lost(1'b0), .mac_dead(1'b0));
`endif

    // The bench's own count of fast clock edges.
    longint unsigned kf = 0;
    always @(posedge clk_f) kf <= kf + 1;
    // The bench's count of sampling instants (edges of either clock).
    longint unsigned kq = 0;
    always @(clk_f or clk_f90) if ($time > 0) kq++;   // not the initial values at time 0
    // The counter copy for the SMTG hubs must equal the counter on every clock.
    int hub_mismatch = 0;
    always @(negedge clk_f) if (dut.cnt_out != {dut.cnt_f[61:0], 2'b00}) hub_mismatch++;

    int errors = 0;
    task automatic fail(string s);
        errors++;
        if (errors <= 20) $display("ERROR at %0t: %s", $time, s);
    endtask

    // The interrupt must be, on each system clock, the enable and FIFO-not-empty of the clock
    // before. Sampled on the falling edge, between the DUT's updates.
    bit irq_want = 0;
    int irq_bad = 0, irq_hi = 0, irq_lo = 0;
    always @(negedge clk_s) if (rst_s_n) begin
        if (irq !== irq_want) irq_bad++;
        if (irq) irq_hi++; else irq_lo++;
        irq_want = dut.irq_en && (dut.wp != dut.rp);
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
    int qh [NCH], qt [NCH];
    function automatic int qsize(int ch); return qt[ch] - qh[ch]; endfunction
    function automatic longint unsigned qfront(int ch); return expv[ch][qh[ch] % QN]; endfunction
    int generated [NCH], received [NCH], skipped [NCH];
    bit stop_edges = 0;

    task automatic edges(int ch);
        int unsigned w;
        forever begin
            w = 600_000 + ($urandom % 5_400_000);     // 0.6 to 6 us low: 17 channels then give
                                                      // about half the rate drain() can read
            if (((w + $time) % TQ) == 0) w++;         // never exactly on a sampling instant
            #(w);
            if (stop_edges) break;
            tin[ch] = 1;
            expv[ch][qt[ch] % QN] = kq + 20; qt[ch]++;
            generated[ch]++;
            w = 20_000 + ($urandom % 200_000);         // 20 to 220 ns high
            if (((w + $time) % TF2) == 0) w++;
            #(w);
            tin[ch] = 0;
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

    task automatic check_event(int ch, longint unsigned ts);
        int n = 0;
        while (qsize(ch) > 0 && qfront(ch) < ts) begin qh[ch]++; n++; end
        if (qsize(ch) == 0 || qfront(ch) != ts) begin
            fail($sformatf("ch%0d: timestamp %0d matches no edge (next expected %0d)", ch, ts, qfront(ch)));
            return;
        end
        qh[ch]++;
        received[ch]++;
        skipped[ch] += n;
    endtask

    localparam logic [7:0] A_ID = 8'h00, A_INFO = 8'h04, A_FREQ = 8'h08, A_STATUS = 8'h0c,
        A_CTRL = 8'h10, A_CLEAR = 8'h14, A_ENABLE = 8'h18, A_INTERNAL = 8'h1c,
        A_NOW_LO = 8'h20, A_NOW_HI = 8'h24, A_EVT = 8'h28, A_EVT_LO = 8'h2c, A_EVT_HI = 8'h30,
        A_MISSED = 8'h40;
    localparam logic [31:0] ALL = 32'((64'd1 << NCH) - 1);

    // Read the events in the FIFO, at most 256 (so that a busy bench cannot keep it here).
    task automatic drain();
        logic [31:0] e, lo, hi;
        repeat (256) begin
            rd(A_EVT, e);
            if (!e[31]) break;
            rd(A_EVT_LO, lo); rd(A_EVT_HI, hi);
            if (e[7:0] >= NCH) fail($sformatf("bad channel %0d", e[7:0]));
            else check_event(int'(e[7:0]), {hi, lo});
        end
    endtask

    task automatic check_now();
        logic [31:0] lo, hi;
        longint unsigned k0, k1, v;
        k0 = kf;
        rd(A_NOW_LO, lo); rd(A_NOW_HI, hi);
        k1 = kf;
        v = {hi, lo};
        if (v < 4 * k0 || v > 4 * k1) fail($sformatf("NOW %0d outside [%0d, %0d]", v, k0, k1));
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
        rd(A_INFO, d); if (d != {16'd0, 8'd6, 8'(NCH)}) fail($sformatf("INFO %h", d));
        rd(A_CTRL, d); if (d != 0) fail($sformatf("CTRL %h after reset", d));
        rd(A_ENABLE, d); if (d != 0) fail($sformatf("ENABLE %h after reset", d));
        rd(A_INTERNAL, d); if (d != 32'h0001_0000) fail($sformatf("INTERNAL %h", d));
        rd(A_FREQ, d); if (d != 1_600_000_000) fail($sformatf("FREQ %0d", d));
        rd(A_STATUS, d); if (d[0] != 1 || d[15:8] != 0) fail($sformatf("STATUS %h", d));
        rd(A_CLEAR, d); if (d != 0) fail($sformatf("CLEAR reads %h", d));
        rd(8'h3c, d); if (d != 0) fail($sformatf("unused 0x3c reads %h", d));
        rd(A_MISSED + 8'(4 * MW), d); if (d != 0) fail($sformatf("past MISSED reads %h", d));
        // ENABLE by bytes: byte 1 only, then the rest.
        byteenable = 4'b0010; wr(A_ENABLE, 32'hffff_ffff); byteenable = 4'hf;
        rd(A_ENABLE, d); if (d != (ALL & 32'h0000_ff00)) fail($sformatf("ENABLE %h after a byte-1 write", d));
        wr(A_ENABLE, ALL);
        rd(A_ENABLE, d); if (d != ALL) fail($sformatf("ENABLE %h", d));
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
        #4_000_000;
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
        rd(A_ENABLE, d); if (d != ALL) fail($sformatf("ENABLE %h after clear", d));
        rd(A_CTRL, d); if (d != 1) fail($sformatf("CTRL %h after clear", d));

        if (irq_bad != 0) fail($sformatf("interrupt wrong on %0d clocks", irq_bad));
        if (irq_hi == 0 || irq_lo == 0) fail("interrupt never changed");
        $display("interrupt: high %0d clocks, low %0d", irq_hi, irq_lo);
        if (hub_mismatch != 0) fail($sformatf("cnt_out differed from the counter on %0d clocks", hub_mismatch));
        if (errors == 0) $display("PASS (seed %0d)", seed);
        else $fatal(1, "FAIL: %0d errors (seed %0d)", errors, seed);
        $finish;
    end
endmodule
