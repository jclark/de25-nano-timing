// Test bench for src/tsclk.sv with src/ts.sv (Verilator 5, --binary --timing).
//
// References: 1 a steady 10 MHz, 2 another (the "TCXO"), 3 held high (no board), 4 10 MHz 1%
// off. A short gate (2^12 clocks of 50 MHz) stands in for the design's 10 ms. The PLLs are
// stand-ins: locked rises 2 us after reset is released if the chosen reference toggles, and
// never otherwise (reference 2 can be made to fail to lock).
// Checks:
//  1. REFOK = references 1 and 2 only.
//  2. The MAC's clock: reference 2 (MAC_PREF lists 2 first), chosen and locked.
//  3. CLKSEL 1: busy, then done; STATUS shows reference 1, not failed; the PLL was held in reset
//     while the mux changed.
//  4. CLKSEL 3 (not present): fails at once, stays on reference 1.
//  5. CLKSEL 2 with its lock broken: times out, goes back to reference 0, fails.
//  6. A divider: channel 1 (reference 1's) with DIV 9 timestamps every 10th edge of its 10 MHz:
//     successive timestamps 1 us = 1600 units apart (the counter's clock is the bench's own
//     400 MHz, exactly 40 times the reference).
`timescale 1ps/1ps
module tb_clk;
    localparam int NCH = 3;               // 0: an ordinary input, 1: reference 1, 2: reference 2
    localparam int TF2 = 1250;            // fast clock: 400 MHz
    localparam int TS2 = 5000;            // system clock: 100 MHz
    localparam int T50 = 10000;           // 50 MHz
    localparam int TQ = TF2 / 2;

    logic clk_f = 0, clk_f90 = 0, clk_s = 0, clk50 = 0, rst_s_n = 0;
    always #TF2 clk_f = ~clk_f;
    initial begin #TQ; forever #TF2 clk_f90 = ~clk_f90; end
    always #TS2 clk_s = ~clk_s;
    always #T50 clk50 = ~clk50;

    // References: 10 MHz exactly (in step with the fast clock, so the divider check is exact),
    // another 10 MHz offset in phase, a steady one, one 1% fast.
    logic [3:0] refs = 4'b0100;
    initial begin #333; forever #(40 * TF2) refs[0] = ~refs[0]; end
    initial begin #12345; forever #50000 refs[1] = ~refs[1]; end
    initial forever #49505 refs[3] = ~refs[3];

    // Stand-in PLLs.
    logic ts_ref, ts_rst, ts_lk = 0, mac_ref, mac_rst, mac_lk = 0;
    logic break2 = 0;
    logic [2:0] ts_cur;
    // Sampled on the bench's fast clock: 2 us (800 clocks) after reset, locked if the reference
    // toggled.
    int ts_t = 0, ts_e = 0, mac_t = 0, mac_e = 0;
    logic ts_last = 0, mac_last = 0;
    always @(posedge clk_f) begin
        if (ts_rst) begin ts_lk = 0; ts_t = 0; ts_e = 0; end
        else if (!ts_lk && ts_t < 800) begin
            ts_t++; if (ts_ref != ts_last) ts_e++;
            if (ts_t == 800) ts_lk = (ts_e > 10) && !(break2 && ts_cur == 3'd2);
        end
        ts_last = ts_ref;
        if (mac_rst) begin mac_lk = 0; mac_t = 0; mac_e = 0; end
        else if (!mac_lk && mac_t < 800) begin
            mac_t++; if (mac_ref != mac_last) mac_e++;
            if (mac_t == 800) mac_lk = (mac_e > 10);
        end
        mac_last = mac_ref;
    end

    logic [2:0] clk_sel, mac_src;
    logic clk_req, clk_done, clk_fail, mac_chosen;
    logic [3:0] ref_ok;
    tsclk #(.NREF(4), .MAC_PREF(32'h0000_0402), .GATE_LOG2(12), .EXPECT(819), .TOL(2),
            .SETTLE_LOG2(6)) u_clk (
        .clk50(clk50), .ref_in(refs), .ref_ok(ref_ok),
        .ts_ref(ts_ref), .ts_pll_rst(ts_rst), .ts_locked(ts_lk), .ts_sel(clk_sel),
        .ts_req(clk_req), .ts_done(clk_done), .ts_cur(ts_cur), .ts_fail(clk_fail),
        .mac_ref(mac_ref), .mac_pll_rst(mac_rst), .mac_locked(mac_lk), .mac_src(mac_src),
        .mac_chosen(mac_chosen));

    logic [7:0]  address = 0;
    logic        read = 0, write = 0;
    logic [31:0] writedata = 0;
    logic [31:0] readdata;
    logic        readdatavalid, waitrequest, irq;
    logic [NCH-1:0] tin;
    assign tin = {refs[1], refs[0], 1'b0};
    ts #(.NCH(NCH), .INTERNAL(32'd0), .NREF(4), .REF_INFO(32'h9453_9251),
         .PRESCALE(32'h6), .DIV_DEF(99)) dut (
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(address), .avs_read(read), .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(4'hf), .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest),
        .clk_f(clk_f), .clk_f90(clk_f90), .clk_a0(clk_f), .clk_a90(clk_f90), .pll_locked(ts_lk),
        .tin(tin), .cnt_out(), .irq(irq),
        .clk_sel(clk_sel), .clk_req(clk_req), .clk_done(clk_done), .clk_cur(ts_cur),
        .clk_fail(clk_fail), .ref_ok({3'd0, ref_ok}), .mac_src(mac_src), .mac_chosen(mac_chosen),
        .mac_locked(mac_lk));

    task automatic rd(input logic [7:0] a, output logic [31:0] d);
        @(posedge clk_s); address <= a; read <= 1;
        do @(posedge clk_s); while (waitrequest);
        read <= 0;
        while (!readdatavalid) @(posedge clk_s);
        d = readdata;
    endtask
    task automatic wr(input logic [7:0] a, input logic [31:0] d);
        @(posedge clk_s); address <= a; writedata <= d; write <= 1;
        do @(posedge clk_s); while (waitrequest);
        write <= 0;
    endtask
    int errors = 0;
    task automatic check(input bit ok, input string what);
        if (!ok) begin errors++; $display("FAIL: %s", what); end
        else $display("ok: %s", what);
    endtask
    task automatic switch_to(input int r, output logic [31:0] st);
        logic [31:0] d;
        wr(8'h34, r);
        rd(8'h0c, d);
        do rd(8'h0c, st); while (st[1]);
    endtask

    // The PLL must be in reset whenever the mux changes.
    logic [2:0] last_mux = 0;
    always @(posedge clk50) begin
        if (ts_cur != last_mux && !ts_rst) begin errors++; $display("FAIL: mux changed out of reset"); end
        last_mux <= ts_cur;
    end

    initial begin
        logic [31:0] d, st, lo, hi;
        logic [63:0] t, prev;
        int n;
        repeat (10) @(posedge clk_s);
        rst_s_n = 1;
        // Three gates and the MAC's lock.
        #(3 * 4096 * 2 * T50 + 20_000_000);

        rd(8'h04, d); check(d[19:16] == 4, $sformatf("INFO NREF 4 (%h)", d));
        rd(8'h38, d); check(d == 32'h3, $sformatf("REFOK 3 (%h)", d));
        rd(8'h3c, d); check(d[2:0] == 2 && d[8] && d[9], $sformatf("MACCLK reference 2, chosen, locked (%h)", d));
        rd(8'h60, d); check(d == 32'h9453_9251, "REFINFO");
        rd(8'h64, d); check(d == 10_000_000, "REFFREQ");
        rd(8'h68, d); check(d == 32'h6, "DIVMASK");
        rd(8'h80, d); check(d == 0, "DIV[0] 0 (no divider)");
        rd(8'h84, d); check(d == 99, "DIV[1] default");
        rd(8'h0c, d); check(d[0] && d[6:4] == 0 && !d[1], $sformatf("STATUS: locked on reference 0 (%h)", d));

        switch_to(1, st);
        check(st[0] && st[6:4] == 1 && !st[2], $sformatf("switch to 1 (%h)", st));
        switch_to(3, st);
        check(st[6:4] == 1 && st[2], $sformatf("switch to 3 (absent) fails, stays on 1 (%h)", st));
        break2 = 1;
        switch_to(2, st);
        check(st[6:4] == 0 && st[2] && st[0], $sformatf("switch to 2 (no lock) goes back to 0 (%h)", st));
        break2 = 0;
        switch_to(1, st);
        check(st[6:4] == 1 && !st[2], $sformatf("switch to 1 again (%h)", st));
        rd(8'h3c, d); check(d[2:0] == 2 && d[8], $sformatf("MACCLK unchanged (%h)", d));

        // The divider.
        wr(8'h14, 1);
        wr(8'h84, 9);
        wr(8'h18, 32'h2);
        n = 0; prev = 0;
        while (n < 20) begin
            rd(8'h28, d);
            if (d[31]) begin
                rd(8'h2c, lo); rd(8'h30, hi);
                t = {hi, lo};
                if (d[7:0] != 1) begin errors++; $display("FAIL: event on channel %0d", d[7:0]); end
                if (n > 0 && t - prev != 1600) begin
                    errors++; $display("FAIL: divided timestamps %0d apart", t - prev);
                end
                prev = t; n++;
            end
        end
        check(1, "20 divided timestamps (failures above if not 1600 apart)");
        rd(8'h40, d); check(d[15:8] == 0, $sformatf("no missed edges on channel 1 (%h)", d));

        if (errors == 0) $display("PASS"); else $display("FAILED: %0d", errors);
        $finish;
    end
endmodule
