// Clock control for the timestamper's PLL and the Ethernet MAC's PTP reference clock, on the
// board's 50 MHz (clk50), which runs from configuration and is no PLL's output. Held in reset
// while rst_n is low (the base's system reset: low until the device has entered user mode and
// whenever the FPGA is reset); both PLLs are held in reset then too.
//
// References: NREF 10 MHz inputs (reference k on ref_in[k-1]), and reference 0, 10 MHz made
// from clk50 (divided by 5, both edges: 50% duty, as the PLLs require of a 10 MHz reference).
// Each PLL takes its 10 MHz through a clock mux in the fabric; a mux is changed only while its
// PLL is held in reset, so the glitch of the change never reaches a running PLL.
//
// Detection: each input is synchronised to clk50 and its rising edges counted over a gate of
// 2^GATE_LOG2 clocks (2^19: 10.5 ms). An input is present (ref_ok) when its count was within
// TOL of 10 MHz's in the last two gates. An input held steady (no board: the pins have weak
// pull-ups) or one far from 10 MHz is not. This is a test of the edge rate only (a signal at
// 40 or 60 MHz aliases to 10 MHz at the 50 MHz sampling); the PLL's lock is the real test.
// ref_valid: two gates have been counted since the reset.
//
// Lock: a PLL's locked output is believed only BLANK clocks or more after its reset is
// released, and must then stay high for 2^SETTLE_LOG2 clocks; a drop goes back to waiting.
// Waiting and settling together have 2^GATE_LOG2 clocks; then the attempt has failed.
//
// The timestamper's PLL: reference 0 from configuration. A request (ts_req toggles; ts_sel
// holds the reference wanted) is pending while the synchronised ts_req differs from ts_done,
// so one that arrives before the controller is ready is not lost. When idle, it takes it:
// - a reference other than 0 that is not present: the request fails at once, nothing changes;
// - otherwise: the PLL is held in reset, the mux changed, the reset released, the lock awaited.
//   If the lock fails on a reference other than 0, the same again for reference 0, and the
//   request fails; if it fails on reference 0, the request fails with the PLL left running
//   (unlocked) on 0. Never more than two attempts.
// ts_done toggles when the request is over, with ts_cur and ts_fail already set; they change
// only while a request is outstanding. ts_lost: the PLL has lost its lock since the last
// request was taken (after having had it); cleared when a request is taken.
//
// The MAC's PLL: held in reset until two gates have been counted. Then its reference is the
// first of MAC_PREF if that is present; if not, the controller waits for it until MAC_WAIT
// gates have been counted, then takes the first of MAC_PREF present, else 0. If the PLL does
// not lock on it, the next one of MAC_PREF present not yet tried, then 0 (reset held before
// each change); if not even 0 locks, it gives up (mac_dead) and leaves the PLL running on 0.
// Once locked (mac_chosen) the reference never changes; mac_lost: the lock has dropped since.
/* verilator lint_off UNUSEDSIGNAL */
module tsclk #(
    parameter int NREF = 4,
    // The MAC's references in order of preference, one per byte from byte 0; 0 ends the list.
    parameter logic [31:0] MAC_PREF = 32'h0000_0402,
    parameter int GATE_LOG2 = 19,
    parameter int EXPECT = 104858,      // 10 MHz edges in a gate: 10e6 * 2^19 / 50e6 = 104857.6
    parameter int TOL = 256,            // 0.24%
    parameter int SETTLE_LOG2 = 10,     // clocks the lock must hold before it is believed
    parameter int WAIT_LOG2 = 4,        // clocks a PLL is held in reset before and after its
                                        // mux changes (its reset needs 10 ns at least); twice
                                        // that from the reset to the counter PLL's release
    parameter int BLANK = 32,           // clocks after a release before the lock is looked at
    parameter int MAC_WAIT = 10         // gates to wait for the MAC's first reference (<= 15)
) (
    input  logic            clk50,
    input  logic            rst_n,       // asynchronous, low: reset
    input  logic [NREF-1:0] ref_in,
    output logic [NREF-1:0] ref_ok,
    output logic            ref_valid,
    // The timestamper's PLL
    output logic            ts_ref,
    output logic            ts_pll_rst,
    input  logic            ts_locked,
    input  logic [2:0]      ts_sel,      // another clock's: stable while ts_req is passed over
    input  logic            ts_req,      // another clock's toggle
    output logic            ts_done,     // toggle
    output logic [2:0]      ts_cur,
    output logic            ts_fail,
    output logic            ts_lost,
    // The MAC's PLL
    output logic            mac_ref,
    output logic            mac_pll_rst,
    input  logic            mac_locked,
    output logic [2:0]      mac_src,
    output logic            mac_chosen,
    output logic            mac_lost,
    output logic            mac_dead
);
    initial assert (NREF >= 1 && NREF <= 7) else $fatal(1, "NREF must be 1 to 7");
    initial assert (GATE_LOG2 > SETTLE_LOG2 + 1 && GATE_LOG2 > WAIT_LOG2 + 1)
        else $fatal(1, "the gate must be longer than the waits");
    initial assert (BLANK >= 1 && BLANK < (1 << (GATE_LOG2 - 1)) && MAC_WAIT >= 2 && MAC_WAIT <= 15)
        else $fatal(1, "BLANK or MAC_WAIT out of range");

    // ------------------------------------------------ reset, released in step with clk50
    logic [1:0] rs = '0;
    always_ff @(posedge clk50 or negedge rst_n)
        if (!rst_n) rs <= '0; else rs <= {rs[0], 1'b1};
    wire run = rs[1];

    // ------------------------------------------------ reference 0: clk50 / 5, 50% duty
    logic [2:0] d5 = '0;
    logic       r10p = 1'b0, r10n = 1'b0;
    always_ff @(posedge clk50) begin
        d5   <= (d5 == 3'd4) ? 3'd0 : d5 + 3'd1;
        r10p <= (d5 == 3'd4) || (d5 == 3'd0);      // high for two clocks
    end
    always_ff @(negedge clk50) r10n <= r10p;       // the same, half a clock later
    // One cell, so that no restructuring with the muxes can reorder its two inputs.
    (* keep = 1 *) logic r10;
    assign r10 = r10p | r10n;                      // high for two and a half clocks of five

    // ------------------------------------------------ detection
    logic [NREF-1:0] m1 = '0, m2 = '0, m3 = '0;    // m1: first stage of the synchronisers
    always_ff @(posedge clk50) begin m1 <= ref_in; m2 <= m1; m3 <= m2; end
    logic [GATE_LOG2-1:0] gate = '0;
    logic [GATE_LOG2-1:0] cnt [NREF];
    logic [NREF-1:0]      ok1 = '0;
    logic [3:0]           gates = '0;              // gates counted since the reset, to 15
    initial for (int k = 0; k < NREF; k++) cnt[k] = '0;
    initial ref_ok = '0;
    function automatic logic in_window(input logic [GATE_LOG2-1:0] c);
        return (32'(c) >= EXPECT - TOL) && (32'(c) <= EXPECT + TOL);
    endfunction
    always_ff @(posedge clk50) begin
        if (!run) begin
            gate <= '0; gates <= '0; ok1 <= '0; ref_ok <= '0;
            for (int k = 0; k < NREF; k++) cnt[k] <= '0;
        end else begin
            gate <= gate + 1'b1;
            for (int k = 0; k < NREF; k++) begin
                if (&gate) begin
                    ok1[k]    <= in_window(cnt[k]);
                    ref_ok[k] <= ok1[k] && in_window(cnt[k]);
                    cnt[k]    <= GATE_LOG2'(m2[k] && !m3[k]);
                end else if (m2[k] && !m3[k])
                    cnt[k] <= cnt[k] + 1'b1;
            end
            if (&gate && gates != 4'd15) gates <= gates + 1'b1;
        end
    end
    assign ref_valid = (gates >= 4'd2);

    // ------------------------------------------------ the muxes
    function automatic logic pick(input logic [2:0] s, input logic [NREF-1:0] r, input logic z);
        pick = z;
        for (int k = 1; k <= NREF; k++) if (s == 3'(k)) pick = r[k-1];
    endfunction
    logic [2:0] ts_mux = '0, mac_mux = '0;
    assign ts_ref  = pick(ts_mux, ref_in, r10);
    assign mac_ref = pick(mac_mux, ref_in, r10);
    function automatic logic present(input logic [2:0] s, input logic [NREF-1:0] ok);
        present = (s == 3'd0);
        for (int k = 1; k <= NREF; k++) if (s == 3'(k)) present = ok[k-1];
    endfunction

    // ------------------------------------------------ the timestamper's PLL
    logic [1:0] tl = '0;                           // ts_locked synchronised
    logic [1:0] rq = '0;                           // ts_req synchronised: rq[1]
    always_ff @(posedge clk50) begin tl <= {tl[0], ts_locked}; rq <= {rq[0], ts_req}; end
    typedef enum logic [2:0] {T_START, T_IDLE, T_RST, T_MUX, T_LOCK, T_SETTLE} tstate_t;
    tstate_t ts_st = T_START;
    // The states' values by name, for the formal harness (which can name a constant across
    // the hierarchy, not an enum's member).
    /* verilator lint_off UNUSEDPARAM */
    localparam logic [2:0] S_START = T_START, S_IDLE = T_IDLE, S_RST = T_RST, S_MUX = T_MUX,
                           S_LOCK = T_LOCK, S_SETTLE = T_SETTLE;
    /* verilator lint_on UNUSEDPARAM */
    logic [GATE_LOG2-1:0] ts_t = '0;               // the waits and the settle
    logic [GATE_LOG2-1:0] ts_to = '0;              // since the release: blank and timeout
    logic [2:0]           ts_want = '0;
    logic                 ts_had = 1'b0;           // the PLL has been locked since the last request
    initial begin ts_pll_rst = 1'b1; ts_done = 1'b0; ts_fail = 1'b0; ts_lost = 1'b0; end
    assign ts_cur = ts_mux;
    always_ff @(posedge clk50) begin
        ts_t  <= ts_t + 1'b1;
        if (!(&ts_to)) ts_to <= ts_to + 1'b1;      // stops at its end
        if (!run) begin
            // ts_done, ts_fail, ts_mux keep their values: the request handshake runs on.
            ts_pll_rst <= 1'b1; ts_t <= '0; ts_st <= T_START; ts_had <= 1'b0;
        end else case (ts_st)
            T_START: if (ts_t[WAIT_LOG2 + 1]) begin
                ts_pll_rst <= 1'b0; ts_to <= '0; ts_st <= T_IDLE;
            end
            T_IDLE: begin
                if (32'(ts_to) >= BLANK && tl[1]) ts_had <= 1'b1;
                if (ts_had && !tl[1]) ts_lost <= 1'b1;
                if (rq[1] != ts_done) begin
                    if (!present(ts_sel, ref_ok)) begin
                        ts_fail <= 1'b1; ts_done <= ~ts_done;
                    end else begin
                        ts_want <= ts_sel; ts_fail <= 1'b0; ts_lost <= 1'b0; ts_had <= 1'b0;
                        ts_pll_rst <= 1'b1; ts_t <= '0; ts_st <= T_RST;
                    end
                end
            end
            T_RST: if (ts_t[WAIT_LOG2]) begin ts_mux <= ts_want; ts_t <= '0; ts_st <= T_MUX; end
            T_MUX: if (ts_t[WAIT_LOG2]) begin
                ts_pll_rst <= 1'b0; ts_t <= '0; ts_to <= '0; ts_st <= T_LOCK;
            end
            T_LOCK, T_SETTLE:
                if (&ts_to) begin                          // no lasting lock in time
                    ts_fail <= 1'b1;
                    if (ts_want != 3'd0) begin             // try reference 0
                        ts_want <= 3'd0; ts_pll_rst <= 1'b1; ts_t <= '0; ts_st <= T_RST;
                    end else begin                         // not even 0: give up
                        ts_done <= ~ts_done; ts_st <= T_IDLE;
                    end
                end else if (ts_st == T_LOCK) begin
                    if (32'(ts_to) >= BLANK && tl[1]) begin ts_t <= '0; ts_st <= T_SETTLE; end
                end else if (!tl[1])
                    ts_st <= T_LOCK;                       // dropped: wait again
                else if (ts_t[SETTLE_LOG2]) begin
                    ts_had <= 1'b1; ts_done <= ~ts_done; ts_st <= T_IDLE;
                end
            default: ts_st <= T_IDLE;
        endcase
    end

    // ------------------------------------------------ the MAC's PLL
    logic [1:0] ml = '0;
    always_ff @(posedge clk50) ml <= {ml[0], mac_locked};
    typedef enum logic [2:0] {M_WAIT, M_MUX, M_LOCK, M_SETTLE, M_RUN, M_RST, M_DEAD} mstate_t;
    mstate_t mac_st = M_WAIT;
    /* verilator lint_off UNUSEDPARAM */
    localparam logic [2:0] SM_WAIT = M_WAIT, SM_MUX = M_MUX, SM_LOCK = M_LOCK,
                           SM_SETTLE = M_SETTLE, SM_RUN = M_RUN, SM_RST = M_RST, SM_DEAD = M_DEAD;
    /* verilator lint_on UNUSEDPARAM */
    logic [GATE_LOG2-1:0] mac_t = '0, mac_to = '0;
    logic [NREF:0]        tried = '0;              // bit r: reference r has failed to lock
    initial begin mac_pll_rst = 1'b1; mac_chosen = 1'b0; mac_lost = 1'b0; mac_dead = 1'b0; end
    assign mac_src = mac_mux;
    // The first reference of MAC_PREF that is present and not yet tried, else 0; and whether
    // it is the first of MAC_PREF not yet tried (then there is no reason to wait).
    function automatic logic [3:0] next_ref(input logic [NREF-1:0] ok, input logic [NREF:0] tr);
        logic stop = 1'b0, first = 1'b1;
        logic [2:0] r_ = 3'd0;
        logic is_first = 1'b0;
        for (int i = 0; i < 4; i++) begin
            int r = int'(MAC_PREF[8*i +: 8]);
            if (r == 0 || r > NREF) stop = 1'b1;
            if (!stop && !tr[r]) begin
                if (ok[r - 1]) begin r_ = 3'(r); is_first = first; stop = 1'b1; end
                first = 1'b0;
            end
        end
        return {is_first, r_};
    endfunction
    wire [3:0] nr = next_ref(ref_ok, tried);
    always_ff @(posedge clk50) begin
        mac_t <= mac_t + 1'b1;
        if (!(&mac_to)) mac_to <= mac_to + 1'b1;
        if (!run) begin
            // The mux keeps its value: it changes only after the reset has been held.
            mac_pll_rst <= 1'b1; mac_t <= '0; mac_st <= M_WAIT; mac_chosen <= 1'b0;
            mac_dead <= 1'b0; tried <= '0;
        end else case (mac_st)
            M_WAIT:                                        // reset held since the reset
                if (ref_valid && (nr[3] || gates >= 4'(MAC_WAIT))) begin
                    mac_mux <= nr[2:0]; mac_t <= '0; mac_st <= M_MUX;
                end
            M_MUX:  if (mac_t[WAIT_LOG2]) begin
                mac_pll_rst <= 1'b0; mac_t <= '0; mac_to <= '0; mac_st <= M_LOCK;
            end
            M_LOCK, M_SETTLE:
                if (&mac_to) begin                         // no lasting lock in time
                    if (mac_mux == 3'd0) begin
                        mac_dead <= 1'b1; mac_st <= M_DEAD;    // PLL left running on 0
                    end else begin
                        tried[mac_mux] <= 1'b1;
                        mac_pll_rst <= 1'b1; mac_t <= '0; mac_st <= M_RST;
                    end
                end else if (mac_st == M_LOCK) begin
                    if (32'(mac_to) >= BLANK && ml[1]) begin mac_t <= '0; mac_st <= M_SETTLE; end
                end else if (!ml[1])
                    mac_st <= M_LOCK;
                else if (mac_t[SETTLE_LOG2]) begin
                    mac_chosen <= 1'b1; mac_st <= M_RUN;
                end
            M_RST:  if (mac_t[WAIT_LOG2]) begin           // reset held: the next reference
                mac_mux <= nr[2:0]; mac_t <= '0; mac_st <= M_MUX;
            end
            M_RUN:  if (!ml[1]) mac_lost <= 1'b1;
            M_DEAD: ;
            default: begin                                 // only after an upset
                mac_pll_rst <= 1'b1; mac_chosen <= 1'b0; mac_t <= '0; mac_st <= M_RST;
            end
        endcase
    end
endmodule
/* verilator lint_on UNUSEDSIGNAL */
