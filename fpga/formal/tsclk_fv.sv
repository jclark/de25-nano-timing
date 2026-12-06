// Formal harness for src/tsclk.sv (tsclk.sby). One formal clock: clk50.
//
// Environment (the free inputs are any values at all, except as assumed):
//  - rst_n: anything, at any time (a reset during anything at all).
//  - ref_in: anything (a missing board, noise, a good 10 MHz, one off frequency).
//  - The PLL: locked is anything, except that the PLL held in reset for LKD clocks or more is
//    not locked (the lock may take up to LKD clocks to fall). It is not assumed to lock ever,
//    not even on reference 0.
//  - The timestamper's side of the request handshake: it toggles ts_req only when its last
//    request is over (ts_req == ts_done), and changes ts_sel only together with such a toggle,
//    to a reference 0 to NREF.
//
// Properties (prove task: unbounded, by k-induction):
//  P1 The PLL's mux changes only while the PLL is held in reset, and only after W clocks of it;
//     reset is released only W clocks or more after the last change.
//  P2 ts_done toggles only while a request is outstanding: once per request.
//  P4 At the end of a request: without failure, the counter is on the reference asked for and
//     its PLL's lock (synchronised) has held for 2^SETTLE_LOG2 clocks or more; with failure, it is where
//     it was, or on reference 0 (unless the controller was reset during the request, which
//     may leave it where the interrupted switch had got to); a failure after a reset of the
//     PLL means the timeout ran out.
//  P5 While no request is outstanding (and not in reset, after the first release), the
//     counter PLL is not held in reset.
//  P7 An input that has not changed for two gates and the synchronisers is not present.
//  P9 ts_cur and ts_fail change only while a request is outstanding (what ts10m_fv assumes).
//  P10 The PLL's reference is the input its mux selects (reference 0: the divider's output).
//  P11 The divider: d5 counts 0 to 4; r10p is high exactly when d5 is 0 or 1.
// bmc task (to its depth): P3, a request with no reset during it is over within RESP clocks.
// The A_* assertions are auxiliary invariants that make the induction go through (each is
// proved too). Covers: every outcome of a request.
module tsclk_fv (
    input logic       clk50,
    input logic       rst_n,
    input logic [3:0] ref_in,
    input logic       ts_locked,
    input logic       go,          // the timestamper asks for a switch now (if it may)
    input logic [2:0] go_sel
);
    localparam int NREF = 4, GATE_LOG2 = 5, WAIT_LOG2 = 2, SETTLE_LOG2 = 2, BLANK = 6, LKD = 3;
    localparam int W = 1 << WAIT_LOG2, GATE = 1 << GATE_LOG2, SETTLE = 1 << SETTLE_LOG2;
    // Request to done with no reset, worst case: the start-up wait (2W + 1), the synchroniser
    // (2), then twice reset and mux waits (W + 1 each) and the timeout (GATE), plus slack.
    localparam int RESP = 2 * W + 1 + 2 + 2 * (2 * (W + 1) + GATE) + 8;

    logic [3:0] ref_ok;
    logic       ref_valid, ts_ref, ts_pll_rst, ts_done, ts_fail, ts_lost;
    logic [2:0] ts_cur;
    logic       req = 1'b0;
    logic [2:0] sel = 3'd0;

    tsclk #(.NREF(NREF), .GATE_LOG2(GATE_LOG2), .EXPECT(6), .TOL(1),
            .SETTLE_LOG2(SETTLE_LOG2), .WAIT_LOG2(WAIT_LOG2), .BLANK(BLANK)) dut (
        .clk50(clk50), .rst_n(rst_n), .ref_in(ref_in), .ref_ok(ref_ok), .ref_valid(ref_valid),
        .ts_ref(ts_ref), .ts_pll_rst(ts_pll_rst), .ts_locked(ts_locked),
        .ts_sel(sel), .ts_req(req), .ts_done(ts_done), .ts_cur(ts_cur), .ts_fail(ts_fail),
        .ts_lost(ts_lost));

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

    logic [7:0] ts_rst_age = '0;           // clocks the reset has been held
    always_ff @(posedge clk50) ts_rst_age <= ts_pll_rst ? inc(ts_rst_age) : '0;
    always_comb if (ts_pll_rst && 32'(ts_rst_age) >= LKD) assume (!ts_locked);

    // ------------------------------------------------------------ P1: mux and reset
    logic [7:0] ts_mux_age = '0;
    always_ff @(posedge clk50) ts_mux_age <= (past && ts_cur != $past(ts_cur)) ? '0 : inc(ts_mux_age);
    always_ff @(posedge clk50) if (past) begin
        if (ts_cur != $past(ts_cur))          P1_ts_mux: assert (ts_pll_rst && $past(ts_pll_rst) && 32'(ts_rst_age) >= W);
        if ($past(ts_pll_rst) && !ts_pll_rst) P1_ts_rel: assert (32'(ts_mux_age) >= W);
    end

    // ------------------------------------------------------------ requests
    logic [7:0] age = '0;                  // clocks the current request has been outstanding
    logic [2:0] cur_at_req = '0;
    logic       rst_in_req = 1'b0;         // the PLL was reset while taking this request
    logic       reset_in_req = 1'b0;       // a controller reset during this request
    logic       to_in_req = 1'b0;          // the timeout ran out during this request
    logic       started = 1'b0;            // past the first release since the last reset
    logic [7:0] ts_lk_run = '0;            // clocks the synchronised lock has been high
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
        ts_lk_run <= dut.tl[1] ? inc(ts_lk_run) : '0;      // the lock as the controller sees it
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

    // ------------------------------------------------------------ P10, P11: muxes, divider
    function automatic logic sel_in(input logic [2:0] s, input logic [3:0] r, input logic z);
        case (s)
            3'd0: return z;    3'd1: return r[0]; 3'd2: return r[1];
            3'd3: return r[2]; 3'd4: return r[3]; default: return z;
        endcase
    endfunction
    always_comb begin
        P10_ts_ref: assert (ts_ref == sel_in(ts_cur, ref_in, dut.r10));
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
        C_all_ok:     cover (ref_ok == 4'b1111);
    end
endmodule
