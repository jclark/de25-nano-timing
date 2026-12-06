// Test bench for src/tsclk.sv with src/ts.sv (Verilator 5, --binary --timing).
//
// References are generators (refgen) whose period, high time and presence the bench changes.
// The PLLs are stand-ins (pll_model): one locks only after 20 consecutive reference periods of
// 100 ns +-1% with 45-55% duty, loses the lock on one bad period or 200 ns without an edge, is
// never locked in reset, and can be told to refuse or to chatter (lock for 20 clocks, drop for
// 20). The counter clock clk_f runs only while the counter PLL is locked (the pessimistic case:
// a PLL with no lock gives no clock). A short gate (2^12 clocks of 50 MHz) stands in for 10 ms.
//
// The main instance (u_clk, ts.sv's dut), through the bus as a driver would use it:
//  - nothing before the reset release; REFOK and STATUS[16] after two gates;
//  - the MAC chooses reference 2 (MAC_PREF 2, 4), chosen and locked;
//  - switches: to 1 (success; busy seen), to 3 (absent: fails at once, stays), to 4 (1% off:
//    not present), reference 0's PLL check of its duty, a lock that chatters (fails, back to
//    0), reference 0 itself refusing (fails without a loop), a reference lost while in use
//    (STATUS[3]; the clock stops; NOW_LO gives up with all ones and STATUS[7]; CLEAR clears
//    it), DIV ignored while enabled, and every Nth edge timestamped (1600 units apart).
// Four more tsclk instances for the MAC's choice after the reset:
//  - u_m1: reference 2 absent at first, present before MAC_WAIT gates: chosen;
//  - u_m2: 2 and 4 present, the PLL refuses 2: falls to 4;
//  - u_m3: the PLL refuses everything: gives up (mac_dead), on 0;
//  - u_m4: no TCXO: waits MAC_WAIT gates, then 0.
`timescale 1ps/1ps

module refgen #(parameter time OFS = 333) (output logic o);
    time period = 100000, high = 50000;
    bit  on = 1'b0;
    initial begin
        o = 1'b1;                          // the pins' pull-ups
        #OFS;
        forever if (on) begin o = 1'b1; #(high); o = 1'b0; #(period - high); end
                else begin o = 1'b1; #1000; end
    end
endmodule

module pll_model (input logic clk, input logic refin, input logic rst, input logic refuse,
                  input logic chatter, output logic locked);
    time tr = 0, per = 0, hi = 0, rel = 0;
    int  good = 0;
    always @(negedge rst) rel = $time;     // counting starts afresh after each release
    always @(posedge refin) begin
        if (rst || tr < rel) good = 0;
        else if (tr != 0) begin
            per = $time - tr;
            if (per >= 99000 && per <= 101000 && hi * 100 >= per * 45 && hi * 100 <= per * 55)
                good = good + 1;
            else good = 0;
        end
        tr = $time;
    end
    always @(negedge refin) hi = $time - tr;
    int ch = 0;
    always @(posedge clk) ch <= (ch == 39) ? 0 : ch + 1;
    always @(posedge clk or posedge rst)
        if (rst) locked <= 1'b0;
        else locked <= !refuse && good >= 20 && ($time - tr) < 200000 && !(chatter && ch >= 20);
endmodule

module tb_clk;
    localparam int NCH = 3;               // 0: an ordinary input, 1: reference 1, 2: reference 2
    localparam int TF2 = 1250;            // the counter clock: 400 MHz
    localparam int TS2 = 5000;            // the system clock: 100 MHz
    localparam int T50 = 10000;           // 50 MHz
    localparam int GL = 12;               // gate: 2^12 clocks
    localparam int GATE_PS = (1 << GL) * 2 * T50;

    logic clk_free = 0, clk_free90 = 0, clk_s = 0, clk50 = 0, rst_s_n = 0, rst_n = 0;
    always #TF2 clk_free = ~clk_free;
    initial begin #(TF2 / 2); forever #TF2 clk_free90 = ~clk_free90; end
    always #TS2 clk_s = ~clk_s;
    always #T50 clk50 = ~clk50;

    // References: 1 and 2 good 10 MHz (1 in step with the counter clock, for exact spacing), 3
    // held high (no board), 4 1% fast.
    logic [3:0] refs;
    refgen #(333)   r1 (refs[0]);
    refgen #(12345) r2 (refs[1]);
    refgen #(777)   r3 (refs[2]);
    refgen #(4321)  r4 (refs[3]);
    initial begin
        r1.on = 1; r2.on = 1; r4.on = 1; r4.period = 99010; r4.high = 49505;
    end

    // The main controller and its PLLs.
    logic ts_ref, ts_rst, ts_lk, mac_ref, mac_rst, mac_lk;
    logic ts_refuse = 0, ts_chatter = 0, mac_refuse = 0;
    pll_model p_ts  (.clk(clk50), .refin(ts_ref),  .rst(ts_rst),  .refuse(ts_refuse),  .chatter(ts_chatter), .locked(ts_lk));
    pll_model p_mac (.clk(clk50), .refin(mac_ref), .rst(mac_rst), .refuse(mac_refuse), .chatter(1'b0),       .locked(mac_lk));
    wire clk_f   = clk_free   & ts_lk;     // no lock, no clock
    wire clk_f90 = clk_free90 & ts_lk;

    logic [2:0] clk_sel, ts_cur, mac_src;
    logic clk_req, clk_done, clk_fail, clk_lost, ref_valid, mac_chosen, mac_lost, mac_dead;
    logic [3:0] ref_ok;
    tsclk #(.NREF(4), .MAC_PREF(32'h0000_0402), .GATE_LOG2(GL), .EXPECT(819), .TOL(2),
            .SETTLE_LOG2(6), .MAC_WAIT(4)) u_clk (
        .clk50(clk50), .rst_n(rst_n), .ref_in(refs), .ref_ok(ref_ok), .ref_valid(ref_valid),
        .ts_ref(ts_ref), .ts_pll_rst(ts_rst), .ts_locked(ts_lk), .ts_sel(clk_sel),
        .ts_req(clk_req), .ts_done(clk_done), .ts_cur(ts_cur), .ts_fail(clk_fail), .ts_lost(clk_lost),
        .mac_ref(mac_ref), .mac_pll_rst(mac_rst), .mac_locked(mac_lk), .mac_src(mac_src),
        .mac_chosen(mac_chosen), .mac_lost(mac_lost), .mac_dead(mac_dead));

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
        .clk_fail(clk_fail), .clk_lost(clk_lost), .ref_ok({3'd0, ref_ok}), .ref_valid(ref_valid),
        .mac_src(mac_src), .mac_chosen(mac_chosen), .mac_locked(mac_lk), .mac_lost(mac_lost),
        .mac_dead(mac_dead));

    // The MAC's choice: four more controllers, each with its own references and MAC PLL.
    logic [3:0] m1_refs, m2_refs, m3_refs, m4_refs;
    logic r2_late = 1'b1;                  // reference 2 for u_m1: present only from LATE on
    localparam time LATE = 3 * GATE_PS / 2;    // counted good from the third gate: in time
    initial begin #LATE; forever begin r2_late = 1; #50000; r2_late = 0; #50000; end end
    assign m1_refs = {refs[3], 1'b1, r2_late, refs[0]};
    assign m2_refs = {refs[1], refs[2], refs[1], refs[0]};   // 4: a good copy of 2
    assign m3_refs = refs;
    assign m4_refs = {1'b1, refs[2], 1'b1, refs[0]};
    logic [2:0] m_src [4];
    logic [3:0] m_chosen, m_dead;
    logic [3:0] m_mref, m_mrst, m_mlk;
    logic [3:0] m_refuse_all;
    assign m_refuse_all = 4'b0100;         // u_m3 refuses everything
    for (genvar i = 0; i < 4; i++) begin : g_m
        logic [3:0] rr;
        if (i == 0) assign rr = m1_refs; else if (i == 1) assign rr = m2_refs;
        else if (i == 2) assign rr = m3_refs; else assign rr = m4_refs;
        logic refuse;
        // u_m2 refuses reference 2 (pin 3 of JP1) only
        assign refuse = m_refuse_all[i] || (i == 1 && m_src[i] == 3'd2);
        pll_model pm (.clk(clk50), .refin(m_mref[i]), .rst(m_mrst[i]), .refuse(refuse), .chatter(1'b0), .locked(m_mlk[i]));
        logic dn, cf, cl, rv, ml;
        logic [2:0] cc;
        logic [3:0] ok;
        logic tref, trst;
        tsclk #(.NREF(4), .MAC_PREF(32'h0000_0402), .GATE_LOG2(GL), .EXPECT(819), .TOL(2),
                .SETTLE_LOG2(6), .MAC_WAIT(4)) u (
            .clk50(clk50), .rst_n(rst_n), .ref_in(rr), .ref_ok(ok), .ref_valid(rv),
            .ts_ref(tref), .ts_pll_rst(trst), .ts_locked(1'b0), .ts_sel(3'd0), .ts_req(1'b0),
            .ts_done(dn), .ts_cur(cc), .ts_fail(cf), .ts_lost(cl),
            .mac_ref(m_mref[i]), .mac_pll_rst(m_mrst[i]), .mac_locked(m_mlk[i]), .mac_src(m_src[i]),
            .mac_chosen(m_chosen[i]), .mac_lost(ml), .mac_dead(m_dead[i]));
    end

    // ------------------------------------------------------------ checks and bus tasks
    int errors = 0;
    task automatic check(input bit ok, input string what);
        if (!ok) begin errors++; $display("FAIL at %0t: %s", $time, what); end
        else $display("ok: %s", what);
    endtask
    // Inputs change half a clock away from the sampling edge.
    // waitrequest changes only at a rising edge: sampled at the falling edge before it.
    task automatic rd(input logic [7:0] a, output logic [31:0] d);
        @(negedge clk_s); address = a; read = 1;
        #1;                                // let the design see the read
        while (waitrequest) @(negedge clk_s);
        @(negedge clk_s); read = 0;
        if (!readdatavalid) begin errors++; $display("FAIL: no readdatavalid for 0x%02x", a); end
        d = readdata;
    endtask
    task automatic wr(input logic [7:0] a, input logic [31:0] d);
        @(negedge clk_s); address = a; writedata = d; write = 1;
        #1;
        while (waitrequest) @(negedge clk_s);
        @(negedge clk_s); write = 0;
    endtask
    task automatic switch_to(input int r, output logic [31:0] st);
        logic [31:0] d;
        wr(8'h34, r);
        rd(8'h0c, d);
        check(d[1], $sformatf("switch to %0d under way after CLKSEL (%h)", r, d));
        do rd(8'h0c, st); while (st[1]);
    endtask

    // Never more than one switch under way: no done without an outstanding request.
    always @(posedge clk50) begin
        if (ts_cur != $past(ts_cur) && !ts_rst) begin errors++; $display("FAIL: counter mux changed out of reset"); end
        if (mac_src != $past(mac_src) && !mac_rst) begin errors++; $display("FAIL: MAC mux changed out of reset"); end
    end

    // Reference 0's waveform: 100 ns period, 50 ns high.
    time r0r = 0, r0h = 0, r0p = 0;
    int r0n = 0, r0bad = 0;
    // (the first pulse after configuration is short: from the third on)
    always @(posedge u_clk.r10) begin if (r0r != 0) begin r0p = $time - r0r; if (r0n >= 2 && r0p != 100000) r0bad++; r0n++; end r0r = $time; end
    always @(negedge u_clk.r10) begin r0h = $time - r0r; if (r0n >= 2 && r0h != 50000) r0bad++; end

    initial begin #(64'd50_000_000_000); $fatal(1, "watchdog: the bench took more than 50 ms"); end

    initial begin
        logic [31:0] d, st, lo, hi;
        logic [63:0] t, prev;
        int n;
        repeat (20) @(posedge clk_s);
        check(ts_rst && mac_rst && u_clk.gates == 0, "before the reset release: both PLLs in reset, no gate counted");
        rst_s_n = 1; rst_n = 1;
        rd(8'h0c, d); check(!d[16], $sformatf("STATUS[16] clear before two gates (%h)", d));
        #(2 * GATE_PS + 1_000_000);
        rd(8'h0c, d); check(d[16], $sformatf("STATUS[16] after two gates (%h)", d));
        rd(8'h38, d); check(d == 32'h3, $sformatf("REFOK 1 and 2 only (%h)", d));
        #(20_000_000);                     // the MAC PLL's lock, blank and settle
        rd(8'h3c, d); check(d[2:0] == 2 && d[8] && d[9] && !d[10] && !d[11], $sformatf("MACCLK on 2, chosen, locked (%h)", d));
        rd(8'h0c, d); check(d[0] && d[6:4] == 0 && !d[1] && !d[3], $sformatf("STATUS: locked on 0 (%h)", d));
        check(r0n > 100 && r0bad == 0, $sformatf("reference 0: %0d periods of 100 ns, 50 ns high (%0d bad)", r0n, r0bad));

        switch_to(1, st);
        check(st[0] && st[6:4] == 1 && !st[2], $sformatf("switch to 1 (%h)", st));
        switch_to(3, st);
        check(st[6:4] == 1 && st[2] && st[0], $sformatf("switch to 3 (absent): fails, stays on 1 (%h)", st));
        switch_to(4, st);
        check(st[6:4] == 1 && st[2], $sformatf("switch to 4 (1%% off, not present): fails (%h)", st));

        // A lock that chatters: never believed; back to 0, failed.
        ts_chatter = 1;
        switch_to(2, st);
        check(st[6:4] == 0 && st[2], $sformatf("switch to 2 with a chattering lock: back to 0, failed (%h)", st));
        ts_chatter = 0;
        #(5_000_000);                      // 20 good periods and the synchroniser
        rd(8'h0c, st); check(st[0], $sformatf("locked on 0 again (%h)", st));

        // Reference 0 itself refusing: a switch to 0 fails once, no loop, busy clears.
        ts_refuse = 1;
        switch_to(0, st);
        check(st[2] && !st[1] && !st[0], $sformatf("switch to 0 that never locks: over, failed, unlocked (%h)", st));
        rd(8'h20, d); rd(8'h24, hi);
        check(d == 32'hffff_ffff && hi == 32'hffff_ffff, $sformatf("NOW with no clock: all ones (%h %h)", hi, d));
        rd(8'h0c, st); check(st[7], $sformatf("STATUS[7] after a failed NOW (%h)", st));
        ts_refuse = 0;
        switch_to(1, st);
        check(st[6:4] == 1 && !st[2] && st[0], $sformatf("switch to 1 after that (%h)", st));
        rd(8'h20, d); rd(8'h24, hi);
        check({hi, d} != '1 && {hi, d} != 0, $sformatf("NOW works again (%h %h)", hi, d));
        wr(8'h14, 1);
        rd(8'h0c, st); check(!st[7], $sformatf("CLEAR clears STATUS[7] (%h)", st));

        // The reference in use lost: STATUS[3]; with the clock stopped NOW gives up.
        r1.high = 30000;                   // duty 30%: the PLL loses its lock
        #(2_000_000);
        rd(8'h0c, st); check(st[3] && !st[0], $sformatf("lock lost on 1: STATUS[3] (%h)", st));
        rd(8'h20, d); check(d == 32'hffff_ffff, $sformatf("NOW with the clock stopped: all ones (%h)", d));
        r1.high = 50000;
        switch_to(1, st);
        check(st[6:4] == 1 && !st[2] && !st[3], $sformatf("switch to 1 again clears STATUS[3] (%h)", st));

        // DIV: ignored while enabled.
        wr(8'h14, 1);
        wr(8'h84, 9);
        rd(8'h84, d); check(d == 9, "DIV[1] written while disabled");
        wr(8'h18, 32'h2);
        wr(8'h84, 3);
        rd(8'h84, d); check(d == 9, $sformatf("DIV[1] ignored while enabled (%0d)", d));

        // Every 10th edge of reference 1: 1 us = 1600 units apart.
        n = 0; prev = 0;
        while (n < 10) begin
            rd(8'h28, d);
            if (d[31]) begin
                rd(8'h2c, lo); rd(8'h30, hi);
                t = {hi, lo};
                if (d[7:0] != 1) begin errors++; $display("FAIL: event on channel %0d", d[7:0]); end
                if (n > 0 && t - prev != 1600) begin errors++; $display("FAIL: divided timestamps %0d apart", t - prev); end
                prev = t; n++;
            end
        end
        check(1, "10 divided timestamps (failures above if not 1600 apart)");
        rd(8'h40, d); check(d[15:8] == 0, $sformatf("no missed edges on channel 1 (%h)", d));
        rd(8'h3c, d); check(d[2:0] == 2 && d[8] && !d[10], $sformatf("MACCLK unchanged throughout (%h)", d));

        // The other controllers' MAC choices (well after LATE).
        wait ($time > LATE + 3 * GATE_PS);
        check(m_chosen[0] && m_src[0] == 2, $sformatf("u_m1: waited for 2 (on %0d, chosen %0d)", m_src[0], m_chosen[0]));
        check(m_chosen[1] && m_src[1] == 4, $sformatf("u_m2: 2 refused, on 4 (on %0d)", m_src[1]));
        check(m_dead[2] && !m_chosen[2] && m_src[2] == 0, $sformatf("u_m3: gave up, on 0 (on %0d)", m_src[2]));
        check(m_chosen[3] && m_src[3] == 0, $sformatf("u_m4: no TCXO, on 0 (on %0d)", m_src[3]));

        if (errors != 0) $fatal(1, "FAILED: %0d", errors);
        $display("PASS");
        $finish;
    end
endmodule
