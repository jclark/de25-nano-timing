// Two sampling banks share one oscillator and one startup sequence.
// Release both dividers and all deserializers before enabling either PLL output.
module dock_clock(input wire reference, clk, output wire clk_f, fast, qp, n, qn, fast14, word14, locked);
    wire lock4, lock2, run;
    wire raw_lock = lock4 && lock2;
    ts_serial_start start (.clk, .raw_lock, .locked, .run);
    PLL #(.FCLKIN("50"), .IDIV_SEL(1), .FBDIV_SEL(1), .MDIV_SEL(16),
          .LPF_CAP(2'b10), .CLKFB_SEL("INTERNAL"),
          .CLKOUT0_EN("TRUE"), .ODIV0_SEL(2),
          .CLKOUT1_EN("TRUE"), .ODIV1_SEL(2), .CLKOUT1_PE_FINE(4),
          .CLKOUT2_EN("TRUE"), .ODIV2_SEL(2), .CLKOUT2_PE_COARSE(1),
          .CLKOUT3_EN("TRUE"), .ODIV3_SEL(2), .CLKOUT3_PE_COARSE(1), .CLKOUT3_PE_FINE(4)
    ) pll (
        .CLKIN(reference), .LOCK(lock4), .CLKOUT0(fast), .CLKOUT1(qp),
        .CLKOUT2(n), .CLKOUT3(qn), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUT(),
        .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0), .SSCPOL(1'b0), .SSCON(1'b0),
        .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0), .FBDSEL(6'd0), .IDSEL(6'd0),
        .MDSEL(7'd0), .MDSEL_FRAC(3'd0), .ODSEL0(7'd0), .ODSEL0_FRAC(3'd0),
        .ODSEL1(7'd0), .ODSEL2(7'd0), .ODSEL3(7'd0), .ODSEL4(7'd0), .ODSEL5(7'd0),
        .ODSEL6(7'd0), .DT0(4'd0), .DT1(4'd0), .DT2(4'd0), .DT3(4'd0),
        .ICPSEL(6'd0), .LPFRES(3'd0), .LPFCAP(2'd0),
        .ENCLK0(run), .ENCLK1(run), .ENCLK2(run), .ENCLK3(run),
        .ENCLK4(1'b1), .ENCLK5(1'b1), .ENCLK6(1'b1));
    CLKDIV #(.DIV_MODE("4")) divider (.CLKOUT(clk_f), .HCLKIN(fast),
        .RESETN(locked), .CALIB(1'b0));
    PLL #(.FCLKIN("50"), .IDIV_SEL(1), .FBDIV_SEL(1),
          .MDIV_SEL(14), .LPF_CAP(2'b10), .CLKFB_SEL("INTERNAL"),
          .CLKOUT0_EN("TRUE"), .ODIV0_SEL(1),
          .CLKOUT1_EN("FALSE")) pll14 (
        .CLKIN(reference), .LOCK(lock2), .CLKOUT0(fast14), .CLKOUT1(),
        .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUT(),
        .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0), .SSCPOL(1'b0), .SSCON(1'b0),
        .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0), .FBDSEL(6'd0), .IDSEL(6'd0),
        .MDSEL(7'd0), .MDSEL_FRAC(3'd0), .ODSEL0(7'd0), .ODSEL0_FRAC(3'd0),
        .ODSEL1(7'd0), .ODSEL2(7'd0), .ODSEL3(7'd0), .ODSEL4(7'd0), .ODSEL5(7'd0),
        .ODSEL6(7'd0), .DT0(4'd0), .DT1(4'd0), .DT2(4'd0), .DT3(4'd0),
        .ICPSEL(6'd0), .LPFRES(3'd0), .LPFCAP(2'd0),
        .ENCLK0(run), .ENCLK1(1'b1), .ENCLK2(1'b1), .ENCLK3(1'b1),
        .ENCLK4(1'b1), .ENCLK5(1'b1), .ENCLK6(1'b1));
    CLKDIV #(.DIV_MODE("7")) divider14 (.CLKOUT(word14), .HCLKIN(fast14),
        .RESETN(locked), .CALIB(1'b0));
endmodule
