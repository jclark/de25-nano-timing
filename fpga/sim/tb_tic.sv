// Test bench for src/tic.sv (Verilator 5, --binary --timing).
//
// Rising edges at random times on all channels. The bench counts fast clock edges itself, so
// it knows the exact timestamp each edge must get: the number of fast clock edges before it,
// plus 2. Events are read through the registers as Linux would and checked against that.
// Phases: 1. read whenever the interrupt is raised (as a driver would); 2. stop reading, so the
// FIFO fills and edges are missed; 3. read again (polling). The interrupt is checked on every
// system clock: one clock after the enable and a non-empty FIFO, and only then. Each channel's events must be its edges in order with some skipped, every
// received timestamp exact, and the skipped edges equal to the MISSED counts. NOW snapshots
// are checked against the bench's count at the time of the read. The clear bit is tested last.
// Plusargs: +seed=N, +us=N (length of phase 1 in microseconds).
`timescale 1ps/1ps
module tb_tic;
    localparam int NCH = 4;
    localparam int TF2 = 1250;            // half period of the fast clock: 400 MHz
    localparam int TS2 = 5019;            // half period of the system clock: about 99.6 MHz

    logic clk_f = 0, clk_s = 0, rst_s_n = 0;
    always #TF2 clk_f = ~clk_f;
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
    // tic_bridge (an altera_avalon_mm_bridge, as fpga/tcl/tic_fabric.tcl makes it), whose
    // master side drives the TIC.
    logic [7:0]  m_address;
    logic        m_read, m_write, m_readdatavalid, m_waitrequest;
    logic [31:0] m_writedata, m_readdata;
    logic [3:0]  m_byteenable;
    tic_bridge bridge (
        .clk(clk_s), .reset(!rst_s_n),
        .s0_waitrequest(waitrequest), .s0_readdata(readdata), .s0_readdatavalid(readdatavalid),
        .s0_burstcount(1'b1), .s0_writedata(writedata), .s0_address(address), .s0_write(write),
        .s0_read(read), .s0_byteenable(byteenable), .s0_debugaccess(1'b0),
        .m0_waitrequest(m_waitrequest), .m0_readdata(m_readdata),
        .m0_readdatavalid(m_readdatavalid), .m0_burstcount(), .m0_writedata(m_writedata),
        .m0_address(m_address), .m0_write(m_write), .m0_read(m_read),
        .m0_byteenable(m_byteenable), .m0_debugaccess());
    tic #(.NCH(NCH)) dut (
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(m_address), .avs_read(m_read), .avs_write(m_write),
        .avs_writedata(m_writedata), .avs_byteenable(m_byteenable), .avs_readdata(m_readdata),
        .avs_readdatavalid(m_readdatavalid), .avs_waitrequest(m_waitrequest),
        .clk_f(clk_f), .pll_locked(1'b1), .tin(tin), .irq(irq));
`else
    tic #(.NCH(NCH)) dut (
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(address), .avs_read(read), .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(byteenable), .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest),
        .clk_f(clk_f), .pll_locked(1'b1), .tin(tin), .irq(irq));
`endif

    // The bench's own count of fast clock edges.
    longint unsigned kf = 0;
    always @(posedge clk_f) kf <= kf + 1;
    // The counter copy for the SMTG hubs must equal the counter on every clock.
    int hub_mismatch = 0;
    always @(negedge clk_f) if (dut.cnt_out != dut.cnt_f) hub_mismatch++;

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

    // Expected timestamps per channel, in order.
    longint unsigned expq [NCH][$];
    int generated [NCH], received [NCH], skipped [NCH];
    bit stop_edges = 0;

    task automatic edges(int ch);
        int unsigned w;
        forever begin
            w = 300_000 + ($urandom % 2_700_000);     // 0.3 to 3 us low
            if (((w + $time) % TF2) == 0) w++;        // never exactly on a clock edge
            #(w);
            if (stop_edges) break;
            tin[ch] = 1;
            expq[ch].push_back(kf + 2);
            generated[ch]++;
            w = 20_000 + ($urandom % 200_000);         // 20 to 220 ns high
            if (((w + $time) % TF2) == 0) w++;
            #(w);
            tin[ch] = 0;
        end
    endtask

    task automatic check_event(int ch, longint unsigned ts);
        int n = 0;
        while (expq[ch].size() > 0 && expq[ch][0] < ts) begin void'(expq[ch].pop_front()); n++; end
        if (expq[ch].size() == 0 || expq[ch][0] != ts) begin
            fail($sformatf("ch%0d: timestamp %0d matches no edge", ch, ts));
            return;
        end
        void'(expq[ch].pop_front());
        received[ch]++;
        skipped[ch] += n;
    endtask

    // Read every event in the FIFO.
    task automatic drain();
        logic [31:0] e, lo, hi;
        forever begin
            rd(8'h20, e);
            if (!e[31]) break;
            rd(8'h24, lo); rd(8'h28, hi);
            if (e[7:0] >= NCH) fail($sformatf("bad channel %0d", e[7:0]));
            else check_event(int'(e[7:0]), {hi, lo});
        end
    endtask

    task automatic check_now();
        logic [31:0] lo, hi;
        longint unsigned k0, k1, v;
        k0 = kf;
        rd(8'h18, lo); rd(8'h1c, hi);
        k1 = kf;
        v = {hi, lo};
        if (v < k0 || v > k1) fail($sformatf("NOW %0d outside [%0d, %0d]", v, k0, k1));
    endtask

    initial begin
        int unsigned seed, us;
        logic [31:0] d;
        int nmiss [NCH];
        int nirq;
        longint t0, t_end;
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        if (!$value$plusargs("us=%d", us)) us = 1000;
        void'($urandom(seed));
        for (int i = 0; i < NCH; i++) begin generated[i] = 0; received[i] = 0; skipped[i] = 0; end

        repeat (5) @(posedge clk_s);
        rst_s_n = 1;
        repeat (2) @(posedge clk_s);

        rd(8'h00, d); if (d != 32'h54494331) fail($sformatf("ID %h", d));
        rd(8'h04, d); if (d[7:0] != NCH || d[15:8] != 6 || d[23:16] != 3) fail($sformatf("INFO %h", d));
        rd(8'h2c, d); if (d != 0) fail($sformatf("IRQ_CTRL %h after reset", d));
        rd(8'h08, d); if (d != 400_000_000) fail($sformatf("FREQ %0d", d));
        rd(8'h10, d); if (d[0] != 1 || d[15:8] != 0) fail($sformatf("STATUS %h", d));
        wr(8'h0c, 32'(1 << NCH) - 1);
        rd(8'h0c, d); if (d != 32'(1 << NCH) - 1) fail($sformatf("CTRL %h", d));
        // Edges before this time were ignored (channels disabled): none were generated.

        fork
            edges(0); edges(1); edges(2); edges(3);
        join_none

        // Phase 1: interrupt driven. Events wait (interrupt off) for 20 us first; then on.
        #20_000_000;
        if (irq) fail("interrupt raised while disabled");
        wr(8'h2c, 32'h1);
        rd(8'h2c, d); if (d != 1) fail($sformatf("IRQ_CTRL %h", d));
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
        // Phase 2: stop reading for 150 us: the FIFO fills and edges are missed.
        #150_000_000;
        rd(8'h10, d);
        if (d[15:8] != 64) fail($sformatf("FIFO level %0d after the pause, expected 64", d[15:8]));
        if (!irq) fail("no interrupt with a full FIFO");
        wr(8'h2c, 32'h0);
        rd(8'h2c, d);                     // the write has landed (a bridge delays it)
        repeat (2) @(posedge clk_s);
        if (irq) fail("interrupt still raised after IRQ_CTRL = 0");
        wr(8'h2c, 32'h1);
        rd(8'h2c, d);                     // the write has landed (a bridge delays it)
        repeat (2) @(posedge clk_s);
        if (!irq) fail("no interrupt after IRQ_CTRL = 1 with a full FIFO");
        // Phase 3: read again.
        repeat (200) begin drain(); #1_000_000; end
        // Stop the edges, let the last ones through, and read everything.
        stop_edges = 1;
        #4_000_000;
        drain();
        rd(8'h14, d);
        for (int i = 0; i < NCH; i++) nmiss[i] = int'(d[8*i +: 8]);
        for (int i = 0; i < NCH; i++) begin
            if (expq[i].size() != 0) fail($sformatf("ch%0d: %0d edges never arrived", i, expq[i].size()));
            if (skipped[i] != nmiss[i])
                fail($sformatf("ch%0d: %0d edges skipped, MISSED says %0d", i, skipped[i], nmiss[i]));
            if (generated[i] != received[i] + skipped[i] + expq[i].size())
                fail($sformatf("ch%0d: counts do not add up", i));
            $display("ch%0d: %0d edges, %0d received, %0d missed", i, generated[i], received[i], skipped[i]);
        end
        if (skipped[0] == 0) fail("phase 2 caused no missed edges");

        // Clear: empties the FIFO and zeroes MISSED.
        stop_edges = 0;
        fork edges(1); join_none
        #20_000_000;
        rd(8'h10, d); if (d[15:8] == 0) fail("no events before the clear test");
        wr(8'h0c, 32'h8000_0000 | (32'(1 << NCH) - 1));
        rd(8'h10, d); if (d[15:8] > 1) fail($sformatf("FIFO level %0d after clear", d[15:8]));
        rd(8'h14, d); if (d != 0) fail($sformatf("MISSED %h after clear", d));
        rd(8'h0c, d); if (d != 32'(1 << NCH) - 1) fail($sformatf("CTRL %h after clear", d));

        if (irq_bad != 0) fail($sformatf("interrupt wrong on %0d clocks", irq_bad));
        if (irq_hi == 0 || irq_lo == 0) fail("interrupt never changed");
        $display("interrupt: high %0d clocks, low %0d", irq_hi, irq_lo);
        if (hub_mismatch != 0) fail($sformatf("cnt_out differed from the counter on %0d clocks", hub_mismatch));
        if (errors == 0) $display("PASS (seed %0d)", seed);
        else $display("FAIL: %0d errors (seed %0d)", errors, seed);
        $finish;
    end
endmodule
