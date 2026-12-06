// Formal harness for src/tsclk.sv (tsclk.sby). One formal clock: clk50.
//
// Environment (the free inputs are any values at all, except as assumed):
//  - ref_in: anything (a missing board, noise, a good 10 MHz, one off frequency).
//  - The PLLs: never locked while held in reset (so the synchronised lock is clear by the time
//    reset is released). The counter PLL locks on reference 0 within LOCK0 clocks of its
//    release (the board's own oscillator always works); on any other reference it may lock or
//    not, at any time.
//  - The timestamper's side of the request handshake: it toggles ts_req only when its last
//    request is over (ts_req == ts_done: it waits for done before it writes CLKSEL again), and
//    changes ts_sel only together with such a toggle, to a reference 0 to NREF.
//
// Properties (prove task):
//  P1 Each PLL's mux changes only while that PLL is held in reset, and only after 2^WAIT_LOG2
//     clocks of it; reset is released only 2^WAIT_LOG2 clocks or more after the last change.
//  P2 ts_done toggles only while a request is outstanding, so once per request.
//  P3 A request is over within RESP clocks.
//  P4 At the end of a request: without failure, the counter is on the reference asked for;
//     with failure, it is where it was, or on reference 0.
//  P5 While no request is outstanding (after start-up), the counter PLL is not held in reset.
//  P6 The MAC's choice, when made, is the first present reference of MAC_PREF (2, then 4),
//     else 0; once chosen and locked it never changes, nor is its PLL reset again.
//  P7 An input that has not changed for two gates and the synchronisers is not present.
//  P8 When ts_done toggles, the counter PLL is out of reset and has been for 2^SETTLE_LOG2
//     clocks or more, unless the request never reset it (the timestamper's side relies on
//     this: its clock is running again when the request is over).
// P3 is proved by the resp task (induction deeper than RESP), the rest by prove. The A_*
// assertions are auxiliary invariants that make the induction go through (each is proved too):
// the request chain, the target and mux during a switch, each state's reset and its ages
// against the state's timer, and a still input's synchronisers, count and flags.
module tsclk_fv (
    input logic       clk50,
    input logic [3:0] ref_in,
    input logic       ts_locked,
    input logic       mac_locked,
    input logic       go,          // the timestamper asks for a switch now (if it may)
    input logic [2:0] go_sel
);
    localparam int NREF = 4, GATE_LOG2 = 4, WAIT_LOG2 = 2, SETTLE_LOG2 = 2;
    localparam int W = 1 << WAIT_LOG2, GATE = 1 << GATE_LOG2;
    localparam int LOCK0 = 6;
    // Request to done, worst case: the start-up wait (2W + 1), the synchroniser (2), reset and mux waits (W + 1 each), the
    // lock timeout (GATE), then the way back to 0 (two waits, LOCK0 + 2 for the lock and its
    // synchroniser), and the settle wait (2^SETTLE_LOG2 + 1), plus a few clocks of slack.
    localparam int RESP = 2 * W + 1 + 2 + 2 * (W + 1) + GATE + 2 * (W + 1) + LOCK0 + 2 + (1 << SETTLE_LOG2) + 1 + 8;

    logic [3:0] ref_ok;
    logic       ts_ref, ts_pll_rst, ts_done, ts_fail, mac_ref, mac_pll_rst, mac_chosen;
    logic [2:0] ts_cur, mac_src;
    logic       req = 1'b0;
    logic [2:0] sel = 3'd0;

    tsclk #(.NREF(NREF), .MAC_PREF(32'h0000_0402), .GATE_LOG2(GATE_LOG2), .EXPECT(3), .TOL(1),
            .SETTLE_LOG2(SETTLE_LOG2), .WAIT_LOG2(WAIT_LOG2)) dut (
        .clk50(clk50), .ref_in(ref_in), .ref_ok(ref_ok),
        .ts_ref(ts_ref), .ts_pll_rst(ts_pll_rst), .ts_locked(ts_locked),
        .ts_sel(sel), .ts_req(req), .ts_done(ts_done), .ts_cur(ts_cur), .ts_fail(ts_fail),
        .mac_ref(mac_ref), .mac_pll_rst(mac_pll_rst), .mac_locked(mac_locked),
        .mac_src(mac_src), .mac_chosen(mac_chosen));

    logic past = 1'b0;
    always_ff @(posedge clk50) past <= 1'b1;

    // ------------------------------------------------------------ environment
    wire outstanding = (req != ts_done);
    always_ff @(posedge clk50)
        if (go && !outstanding && go_sel <= 3'(NREF)) begin req <= ~req; sel <= go_sel; end

    always_comb begin
        if (ts_pll_rst)  assume (!ts_locked);
        if (mac_pll_rst) assume (!mac_locked);
    end
    logic [7:0] rel_age = '0;                    // clocks since the counter PLL's release
    always_ff @(posedge clk50) rel_age <= ts_pll_rst ? '0 : (rel_age != 8'hff ? rel_age + 1'b1 : rel_age);
    always_comb if (!ts_pll_rst && ts_cur == 3'd0 && rel_age >= LOCK0) assume (ts_locked);

    // ------------------------------------------------------------ P1: muxes and resets
    logic [7:0] ts_rst_age = '0, ts_mux_age = '0, mac_rst_age = '0, mac_mux_age = '0;
    always_ff @(posedge clk50) begin
        ts_rst_age  <= !ts_pll_rst  ? '0 : (ts_rst_age != 8'hff ? ts_rst_age + 1'b1 : ts_rst_age);
        mac_rst_age <= !mac_pll_rst ? '0 : (mac_rst_age != 8'hff ? mac_rst_age + 1'b1 : mac_rst_age);
        ts_mux_age  <= (past && ts_cur  != $past(ts_cur))  ? '0 : (ts_mux_age != 8'hff ? ts_mux_age + 1'b1 : ts_mux_age);
        mac_mux_age <= (past && mac_src != $past(mac_src)) ? '0 : (mac_mux_age != 8'hff ? mac_mux_age + 1'b1 : mac_mux_age);
    end
    always_ff @(posedge clk50) if (past) begin
        if (ts_cur != $past(ts_cur))   P1_ts_mux:  assert (ts_pll_rst && $past(ts_pll_rst) && ts_rst_age >= W);
        if (mac_src != $past(mac_src)) P1_mac_mux: assert (mac_pll_rst && $past(mac_pll_rst) && mac_rst_age >= W);
        if ($past(ts_pll_rst) && !ts_pll_rst)   P1_ts_rel:  assert (ts_mux_age >= W);
        if ($past(mac_pll_rst) && !mac_pll_rst) P1_mac_rel: assert (mac_mux_age >= W);
    end

    // ------------------------------------------------------------ P2-P5: requests
    wire busy = !(dut.ts_st == 3'd0 || dut.ts_st == 3'd1);   // not T_START or T_IDLE
    logic [7:0] age = '0;                        // clocks the current request has been outstanding
    logic [2:0]  cur_at_req = 3'd0;
    logic        started = 1'b0;                 // past the counter PLL's first release
    logic        rst_in_req = 1'b0;              // the counter PLL was reset in this request
    always_ff @(posedge clk50) begin
        age <= outstanding ? (age != 8'hff ? age + 1'b1 : age) : '0;
        if (go && !outstanding && go_sel <= 3'(NREF)) cur_at_req <= ts_cur;
        if (!ts_pll_rst) started <= 1'b1;
        if (go && !outstanding && go_sel <= 3'(NREF)) rst_in_req <= 1'b0;
        else if (ts_pll_rst && busy) rst_in_req <= 1'b1;    // not the start-up reset
    end
    always_ff @(posedge clk50) if (past) begin
        if (ts_done != $past(ts_done)) begin
            P2_done_once: assert ($past(outstanding));
            P8_running:   assert (!ts_pll_rst && (32'(rel_age) >= (1 << SETTLE_LOG2) || !rst_in_req));
            if (!ts_fail) P4_ok:   assert (ts_cur == sel);
            else          P4_fail: assert (ts_cur == 3'd0 || ts_cur == cur_at_req);
        end
    end
    always_comb begin
`ifndef NO_RESP
        P3_response: assert (age <= RESP);
`endif
        if (started && !outstanding) P5_idle: assert (!ts_pll_rst);
    end
    // Auxiliary invariants (for the induction): along req -> rq[0] -> rq[1] -> ts_done there is
    // at most one change (one request in flight), and while the controller is busy with it the
    // synchronisers have caught up with req.
    function automatic int changes(input logic a, b, c, d);
        return int'(a != b) + int'(b != c) + int'(c != d);
    endfunction
    always_comb begin
        A_chain: assert (changes(req, dut.rq[0], dut.rq[1], ts_done) <= 1);
        if (busy) A_busy: assert (outstanding && dut.rq[1] == req);
        // While busy, the target is the reference asked for, or 0 once failed (going back); past
        // the reset wait (T_MUX, T_LOCK, T_SETTLE) the mux is on it; before any work, the
        // counter is where it was when the request came.
        if (busy) A_want: assert (dut.ts_want == (ts_fail ? 3'd0 : sel));
        if (dut.ts_st == 3'd3 || dut.ts_st == 3'd4 || dut.ts_st == 3'd5) A_mux: assert (ts_cur == dut.ts_want);
        if (outstanding && !busy) A_cur: assert (ts_cur == cur_at_req);
        // Each state's reset, and the reset and mux ages against the state's timer.
        A_ts_rst: assert (ts_pll_rst == (dut.ts_st == 3'd0 || dut.ts_st == 3'd2 || dut.ts_st == 3'd3));
        if (dut.ts_st == 3'd0 || dut.ts_st == 3'd2) A_ts_rst_age: assert (32'(ts_rst_age) >= 32'(dut.ts_t) || ts_rst_age == 8'hff);
        if (dut.ts_st == 3'd2) A_ts_mux_age0: assert (32'(ts_mux_age) >= 32'(dut.ts_t) || ts_mux_age == 8'hff);
        // (the mux age restarts one clock after the change: one less than the timer)
        if (dut.ts_st == 3'd3) A_ts_mux_age: assert (32'(ts_mux_age) + 1 >= 32'(dut.ts_t) || ts_mux_age == 8'hff);
        if (dut.ts_st == 3'd3) A_ts_rst_age2: assert (32'(ts_rst_age) >= 32'(dut.ts_t) + W || ts_rst_age == 8'hff);
        A_mac_rstv: assert (mac_pll_rst == (dut.mac_st == 3'd0 || dut.mac_st == 3'd1 || dut.mac_st == 3'd4));
        if (dut.mac_st == 3'd0) A_mac_wait: assert (32'(mac_rst_age) == 32'(dut.gates) * GATE + 32'(dut.gate) && dut.gates <= 2);
        if (dut.mac_st == 3'd4) A_mac_rst_age: assert (32'(mac_rst_age) >= 32'(dut.mac_t) || mac_rst_age == 8'hff);
        if (dut.mac_st == 3'd4) A_mac_mux_age0: assert (32'(mac_mux_age) >= 32'(dut.mac_t) || mac_mux_age == 8'hff);
        if (dut.mac_st == 3'd0) A_mac_mux_wait: assert (mac_mux_age == mac_rst_age && mac_src == 3'd0);
        if (dut.mac_st == 3'd1) A_mac_mux_age: assert (32'(mac_mux_age) + 1 >= 32'(dut.mac_t) || mac_mux_age == 8'hff);
        // The MAC's side: chosen exactly in its last state (M_RUN), its PLL running there.
        A_mac_run: assert (mac_chosen == (dut.mac_st == 3'd3));
        if (dut.mac_st == 3'd3) A_mac_rst: assert (!mac_pll_rst);
    end

    // ------------------------------------------------------------ P6: the MAC's choice
    logic [2:0] mac_expect;
    always_comb mac_expect = ref_ok[1] ? 3'd2 : ref_ok[3] ? 3'd4 : 3'd0;
    always_ff @(posedge clk50) if (past) begin
        if ($past(dut.mac_st) == 3'd0 && dut.mac_st != 3'd0)   // leaving M_WAIT
            P6_choice: assert (mac_src == $past(mac_expect));
        if ($past(mac_chosen))
            P6_final: assert (mac_chosen && mac_src == $past(mac_src) && !mac_pll_rst);
    end

    // ------------------------------------------------------------ P7: detection
    logic [7:0] still [4];
    // still[k]: clocks the input has been unchanged, this step included (stillr: up to the last).
    logic [7:0] stillr [4];
    logic [3:0] prev_ref = '0;
    initial for (int k = 0; k < 4; k++) stillr[k] = '0;
    always_ff @(posedge clk50) begin
        prev_ref <= ref_in;
        for (int k = 0; k < 4; k++) stillr[k] <= still[k];
    end
    always_comb
        for (int k = 0; k < 4; k++)
            still[k] = (!past || ref_in[k] != prev_ref[k]) ? '0 : (stillr[k] != 8'hff ? stillr[k] + 1'b1 : stillr[k]);
    for (genvar k = 0; k < 4; k++) begin : g_p7
        always_comb begin
            if (still[k] >= 2 * GATE + 4) P7_still: assert (!ref_ok[k]);
            // Auxiliary: a still input fills its synchronisers, then empties its gate's count,
            // then its "good last gate" and "present" flags.
            if (still[k] >= 1) A_m1: assert (dut.m1[k] == ref_in[k]);
            if (still[k] >= 2) A_m2: assert (dut.m2[k] == ref_in[k]);
            if (still[k] >= 3) A_m3: assert (dut.m3[k] == ref_in[k]);
            if (32'(still[k]) >= 32'(dut.gate) + 5) A_cnt: assert (dut.cnt[k] == '0);
            if (32'(still[k]) >= 32'(dut.gate) + GATE + 5) A_ok: assert (!dut.ok1[k] && !ref_ok[k]);
        end
    end

    // ------------------------------------------------------------ covers
    logic went_2 = 1'b0;                         // the counter went to reference 2 in this request
    always_ff @(posedge clk50)
        if (go && !outstanding) went_2 <= 1'b0; else if (ts_cur == 3'd2) went_2 <= 1'b1;
    always_ff @(posedge clk50) if (past) begin
        C_ok_1:      cover (ts_done != $past(ts_done) && !ts_fail && ts_cur == 3'd1);
        C_absent:    cover (ts_done != $past(ts_done) && ts_fail && sel == 3'd3 && ts_cur == cur_at_req);
        C_timeout:   cover (ts_done != $past(ts_done) && ts_fail && sel == 3'd2 && ts_cur == 3'd0 && went_2);
        C_back_to_0: cover (ts_done != $past(ts_done) && !ts_fail && sel == 3'd0 && cur_at_req == 3'd1);
        C_mac_2:     cover (mac_chosen && mac_src == 3'd2);
        C_mac_4:     cover (mac_chosen && mac_src == 3'd4);
        C_mac_0:     cover (mac_chosen && mac_src == 3'd0);
        C_all_ok:    cover (ref_ok == 4'b1111);
    end
endmodule
