// Clock control for the timestamper's PLL and the Ethernet MAC's PTP reference clock, on the
// board's 50 MHz (clk50), which runs from configuration and is no PLL's output.
//
// References: NREF 10 MHz inputs (reference k on ref_in[k-1]), and reference 0, 10 MHz made
// from clk50 (divided by 5, both edges: 50% duty, as the PLLs require of a 10 MHz reference).
// Each PLL takes its 10 MHz through a clock mux in the fabric; a mux is changed only while its
// PLL is held in reset, so the glitch of the change never reaches a running PLL.
//
// Detection: each input is synchronised to clk50 and its rising edges counted over a gate of
// 2^GATE_LOG2 clocks (2^19: 10.5 ms). An input is present (ref_ok) when its count was within
// TOL of 10 MHz's in the last two gates. An input held steady (no board: the pins have
// weak pull-ups) or one far from 10 MHz is not.
//
// The timestamper's PLL: reference 0 from configuration. A request (ts_req toggles; ts_sel
// holds the reference wanted, stable from before the toggle) is pending while the synchronised
// ts_req differs from ts_done, so one that arrives during the start-up wait is not lost; when
// the controller is idle it switches the PLL: if the reference is
// not present the request fails at once; otherwise the PLL is held in reset, the mux changed,
// the reset released, and the lock awaited for up to 2^GATE_LOG2 clocks. On a timeout it goes
// back to reference 0 and the request fails. ts_done toggles when the request is over, with
// ts_cur and ts_fail already set.
//
// The MAC's PLL: held in reset from configuration until two gates have passed; then the first
// reference in MAC_PREF that is present (else 0) is chosen and the PLL released, never to
// change. If it does not lock in time, reference 0 instead (reset held first, as for a switch).
/* verilator lint_off UNUSEDSIGNAL */
module tsclk #(
    parameter int NREF = 4,
    // The MAC's references in order of preference, one per byte from byte 0; 0 ends the list.
    parameter logic [31:0] MAC_PREF = 32'h0000_0402,
    parameter int GATE_LOG2 = 19,
    parameter int EXPECT = 104858,      // 10 MHz edges in a gate: 10e6 * 2^19 / 50e6 = 104857.6
    parameter int TOL = 256,            // 0.24%
    parameter int SETTLE_LOG2 = 10,     // clocks waited after lock before a request is over
    parameter int WAIT_LOG2 = 4         // clocks a PLL is held in reset before and after its
                                        // mux changes (its reset needs 10 ns at least); twice
                                        // that from configuration to the counter PLL's release
) (
    input  logic            clk50,
    input  logic [NREF-1:0] ref_in,
    output logic [NREF-1:0] ref_ok,
    // The timestamper's PLL
    output logic            ts_ref,
    output logic            ts_pll_rst,
    input  logic            ts_locked,
    input  logic [2:0]      ts_sel,      // another clock's: stable while ts_req is passed over
    input  logic            ts_req,      // another clock's toggle
    output logic            ts_done,     // toggle
    output logic [2:0]      ts_cur,
    output logic            ts_fail,
    // The MAC's PLL
    output logic            mac_ref,
    output logic            mac_pll_rst,
    input  logic            mac_locked,
    output logic [2:0]      mac_src,
    output logic            mac_chosen
);
    initial assert (NREF >= 1 && NREF <= 7) else $fatal(1, "NREF must be 1 to 7");
    initial assert (GATE_LOG2 > SETTLE_LOG2 && GATE_LOG2 > WAIT_LOG2 + 1)
        else $fatal(1, "the gate must be longer than the waits");

    // ------------------------------------------------ reference 0: clk50 / 5, 50% duty
    logic [2:0] d5 = '0;
    logic       r10p = 1'b0, r10n = 1'b0;
    always_ff @(posedge clk50) begin
        d5   <= (d5 == 3'd4) ? 3'd0 : d5 + 3'd1;
        r10p <= (d5 == 3'd4) || (d5 == 3'd0);      // high for two clocks
    end
    always_ff @(negedge clk50) r10n <= r10p;       // the same, half a clock later
    wire r10 = r10p | r10n;                        // high for two and a half clocks of five

    // ------------------------------------------------ detection
    logic [NREF-1:0] m1 = '0, m2 = '0, m3 = '0;    // m1: first stage of the synchronisers
    always_ff @(posedge clk50) begin m1 <= ref_in; m2 <= m1; m3 <= m2; end
    logic [GATE_LOG2-1:0] gate = '0;
    logic [GATE_LOG2-1:0] cnt [NREF];
    logic [NREF-1:0]      ok1 = '0;
    logic [1:0]           gates = '0;              // gates completed, to 3
    initial for (int k = 0; k < NREF; k++) cnt[k] = '0;
    initial ref_ok = '0;
    always_ff @(posedge clk50) begin
        gate <= gate + 1'b1;
        for (int k = 0; k < NREF; k++) begin
            if (&gate) begin
                ok1[k]    <= (32'(cnt[k]) >= EXPECT - TOL) && (32'(cnt[k]) <= EXPECT + TOL);
                ref_ok[k] <= ok1[k] && (32'(cnt[k]) >= EXPECT - TOL) && (32'(cnt[k]) <= EXPECT + TOL);
                cnt[k]    <= GATE_LOG2'(m2[k] && !m3[k]);
            end else if (m2[k] && !m3[k])
                cnt[k] <= cnt[k] + 1'b1;
        end
        if (&gate && gates != 2'd3) gates <= gates + 1'b1;
    end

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
    logic [GATE_LOG2-1:0] ts_t = '0;
    logic [2:0]           ts_want = '0;
    initial begin ts_pll_rst = 1'b1; ts_done = 1'b0; ts_fail = 1'b0; end
    assign ts_cur = ts_mux;
    always_ff @(posedge clk50) begin
        ts_t <= ts_t + 1'b1;
        case (ts_st)
            T_START: if (ts_t[WAIT_LOG2 + 1]) begin ts_pll_rst <= 1'b0; ts_st <= T_IDLE; end
            T_IDLE: if (rq[1] != ts_done) begin
                if (!present(ts_sel, ref_ok)) begin
                    ts_fail <= 1'b1; ts_done <= ~ts_done;
                end else begin
                    ts_want <= ts_sel; ts_fail <= 1'b0;
                    ts_pll_rst <= 1'b1; ts_t <= '0; ts_st <= T_RST;
                end
            end
            T_RST: if (ts_t[WAIT_LOG2]) begin ts_mux <= ts_want; ts_t <= '0; ts_st <= T_MUX; end
            T_MUX: if (ts_t[WAIT_LOG2]) begin ts_pll_rst <= 1'b0; ts_t <= '0; ts_st <= T_LOCK; end
            T_LOCK:
                if (tl[1]) begin ts_t <= '0; ts_st <= T_SETTLE; end
                else if (&ts_t) begin                      // no lock: back to reference 0
                    ts_fail <= 1'b1;
                    ts_want <= 3'd0;
                    ts_pll_rst <= 1'b1; ts_t <= '0; ts_st <= T_RST;
                end
            T_SETTLE: if (ts_t[SETTLE_LOG2]) begin ts_done <= ~ts_done; ts_st <= T_IDLE; end
            default: ts_st <= T_IDLE;
        endcase
    end

    // ------------------------------------------------ the MAC's PLL
    logic [1:0] ml = '0;
    always_ff @(posedge clk50) ml <= {ml[0], mac_locked};
    typedef enum logic [2:0] {M_WAIT, M_MUX, M_LOCK, M_RUN, M_RST} mstate_t;
    mstate_t mac_st = M_WAIT;
    logic [GATE_LOG2-1:0] mac_t = '0;
    initial begin mac_pll_rst = 1'b1; mac_chosen = 1'b0; end
    assign mac_src = mac_mux;
    // The first reference of MAC_PREF that is present, else 0.
    function automatic logic [2:0] first_ok(input logic [NREF-1:0] ok);
        logic done_ = 1'b0;
        first_ok = 3'd0;
        for (int i = 0; i < 4; i++) begin
            int r = int'(MAC_PREF[8*i +: 8]);
            if (r == 0) done_ = 1'b1;
            if (!done_ && r <= NREF && ok[(r > 0 ? r : 1) - 1]) begin
                first_ok = 3'(r); done_ = 1'b1;
            end
        end
    endfunction
    always_ff @(posedge clk50) begin
        mac_t <= mac_t + 1'b1;
        case (mac_st)
            M_WAIT: if (gates >= 2'd2) begin mac_mux <= first_ok(ref_ok); mac_t <= '0; mac_st <= M_MUX; end
            M_MUX:  if (mac_t[WAIT_LOG2]) begin mac_pll_rst <= 1'b0; mac_t <= '0; mac_st <= M_LOCK; end
            M_LOCK:
                if (ml[1]) begin mac_chosen <= 1'b1; mac_st <= M_RUN; end
                else if (&mac_t) begin                     // no lock: reference 0
                    mac_pll_rst <= 1'b1; mac_t <= '0; mac_st <= M_RST;
                end
            M_RST:  if (mac_t[WAIT_LOG2]) begin mac_mux <= 3'd0; mac_t <= '0; mac_st <= M_MUX; end
            default: ;
        endcase
    end
endmodule
/* verilator lint_on UNUSEDSIGNAL */
