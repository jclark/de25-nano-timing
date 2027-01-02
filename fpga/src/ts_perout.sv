// One pulse per arm. The register side may reuse the target and
// width once the arm handshake completes, even during a high pulse.
module ts_perout #(parameter bit HAS_PEROUT = 0) (
    input logic clk_s, clk_f, rst_s_n, pll_locked, locked, clk_busy,
    input logic wr_ctrl, wr_pt_lo, wr_pt_hi, wr_pw_lo, wr_pw_hi,
    input logic [31:0] avs_writedata, en_mask,
    output logic [63:0] pt_s, pw_s,
    output logic [31:0] status,
    output logic pending, pout
);
    initial begin pt_s = '0; pw_s = '0; end
    // The periodic output's: the target and target + width are read by the fast side only
    // while armed, and change only while it is not.
    logic [63:0] pf_s = '0;               // target + width, in counter clocks
    logic        parm_s = 1'b0;           // armed, to the fast side: up until acknowledged
    logic        pen_s = 1'b0;            // EN

    // The periodic output. cnt_p is always cnt_f + 3: a comparison takes two clocks (eight
    // parts, then all of them) and the output register one, so the output changes on the clock
    // edge that loads the compared value into cnt_f.
    logic [63:0] cnt_p = 64'd3;
    always_ff @(posedge clk_f) cnt_p <= cnt_p + 64'd1;
    function automatic logic [7:0] eq8(input logic [63:0] a, input logic [63:0] b);
        logic [63:0] x;
        x = a ^ b;
        for (int j = 0; j < 8; j++) eq8[j] = (x[8*j +: 8] == 8'd0);
    endfunction
    logic        parm_m1 = 1'b0, parm_f = 1'b0, pen_m1 = 1'b0, pen_f = 1'b0;
    logic [7:0]  eqr = '0, eqf = '0;
    logic        rise_hit = 1'b0, fall_hit = 1'b0;
    logic [63:0] pf_f = '0;               // when the pulse under way ends
    logic        pdone_f = 1'b0;          // this arming has fired
    logic        pfire_f = 1'b0;          // toggles when a pulse begins
    wire         fire = rise_hit && parm_f && pen_f && !pdone_f;
    always_ff @(posedge clk_f) begin
        parm_m1 <= parm_s; parm_f <= parm_m1;
        eqr      <= eq8(cnt_p, pt_s);
        rise_hit <= &eqr;
        // A pulse that begins drops any fall still in the pipeline: it was the pulse before's.
        eqf      <= fire ? 8'd0 : eq8(cnt_p, pf_f);
        fall_hit <= !fire && (&eqf);
        if (!parm_f)   pdone_f <= 1'b0;
        else if (fire) pdone_f <= 1'b1;
        if (fire) begin
            pf_f    <= pf_s;
            pfire_f <= ~pfire_f;
        end
    end
    // Two registers, always equal: pout_r drives the pin and nothing else, plv_f is the level
    // that PEROUT[4] reads. Low at once when the PLL is not locked, whether or not the clock runs; the
    // enable's synchroniser too, so that a stopped clock leaves no enable behind in it.
    (* preserve, dont_merge, syn_preserve = 1, syn_keep = 1 *) logic pout_r = 1'b0;
    (* preserve, dont_merge, syn_preserve = 1, syn_keep = 1 *) logic plv_f = 1'b0;
    always_ff @(posedge clk_f or negedge pll_locked)
        if (!pll_locked) begin
            pen_m1 <= 1'b0; pen_f <= 1'b0;
        end else begin
            pen_m1 <= pen_s; pen_f <= pen_m1;
        end
    always_ff @(posedge clk_f or negedge pll_locked)
        if (!pll_locked) begin
            pout_r <= 1'b0; plv_f <= 1'b0;
        end else if (!pen_f) begin
            pout_r <= 1'b0; plv_f <= 1'b0;
        end else if (fire) begin
            pout_r <= 1'b1; plv_f <= 1'b1;
        end else if (fall_hit) begin
            pout_r <= 1'b0; plv_f <= 1'b0;
        end
    assign pout = pout_r;

    // From the periodic output: the fast side's armed level back again (the acknowledgement),
    // four stages, and its pulse toggle, three, so that a pulse that began as the output was
    // disarmed is counted before BUSY clears; the output's level. parm_s rises only with
    // everything from it to pack_d low, and falls only with pack_d high, so each change passes
    // the whole way before the next: with parm_p, parm_s and pack_d low, the fast side is not
    // armed and no pulse's toggle is on its way.
    logic           pack_m1 = 1'b0, pack_m2 = 1'b0, pack_s = 1'b0, pack_d = 1'b0;
    logic           pfr_m1 = 1'b0, pfr_s = 1'b0, pfr_d = 1'b0;
    logic           plv_m1 = 1'b0, plv_s = 1'b0;

    logic        parm_p = 1'b0;           // PEROUT ARM
    logic        pfired = 1'b0;           // PEROUT FIRED
    logic [7:0]  pcount = '0;             // PEROUT COUNT
    logic        pie = 1'b0;              // PEROUT IE
    logic        ppend = 1'b0;            // PEROUT PEND
    wire         p_idle = !parm_p && !parm_s && !pack_d;
    wire [63:0]  pw_clk = (pw_s < 64'd4) ? 64'd4 : pw_s;

    assign pending = pie && ppend;
    assign status = !HAS_PEROUT ? 32'd0 :
                    {8'd0, pcount, 9'd0, ppend, pie, plv_s, pfired,
                     !parm_p && !p_idle, pen_s, parm_p};

    always_ff @(posedge clk_s) begin
        pack_m1 <= parm_f; pack_m2 <= pack_m1; pack_s <= pack_m2; pack_d <= pack_s;
        pfr_m1 <= pfire_f; pfr_s <= pfr_m1; pfr_d <= pfr_s;
        plv_m1 <= plv_f;   plv_s <= plv_m1;
        // The periodic output. ARM reaches the fast side a clock after it is set, so the
        // target and target + width have been still for a clock or more by then.
        if (!parm_s)                    parm_s <= parm_p;
        else if (!parm_p && pack_d)     parm_s <= 1'b0;
        pf_s   <= pt_s + pw_clk;
        // A write with [6] set clears PEND and does nothing else: the
        // driver can clear it without knowing whether the output is still armed.
        if (HAS_PEROUT && wr_ctrl) begin
            if (avs_writedata[6]) begin
                ppend <= 1'b0;
            end else if (avs_writedata[1:0] != 2'b11 || (p_idle && locked && !clk_busy)) begin
                // A refused arming must also preserve FIRED and IE.
                pen_s <= avs_writedata[1];
                pie   <= avs_writedata[5];
                if (avs_writedata[1:0] != 2'b11) begin
                    parm_p <= 1'b0;
                end else begin
                    parm_p <= 1'b1;
                    pfired <= 1'b0;
                end
            end
        end
        if (HAS_PEROUT && p_idle) begin
            if (wr_pt_lo) pt_s[31:0]  <= (pt_s[31:0]  & ~en_mask) | (avs_writedata & en_mask);
            if (wr_pt_hi) pt_s[63:32] <= (pt_s[63:32] & ~en_mask) | (avs_writedata & en_mask);
            if (wr_pw_lo) pw_s[31:0]  <= (pw_s[31:0]  & ~en_mask) | (avs_writedata & en_mask);
            if (wr_pw_hi) pw_s[63:32] <= (pw_s[63:32] & ~en_mask) | (avs_writedata & en_mask);
        end
        if (pfr_s != pfr_d) begin             // a pulse has begun: disarmed until armed again
            pcount <= pcount + 1'b1;
            pfired <= 1'b1;
            parm_p <= 1'b0;
            ppend  <= 1'b1;                   // after the write above: a pulse is not lost
        end
        if (!pen_s || !locked || clk_busy ||
            (wr_ctrl && !avs_writedata[6] && !avs_writedata[1])) ppend <= 1'b0;            // with EN clear (so after a switch too): none
        if (clk_busy || !locked || !rst_s_n) begin       // a switch (or a reset): off
            parm_p <= 1'b0; pen_s <= 1'b0;
        end

        if (!rst_s_n) begin
            pt_s <= '0; pw_s <= '0; pfired <= 1'b0; pcount <= '0;
            pie <= 1'b0; ppend <= 1'b0;
        end
    end
endmodule
