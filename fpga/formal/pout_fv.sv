// Formal harness for src/ts.sv's periodic output (pout.sby). Multiclock: the system clock
// clk_s and the counter clock clk_f each toggle on the formal steps their enables choose, so
// their rates and phases are anything at all, and either may stand still for as long as it
// likes. Registers updated every step are fv_step instances (fv_step.v): read_slang does not
// know the global clock.
//
// The bus master is free: it may read or write PEROUT, the target, the width, CLKSEL, CTRL
// and ENABLE at any time, with any data, except that the target and the width stay below 2^63 (so that
// target + width does not wrap; the counter itself takes centuries to get there). The PLL's
// locked signal is anything at all, at any time, and so is the one channel's input (so the
// FIFO may hold events). The clock controller is a model that ends a
// switch (toggles done) at some step after it is asked. The system reset is low for the first
// system clocks only.
//
// Properties (bmc task), all for every run:
//  G1 The comparison counter is the counter + 3.
//  H1 With ARM, the level to the counter side and its acknowledgement all low (not armed, not
//     busy), the counter side is not armed, nothing of the handshake is on its way, and no
//     pulse's toggle is on its way: every pulse begun has been counted.
//  H2 The target and the width do not change while armed or busy; target + width, as the
//     counter side reads it, is the target plus the width (4 clocks at least) whenever the
//     counter side may be armed.
//  R1 A pulse begins only on the clock edge that loads the target (in counter clocks) into
//     the counter, and the output rises only when a pulse begins.
//  R2 Between one arming and the next, at most one pulse begins.
//  R3 COUNT is the number of pulses begun, less the one whose toggle is on its way.
//  F1 While the output is high, the counter is below the end of the pulse (so the end is
//     still to come: the output cannot stay high for ever).
//  F2 The output falls on the clock edge that loads the pulse's end into the counter, or
//     because EN was low, or the PLL was not locked.
//  E1 With EN low at the counter side on one clock edge, the output is low after it.
//  E2 The register that drives the pin and the one PEROUT's level reads are equal.
//  L1 While the PLL is not locked the output is low, and the enable's synchroniser is clear.
//  S1 A system clock after a counter clock switch is under way, ARM and EN are clear.
//  P1 PEND rises only on the system clock after the one that counts a pulse's beginning.
//  P2 On that clock PEND is set, whatever was written (a pulse that begins as PEND is cleared
//     is not lost), while output remains enabled and locked.
//  P3 A write of 1 to PEND clears it unless a pulse was counted on the same clock, and changes
//     neither EN nor IE, nor ARM (which only a pulse's beginning or a switch then changes).
//  P4 PEND stays set until acknowledged or disabled.
//  P5 A system clock after EN is clear, PEND is clear.
//  I1 The interrupt is, on each system clock, CTRL[0] and (FIFO not empty or IE and PEND) of
//     the clock before.
//
// Covers: a pulse of the width written; two pulses; a pulse that begins while the one before
// is high; an arming cancelled, after the counter side had it, with no pulse; the PLL losing
// its lock during a pulse; a switch request refused while armed; a pulse raising the interrupt with the FIFO
// empty; PEND set again by a pulse counted on the clock that clears it; the interrupt from
// the FIFO alone.
module pout_fv (
    // Independent of sampler implementation, latency and input spacing.
    input logic [0:0] hit, falling,
    input logic [63:0] tick [1],
    input logic [1:0] bin [1],
    input logic        step_s, step_f,    // the clocks' enables
    input logic        lock,              // the PLL's locked signal
    input logic        m_go, m_wr,        // the bus master's choices
    input logic [2:0]  m_reg,
    input logic [31:0] m_data,
    input logic        c_done_go          // the controller model ends a switch
);
    // ------------------------------------------------------------ clocks and reset
    logic clk_s, clk_f;
    logic [13:0] u_clk_pad;
    fv_step u_clk (.d({14'd0, clk_s ^ step_s, clk_f ^ step_f}), .q({u_clk_pad, clk_s, clk_f}));
    always_comb assume (step_s || step_f);
    logic [1:0] rst_cnt = '0;
    logic       rst_s_n = 1'b0;
    always_ff @(posedge clk_s) begin
        if (rst_cnt != 2'd2) rst_cnt <= rst_cnt + 1'b1;
        rst_s_n <= (rst_cnt == 2'd2);
    end

    // ------------------------------------------------------------ the controller model
    logic clk_req, c_done;
    logic [2:0] clk_sel;
    logic [14:0] u_ctl_pad;
    fv_step u_ctl (.d({15'd0, (clk_req != c_done && c_done_go) ? ~c_done : c_done}),
                   .q({u_ctl_pad, c_done}));

    // ------------------------------------------------------------ the timestamper
    logic [7:0]  address = '0;
    logic        read = 1'b0, write = 1'b0;
    logic [31:0] writedata = '0;
    logic [31:0] readdata;
    logic        readdatavalid, waitrequest, irq, pout;
    ts #(.NCH(1), .FIFO_AW(1), .INTERNAL(32'd1), .NREF(1), .REF_INFO(32'h0000_0040),
         .NOW_TO(4), .HAS_PEROUT(1'b1)) dut (
        .skew_mode(), .cal_run(), .cal_in(1'b0),
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(address), .avs_read(read), .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(4'hf), .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest),
        .clk_f(clk_f), .cnt_f(), .sample_data(), .hit, .falling, .tick, .bin,
        .pll_locked(lock),
        .tin('0), .cnt_out(), .pout(pout), .irq(irq),
        .clk_sel(clk_sel), .clk_req(clk_req), .clk_done(c_done), .clk_cur(3'd0),
        .clk_fail(1'b0), .clk_lost(1'b0), .ref_ok(7'd0), .ref_valid(1'b1));

    // ------------------------------------------------------------ the bus master
    // Registers: 0 PEROUT, 1 PEROUT_T_LO, 2 PEROUT_T_HI, 3 PEROUT_W_LO, 4 PEROUT_W_HI,
    // 5 CLKSEL, 6 CTRL, 7 ENABLE.
    logic [7:0] m_addr;
    always_comb case (m_reg)
        3'd0: m_addr = 8'h6c; 3'd1: m_addr = 8'h70; 3'd2: m_addr = 8'h74; 3'd3: m_addr = 8'h78;
        3'd4: m_addr = 8'h7c; 3'd5: m_addr = 8'h34; 3'd6: m_addr = 8'h10; default: m_addr = 8'h18;
    endcase
    wire m_hi = (m_reg == 3'd2 || m_reg == 3'd4);
    always_ff @(posedge clk_s)
        if (!rst_s_n) begin read <= 1'b0; write <= 1'b0; end
        else if (!(read || write) || !waitrequest) begin
            read      <= m_go && !m_wr;
            write     <= m_go &&  m_wr;
            address   <= m_addr;
            writedata <= m_hi ? {1'b0, m_data[30:0]} : m_data;
        end

    // ------------------------------------------------------------ G1, H1, H2, E2, L1
    wire [63:0] w_clk = (dut.u_raw.u_perout.pw_s < 64'd4) ? 64'd4 : dut.u_raw.u_perout.pw_s;
    always_comb begin
        G1_ahead: assert (dut.u_raw.u_perout.cnt_p == dut.u_raw.cnt_f + 64'd3);
        if (dut.u_raw.u_perout.p_idle) begin
            H1_handshake: assert (!dut.u_raw.u_perout.parm_m1 && !dut.u_raw.u_perout.parm_f && !dut.u_raw.u_perout.pack_m1 && !dut.u_raw.u_perout.pack_m2
                                  && !dut.u_raw.u_perout.pack_s);
            H1_counted: assert (dut.u_raw.u_perout.pfire_f == dut.u_raw.u_perout.pfr_m1 && dut.u_raw.u_perout.pfr_m1 == dut.u_raw.u_perout.pfr_s
                                && dut.u_raw.u_perout.pfr_s == dut.u_raw.u_perout.pfr_d);
        end
        if (dut.u_raw.u_perout.parm_s || dut.u_raw.u_perout.parm_m1 || dut.u_raw.u_perout.parm_f)
            H2_end: assert (dut.u_raw.u_perout.pf_s == dut.u_raw.u_perout.pt_s + w_clk);
        E2_equal: assert (dut.u_raw.u_perout.pout_r == dut.u_raw.u_perout.plv_f && pout == dut.u_raw.u_perout.pout_r);
        if (!lock) L1_unlocked: assert (!pout && !dut.u_raw.u_perout.pen_m1 && !dut.u_raw.u_perout.pen_f);
    end
    logic        idle_d = 1'b1, busy_d = 1'b0;
    logic [63:0] pt_d = '0, pw_d = '0;
    always_ff @(posedge clk_s) begin
        idle_d <= dut.u_raw.u_perout.p_idle;
        busy_d <= dut.u_raw.clk_busy;
        pt_d <= dut.u_raw.u_perout.pt_s; pw_d <= dut.u_raw.u_perout.pw_s;
        if (!idle_d && rst_s_n) H2_still: assert (dut.u_raw.u_perout.pt_s == pt_d && dut.u_raw.u_perout.pw_s == pw_d);
        if (busy_d) S1_switch: assert (!dut.u_raw.u_perout.parm_p && !dut.u_raw.u_perout.pen_s);
    end

    // ------------------------------------------------------------ P1 to P5, I1
    // The clock before: a pulse counted, a write of 1 to PEND, and the registers.
    wire  tog_s = (dut.u_raw.u_perout.pfr_s != dut.u_raw.u_perout.pfr_d);
    wire  clr_w = write && address == 8'h6c && writedata[6];
    logic refused_d = 0, fired_d = 0;
    logic locked_d = 0, disable_d = 0;
    logic spast = 1'b0, tog_sd = 1'b0, clr_d = 1'b0, rst_d = 1'b0;
    logic ppend_d = 1'b0, pen_sd = 1'b0, pie_d = 1'b0, parm_pd = 1'b0, irq_w = 1'b0, emp_d = 1'b0;
    always_ff @(posedge clk_s) begin
        refused_d <= write && address == 8'h6c && !writedata[6] && &writedata[1:0] &&
                     (!dut.u_raw.u_perout.p_idle || !dut.u_raw.lock_m[1] || dut.u_raw.clk_busy);
        fired_d <= dut.u_raw.u_perout.pfired;
        locked_d <= dut.u_raw.lock_m[1];
        disable_d <= write && address == 8'h6c && !writedata[6] && !writedata[1];
        spast   <= 1'b1;
        tog_sd  <= tog_s;
        clr_d   <= clr_w;
        rst_d   <= rst_s_n;
        ppend_d <= dut.u_raw.u_perout.ppend; pen_sd <= dut.u_raw.u_perout.pen_s; pie_d <= dut.u_raw.u_perout.pie; parm_pd <= dut.u_raw.u_perout.parm_p;
        emp_d   <= dut.u_raw.empty;
        irq_w   <= dut.u_raw.irq_en && (!dut.u_raw.empty || (dut.u_raw.u_perout.pie && dut.u_raw.u_perout.ppend));
        if (spast) begin
            if (refused_d && rst_d) begin
                Refused_ie: assert (dut.u_raw.u_perout.pie == pie_d);
                Refused_fired: assert (dut.u_raw.u_perout.pfired == (fired_d || tog_sd));
            end
            if (dut.u_raw.u_perout.ppend && !ppend_d) P1_only: assert (tog_sd);
            if (tog_sd && pen_sd && rst_d && locked_d && !busy_d && !disable_d) P2_set: assert (dut.u_raw.u_perout.ppend);
            if (clr_d && !tog_sd) P3_clear: assert (!dut.u_raw.u_perout.ppend);
            if (clr_d && rst_d) begin
                P3_ie: assert (dut.u_raw.u_perout.pie == pie_d);
                if (locked_d && !busy_d) P3_en: assert (dut.u_raw.u_perout.pen_s == pen_sd);
                if (locked_d && !busy_d && !tog_sd) P3_arm: assert (dut.u_raw.u_perout.parm_p == parm_pd);
            end
            if (ppend_d && pen_sd && rst_d && locked_d && !busy_d && !disable_d && !clr_d) P4_stays: assert (dut.u_raw.u_perout.ppend);
            if (!pen_sd || !locked_d || busy_d || disable_d) P5_off: assert (!dut.u_raw.u_perout.ppend);
            if (rst_d) I1_irq: assert (irq == irq_w);
            C_irq:   cover (irq && emp_d && ppend_d && pie_d);
            C_again: cover (clr_d && tog_sd && ppend_d && dut.u_raw.u_perout.ppend);
            C_fifo:  cover (irq && !ppend_d);
        end
    end

    // ------------------------------------------------------------ R1, F1, F2, E1
    logic fire_d = 1'b0, pout_d = 1'b0, pen_d = 1'b0, fpast = 1'b0;
    logic unl;                             // the PLL has been unlocked at some step
    logic [14:0] u_unl_pad;
    fv_step u_unl (.d({15'd0, unl || !lock}), .q({u_unl_pad, unl}));
    always_ff @(posedge clk_f) begin
        fpast  <= 1'b1;
        fire_d <= dut.u_raw.u_perout.fire;
        pout_d <= dut.u_raw.u_perout.pout_r;
        pen_d  <= dut.u_raw.u_perout.pen_f;
        if (dut.u_raw.u_perout.fire)
            R1_at_target: assert (dut.u_raw.cnt_f + 64'd1 == dut.u_raw.u_perout.pt_s);
        if (dut.u_raw.u_perout.pout_r && !pout_d) R1_rise: assert (fire_d);
        if (dut.u_raw.u_perout.pout_r) F1_ahead: assert (dut.u_raw.cnt_f < dut.u_raw.u_perout.pf_f);
        if (fpast && pout_d && !dut.u_raw.u_perout.pout_r && pen_d && !unl && lock)
            F2_at_end: assert (dut.u_raw.cnt_f == dut.u_raw.u_perout.pf_f);
        if (fpast && !pen_d) E1_disabled: assert (!dut.u_raw.u_perout.pout_r);
    end

    // ------------------------------------------------------------ R2, R3
    logic       pfire_d, parm_p_d;
    logic [3:0] n_fire;                    // pulses begun (mod 16)
    logic [1:0] n_since;                   // pulses begun since the last arming
    wire        tog    = (dut.u_raw.u_perout.pfire_f != pfire_d);
    wire        armed  = dut.u_raw.u_perout.parm_p && !parm_p_d;
    wire [3:0]  n_fire_n  = n_fire + 4'(tog);
    wire [1:0]  n_since_n = armed ? 2'd0 : (n_since == 2'd3 ? 2'd3 : n_since + 2'(tog));
    logic [7:0] u_cnt_pad;
    fv_step u_cnt (.d({8'd0, dut.u_raw.u_perout.pfire_f, dut.u_raw.u_perout.parm_p, n_fire_n, n_since_n}),
                   .q({u_cnt_pad, pfire_d, parm_p_d, n_fire, n_since}));
    always_comb begin
        R2_once: assert (n_since_n <= 2'd1);
        R3_count: assert (4'(n_fire_n - dut.u_raw.u_perout.pcount[3:0]) == 4'(dut.u_raw.u_perout.pfire_f != dut.u_raw.u_perout.pfr_d));
    end

    // ------------------------------------------------------------ covers
    logic had_arm_f = 1'b0;                // the counter side has had this arming
    always_ff @(posedge clk_f) begin
        if (dut.u_raw.u_perout.parm_f) had_arm_f <= 1'b1;
        C_pulse: cover (fpast && pout_d && !dut.u_raw.u_perout.pout_r && pen_d && lock && !unl
                        && dut.u_raw.u_perout.pw_s == 64'd6);
        C_merge: cover (dut.u_raw.u_perout.fire && dut.u_raw.u_perout.pout_r);
    end
    always_ff @(posedge clk_s) begin
        C_two:    cover (dut.u_raw.u_perout.pcount == 8'd2);
        C_cancel: cover (had_arm_f && dut.u_raw.u_perout.p_idle && dut.u_raw.u_perout.pcount == 8'd0 && rst_s_n && !unl);
        if (spast && pen_sd && rst_d) No_switch: assert (!dut.u_raw.clk_busy);
        C_switch: cover (write && address == 8'h34 && writedata[2:0] == 1 && dut.u_raw.u_perout.parm_p);
    end
    always_comb C_unlock: cover (!lock && pout_d && dut.u_raw.u_perout.pen_s);
endmodule
