// Formal harness for src/tsclk.sv (tsclk.sby). One formal clock: clk50.
//
// Environment (the free inputs are any values at all, except as assumed):
//  - rst_n: anything, at any time (a reset during anything at all).
//  - ref_in: anything (a missing board, noise, a good 10 MHz, one off frequency).
//  - The PLLs: locked is anything, except that a PLL held in reset for LKD clocks or more is
//    not locked (the lock may take up to LKD clocks to fall). No PLL is assumed to lock ever,
//    not even on reference 0.
//  - The timestamper's side of the request handshake: it toggles ts_req only when its last
//    request is over (ts_req == ts_done), and changes ts_sel only together with such a toggle,
//    to a reference 0 to NREF.
//
// Properties (prove task: unbounded, by k-induction):
//  P1 Each PLL's mux changes only while that PLL is held in reset, and only after W clocks of
//     it; reset is released only W clocks or more after the last change.
//  P2 ts_done toggles only while a request is outstanding: once per request.
//  P4 At the end of a request: without failure, the counter is on the reference asked for and
//     its PLL's lock (synchronised) has held for 2^SETTLE_LOG2 clocks or more; with failure, it is where
//     it was, or on reference 0 (unless the controller was reset during the request, which
//     may leave it where the interrupted switch had got to); a failure after a reset of the
//     PLL means the timeout ran out.
//  P5 While no request is outstanding (and not in reset, after the first release), the
//     counter PLL is not held in reset.
//  P6 The MAC: its first choice after the reset is reference 2 if 2 is present, else (only
//     once MAC_WAIT gates have been counted) 4 if present, else 0; chosen means its lock
//     (synchronised) has held for 2^SETTLE_LOG2 clocks; once chosen it stays, on the same reference, out of reset,
//     until a reset; given up (mac_dead) means on 0 and not chosen; always on 0, 2 or 4.
//  P7 An input that has not changed for two gates and the synchronisers is not present.
//  P9 ts_cur and ts_fail change only while a request is outstanding (what ts10m_fv assumes).
//  P10 Each PLL's reference is the input its mux selects (reference 0: the divider's output).
//  P11 The divider: d5 counts 0 to 4; r10p is high exactly when d5 is 0 or 1.
// bmc task (to its depth): P3, a request with no reset during it is over within RESP clocks;
// P12, after the reset the MAC is chosen or has given up within MRESP clocks.
// The A_* assertions are auxiliary invariants that make the induction go through (each is
// proved too). Covers: every outcome of a request and of the MAC's choice.
module tsclk_fv (
    input logic       clk50,
    input logic       rst_n,
    input logic [3:0] ref_in,
    input logic       ts_locked,
    input logic       mac_locked,
    input logic       go,          // the timestamper asks for a switch now (if it may)
    input logic [2:0] go_sel
);
    localparam int NREF = 4, GATE_LOG2 = 5, WAIT_LOG2 = 2, SETTLE_LOG2 = 2, BLANK = 6,
                   MAC_WAIT = 3, LKD = 3;
    localparam int W = 1 << WAIT_LOG2, GATE = 1 << GATE_LOG2, SETTLE = 1 << SETTLE_LOG2;
    // Request to done with no reset, worst case: the start-up wait (2W + 1), the synchroniser
    // (2), then twice reset and mux waits (W + 1 each) and the timeout (GATE), plus slack.
    localparam int RESP = 2 * W + 1 + 2 + 2 * (2 * (W + 1) + GATE) + 8;
    // Reset to the MAC chosen or dead: MAC_WAIT gates, then up to three tries (2, 4, 0), each
    // the waits and the timeout.
    localparam int MRESP = (MAC_WAIT + 1) * GATE + 3 * (2 * (W + 1) + GATE) + 16;

    logic [3:0] ref_ok;
    logic       ref_valid, ts_ref, ts_pll_rst, ts_done, ts_fail, ts_lost;
    logic       mac_ref, mac_pll_rst, mac_chosen, mac_lost, mac_dead;
    logic [2:0] ts_cur, mac_src;
    logic       req = 1'b0;
    logic [2:0] sel = 3'd0;

    tsclk #(.NREF(NREF), .MAC_PREF(32'h0000_0402), .GATE_LOG2(GATE_LOG2), .EXPECT(6), .TOL(1),
            .SETTLE_LOG2(SETTLE_LOG2), .WAIT_LOG2(WAIT_LOG2), .BLANK(BLANK),
            .MAC_WAIT(MAC_WAIT)) dut (
        .clk50(clk50), .rst_n(rst_n), .ref_in(ref_in), .ref_ok(ref_ok), .ref_valid(ref_valid),
        .ts_ref(ts_ref), .ts_pll_rst(ts_pll_rst), .ts_locked(ts_locked),
        .ts_sel(sel), .ts_req(req), .ts_done(ts_done), .ts_cur(ts_cur), .ts_fail(ts_fail),
        .ts_lost(ts_lost),
        .mac_ref(mac_ref), .mac_pll_rst(mac_pll_rst), .mac_locked(mac_locked),
        .mac_src(mac_src), .mac_chosen(mac_chosen), .mac_lost(mac_lost), .mac_dead(mac_dead));

    logic past = 1'b0;
    always_ff @(posedge clk50) past <= 1'b1;
    wire run = dut.rs[1];

    // 8-bit counters that stop at 255.
    function automatic logic [7:0] inc(input logic [7:0] x);
        return (x != 8'hff) ? x + 1'b1 : x;
    endfunction

    // ------------------------------------------------------------ environment
    wire outstanding = (req != ts_done);
    wire take_req = go && !outstanding && go_sel <= 3'(NREF);
    always_ff @(posedge clk50) if (take_req) begin req <= ~req; sel <= go_sel; end

    logic [7:0] ts_rst_age = '0, mac_rst_age = '0;     // clocks the reset has been held
    always_ff @(posedge clk50) begin
        ts_rst_age  <= ts_pll_rst  ? inc(ts_rst_age)  : '0;
        mac_rst_age <= mac_pll_rst ? inc(mac_rst_age) : '0;
    end
    always_comb begin
        if (ts_pll_rst  && 32'(ts_rst_age)  >= LKD) assume (!ts_locked);
        if (mac_pll_rst && 32'(mac_rst_age) >= LKD) assume (!mac_locked);
    end

    // ------------------------------------------------------------ P1: muxes and resets
    logic [7:0] ts_mux_age = '0, mac_mux_age = '0;
    always_ff @(posedge clk50) begin
        ts_mux_age  <= (past && ts_cur  != $past(ts_cur))  ? '0 : inc(ts_mux_age);
        mac_mux_age <= (past && mac_src != $past(mac_src)) ? '0 : inc(mac_mux_age);
    end
    always_ff @(posedge clk50) if (past) begin
        if (ts_cur != $past(ts_cur))   P1_ts_mux:  assert (ts_pll_rst && $past(ts_pll_rst) && 32'(ts_rst_age) >= W);
        if (mac_src != $past(mac_src)) P1_mac_mux: assert (mac_pll_rst && $past(mac_pll_rst) && 32'(mac_rst_age) >= W);
        if ($past(ts_pll_rst) && !ts_pll_rst)   P1_ts_rel:  assert (32'(ts_mux_age) >= W);
        if ($past(mac_pll_rst) && !mac_pll_rst) P1_mac_rel: assert (32'(mac_mux_age) >= W);
    end

    // ------------------------------------------------------------ requests
    logic [7:0] age = '0;                  // clocks the current request has been outstanding
    logic [2:0] cur_at_req = '0;
    logic       rst_in_req = 1'b0;         // the PLL was reset while taking this request
    logic       reset_in_req = 1'b0;       // a controller reset during this request
    logic       to_in_req = 1'b0;          // the timeout ran out during this request
    logic       started = 1'b0;            // past the first release since the last reset
    logic [7:0] ts_lk_run = '0, mac_lk_run = '0;   // clocks the synchronised lock has been high
    wire busy = !(dut.ts_st == dut.S_START || dut.ts_st == dut.S_IDLE);
    wire ts_timeout = &dut.ts_to && (dut.ts_st == dut.S_LOCK || dut.ts_st == dut.S_SETTLE);
    always_ff @(posedge clk50) begin
        age <= outstanding ? inc(age) : '0;
        if (take_req) begin cur_at_req <= ts_cur; rst_in_req <= 1'b0; reset_in_req <= 1'b0; to_in_req <= 1'b0; end
        else begin
            if (ts_pll_rst && busy) rst_in_req <= 1'b1;
            if (!run) reset_in_req <= 1'b1;
            if (ts_timeout) to_in_req <= 1'b1;
        end
        if (!run) started <= 1'b0; else if (!ts_pll_rst) started <= 1'b1;
        ts_lk_run  <= dut.tl[1] ? inc(ts_lk_run)  : '0;    // the lock as the controller sees it
        mac_lk_run <= dut.ml[1] ? inc(mac_lk_run) : '0;
    end
    always_ff @(posedge clk50) if (past) begin
        if (ts_done != $past(ts_done)) begin
            P2_done_once: assert ($past(outstanding));
            if (!ts_fail) P4_ok: assert (ts_cur == sel && 32'(ts_lk_run) >= SETTLE);
            else begin
                // (a reset during a switch may leave the mux where the switch had got to)
                if (!reset_in_req) P4_fail: assert (ts_cur == 3'd0 || ts_cur == cur_at_req);
                if (rst_in_req && !reset_in_req) P4_fail_why: assert (to_in_req);
            end
        end
        // P9: the values ts10m_fv's model assumes still while no request is outstanding.
        if (!$past(outstanding)) P9_still: assert (ts_cur == $past(ts_cur) && ts_fail == $past(ts_fail));
    end
    always_comb if (run && started && !outstanding) P5_idle: assert (!ts_pll_rst);
`ifdef BMC
    always_comb if (!reset_in_req) P3_response: assert (32'(age) <= RESP);
`endif

    // ------------------------------------------------------------ P6: the MAC
    logic first_choice = 1'b1;             // the MAC has not left M_WAIT since the reset
    logic [2:0] mac_st_d = '0;             // the MAC's state and run, a clock ago
    logic       run_d = 1'b0;
    always_ff @(posedge clk50) begin mac_st_d <= dut.mac_st; run_d <= run; end
    wire mac_leaves_wait = past && run_d && mac_st_d == dut.SM_WAIT && dut.mac_st != dut.SM_WAIT;
    always_ff @(posedge clk50)
        if (!run) first_choice <= 1'b1;
        else if (mac_leaves_wait) first_choice <= 1'b0;
    always_ff @(posedge clk50) if (past) begin
        if (mac_leaves_wait) begin
            if ($past(ref_ok[1])) P6_first_2: assert (mac_src == 3'd2);
            else begin
                P6_waited: assert (32'($past(dut.gates)) >= MAC_WAIT);
                P6_first_else: assert (mac_src == ($past(ref_ok[3]) ? 3'd4 : 3'd0));
            end
        end
        if (mac_chosen && !$past(mac_chosen)) P6_locked: assert (32'(mac_lk_run) >= SETTLE);
        if ($past(mac_chosen) && run && $past(run))
            P6_final: assert (mac_chosen && mac_src == $past(mac_src) && !mac_pll_rst);
    end
    always_comb begin
        if (mac_dead) P6_dead: assert (mac_src == 3'd0 && !mac_chosen);
        P6_refs: assert (mac_src == 3'd0 || mac_src == 3'd2 || mac_src == 3'd4);
    end
`ifdef BMC
    logic [9:0] since = '0;                // clocks since the reset was released
    always_ff @(posedge clk50) since <= !run ? '0 : (since != 10'h3ff ? since + 1'b1 : since);
    always_comb if (32'(since) >= MRESP) P12_mac_done: assert (mac_chosen || mac_dead);
`endif

    // ------------------------------------------------------------ P10, P11: muxes, divider
    function automatic logic sel_in(input logic [2:0] s, input logic [3:0] r, input logic z);
        case (s)
            3'd0: return z;    3'd1: return r[0]; 3'd2: return r[1];
            3'd3: return r[2]; 3'd4: return r[3]; default: return z;
        endcase
    endfunction
    always_comb begin
        P10_ts_ref:  assert (ts_ref  == sel_in(ts_cur,  ref_in, dut.r10));
        P10_mac_ref: assert (mac_ref == sel_in(mac_src, ref_in, dut.r10));
        P11_d5: assert (dut.d5 <= 3'd4);
        if (past) P11_r10p: assert (dut.r10p == (dut.d5 == 3'd0 || dut.d5 == 3'd1));
    end

    // ------------------------------------------------------------ P7: detection
    logic [7:0] still [4], stillr [4];     // clocks an input has been unchanged, this one included
    logic [3:0] prev_ref = '0;
    initial for (int k = 0; k < 4; k++) stillr[k] = '0;
    always_ff @(posedge clk50) begin
        prev_ref <= ref_in;
        for (int k = 0; k < 4; k++) stillr[k] <= still[k];
    end
    always_comb
        for (int k = 0; k < 4; k++)
            still[k] = (!past || ref_in[k] != prev_ref[k]) ? '0 : inc(stillr[k]);
    for (genvar k = 0; k < 4; k++) begin : g_p7
        always_comb begin
            if (still[k] >= 2 * GATE + 4) P7_still: assert (!ref_ok[k]);
            if (still[k] >= 1) A_m1: assert (dut.m1[k] == ref_in[k]);
            if (still[k] >= 2) A_m2: assert (dut.m2[k] == ref_in[k]);
            if (still[k] >= 3) A_m3: assert (dut.m3[k] == ref_in[k]);
            if (32'(still[k]) >= 32'(dut.gate) + 5) A_cnt: assert (dut.cnt[k] == '0);
            if (32'(still[k]) >= 32'(dut.gate) + GATE + 5) A_ok: assert (!dut.ok1[k] && !ref_ok[k]);
        end
    end

    // ------------------------------------------------------------ auxiliary invariants
    function automatic int changes(input logic a, b, c, d);
        return int'(a != b) + int'(b != c) + int'(c != d);
    endfunction
    always_comb begin
        A_chain: assert (changes(req, dut.rq[0], dut.rq[1], ts_done) <= 1);
        if (busy) A_busy: assert (outstanding && dut.rq[1] == req);
        if (busy) A_want: assert (dut.ts_want == (ts_fail ? 3'd0 : sel));
        if (busy && ts_fail) A_fail_to: assert (to_in_req);
        if (dut.ts_st == dut.S_MUX || dut.ts_st == dut.S_LOCK || dut.ts_st == dut.S_SETTLE)
            A_mux: assert (ts_cur == dut.ts_want);
        if (outstanding && !busy && !reset_in_req) A_cur: assert (ts_cur == cur_at_req);
        A_ts_state: assert (dut.ts_st <= dut.S_SETTLE);
        A_ts_rst: assert (ts_pll_rst == (dut.ts_st == dut.S_START || dut.ts_st == dut.S_RST || dut.ts_st == dut.S_MUX));
        if (dut.ts_st == dut.S_START || dut.ts_st == dut.S_RST)
            A_ts_rst_age: assert (32'(ts_rst_age) >= 32'(dut.ts_t) || ts_rst_age == 8'hff);
        if (dut.ts_st == dut.S_RST)
            A_ts_mux_age0: assert (32'(ts_mux_age) >= 32'(dut.ts_t) || ts_mux_age == 8'hff);
        if (dut.ts_st == dut.S_MUX) begin
            A_ts_mux_age: assert (32'(ts_mux_age) + 1 >= 32'(dut.ts_t) || ts_mux_age == 8'hff);
            A_ts_rst_age2: assert (32'(ts_rst_age) >= 32'(dut.ts_t) + W || ts_rst_age == 8'hff);
        end
        if (dut.ts_st == dut.S_SETTLE)
            A_ts_settle: assert (32'(ts_lk_run) >= 32'(dut.ts_t) || ts_lk_run == 8'hff);
        A_mac_state: assert (dut.mac_st <= dut.SM_DEAD);
        A_mac_rstv: assert (mac_pll_rst == (dut.mac_st == dut.SM_WAIT || dut.mac_st == dut.SM_MUX || dut.mac_st == dut.SM_RST));
        A_mac_run: assert (mac_chosen == (dut.mac_st == dut.SM_RUN));
        A_mac_dead: assert (mac_dead == (dut.mac_st == dut.SM_DEAD));
        if (dut.mac_st == dut.SM_WAIT) A_mac_wait: assert (first_choice && dut.tried == '0);
        if (dut.mac_st == dut.SM_RST)
            A_mac_rst_age: assert (32'(mac_rst_age) >= 32'(dut.mac_t) || mac_rst_age == 8'hff);
        if (dut.mac_st == dut.SM_RST)
            A_mac_mux_age0: assert (32'(mac_mux_age) >= 32'(dut.mac_t) || mac_mux_age == 8'hff);
        if (dut.mac_st == dut.SM_MUX) begin
            A_mac_mux_age: assert (32'(mac_mux_age) + 1 >= 32'(dut.mac_t) || mac_mux_age == 8'hff);
            A_mac_rst_age2: assert (32'(mac_rst_age) >= 32'(dut.mac_t) + W || mac_rst_age == 8'hff);
        end
        if (dut.mac_st == dut.SM_SETTLE)
            A_mac_settle: assert (32'(mac_lk_run) >= 32'(dut.mac_t) || mac_lk_run == 8'hff);
        A_rs: assert (dut.rs != 2'b10);
    end

    // ------------------------------------------------------------ covers
    always_ff @(posedge clk50) if (past) begin
        C_ok_1:       cover (ts_done != $past(ts_done) && !ts_fail && ts_cur == 3'd1);
        C_absent:     cover (ts_done != $past(ts_done) && ts_fail && sel == 3'd3 && !rst_in_req);
        C_to_back_0:  cover (ts_done != $past(ts_done) && ts_fail && sel == 3'd2 && ts_cur == 3'd0 && rst_in_req && ts_locked);
        C_give_up:    cover (ts_done != $past(ts_done) && ts_fail && sel == 3'd0 && rst_in_req);
        C_lost:       cover (ts_lost && !outstanding);
        C_req_reset:  cover (ts_done != $past(ts_done) && !ts_fail && reset_in_req);
        C_mac_2:      cover (mac_chosen && mac_src == 3'd2);
        C_mac_4:      cover (mac_chosen && mac_src == 3'd4);
        C_mac_fall:   cover (mac_chosen && mac_src == 3'd4 && dut.tried[2]);
        C_mac_0:      cover (mac_chosen && mac_src == 3'd0);
        C_mac_dead:   cover (mac_dead);
        C_mac_lost:   cover (mac_lost);
        C_all_ok:     cover (ref_ok == 4'b1111);
    end
endmodule
