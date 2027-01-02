// Compile only. Reduction output is an observation point for placement.
// Do not load this design on a board.
`include "config.vh"
module probe(input wire clk50, input wire [`LANES-1:0] pin, output reg [`LANES-1:0] result);
    localparam [`LANES-1:0] fine = `FINE, half = `HALF, base = `BASE;
    wire locked, p, qp, n, qn, wordclk;
    PLL #(.FCLKIN("50"), .IDIV_SEL(1), .FBDIV_SEL(1), .MDIV_SEL(16),
          .LPF_CAP(2'b10), .CLKFB_SEL("INTERNAL"),
          .CLKOUT0_EN("TRUE"), .ODIV0_SEL(2),
          .CLKOUT1_EN("TRUE"), .ODIV1_SEL(2), .CLKOUT1_PE_FINE(4),
          .CLKOUT2_EN("TRUE"), .ODIV2_SEL(2), .CLKOUT2_PE_COARSE(1),
          .CLKOUT3_EN("TRUE"), .ODIV3_SEL(2), .CLKOUT3_PE_COARSE(1), .CLKOUT3_PE_FINE(4)
    ) pll (
        .CLKIN(clk50), .LOCK(locked), .CLKOUT0(p), .CLKOUT1(qp),
        .CLKOUT2(n), .CLKOUT3(qn), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUT(),
        .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0), .SSCPOL(1'b0), .SSCON(1'b0),
        .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0), .FBDSEL(6'd0), .IDSEL(6'd0),
        .MDSEL(7'd0), .MDSEL_FRAC(3'd0), .ODSEL0(7'd0), .ODSEL0_FRAC(3'd0),
        .ODSEL1(7'd0), .ODSEL2(7'd0), .ODSEL3(7'd0), .ODSEL4(7'd0), .ODSEL5(7'd0),
        .ODSEL6(7'd0), .DT0(4'd0), .DT1(4'd0), .DT2(4'd0), .DT3(4'd0),
        .ICPSEL(6'd0), .LPFRES(3'd0), .LPFCAP(2'd0),
        .ENCLK0(1'b1), .ENCLK1(1'b1), .ENCLK2(1'b1), .ENCLK3(1'b1),
        .ENCLK4(1'b1), .ENCLK5(1'b1), .ENCLK6(1'b1));
    CLKDIV #(.DIV_MODE("4")) divider (.CLKOUT(wordclk), .HCLKIN(p),
        .RESETN(locked), .CALIB(1'b0));
`ifdef BASE_CLOCK
    wire baseclk, fast, ready;
    dock_clock baseline (.reference(clk50), .clk(clk50), .clk_f(baseclk), .fast(fast), .locked(ready));
`endif
    for (genvar i=0; i<`LANES; i++) begin: capture
        if (fine[i]) begin: oversample
            wire [63:0] samples;
            lane sampler (.pin(pin[i]), .p(p), .qp(qp), .n(n), .qn(qn), .wordclk(wordclk),
                          .reset(!locked), .samples(samples));
            reg [63:0] captured;
            always @(posedge wordclk) begin
                captured <= samples;
                result[i] <= ^captured;
            end
        end else if (half[i]) begin: oversample32
            wire [31:0] samples;
            lane32 sampler (.pin(pin[i]), .p(p), .qp(qp), .n(n), .qn(qn), .wordclk(wordclk),
                            .reset(!locked), .samples(samples));
            reg [31:0] captured;
            always @(posedge wordclk) begin
                captured <= samples;
                result[i] <= ^captured;
            end
`ifdef BASE_CLOCK
        end else if (base[i]) begin: original
            wire [13:0] q;
            IDES14 sampler (.D(pin[i]), .FCLK(fast), .PCLK(baseclk), .RESET(!ready), .CALIB(1'b0),
                .Q0(q[0]), .Q1(q[1]), .Q2(q[2]), .Q3(q[3]), .Q4(q[4]), .Q5(q[5]),
                .Q6(q[6]), .Q7(q[7]), .Q8(q[8]), .Q9(q[9]), .Q10(q[10]), .Q11(q[11]),
                .Q12(q[12]), .Q13(q[13]));
            always @(posedge baseclk) result[i] <= ^q;
`endif
        end else begin: ordinary
            wire [7:0] q;
            IDES8 sampler (.D(pin[i]), .FCLK(p), .PCLK(wordclk), .RESET(!locked), .CALIB(1'b0),
                .Q0(q[0]), .Q1(q[1]), .Q2(q[2]), .Q3(q[3]), .Q4(q[4]), .Q5(q[5]),
                .Q6(q[6]), .Q7(q[7]));
            always @(posedge wordclk) result[i] <= ^q;
        end
    end
endmodule

module lane(input wire pin, p, qp, n, qn, wordclk, reset, output wire [63:0] samples);
    OSIDES64 #(.C_STATIC_DLY_0(0), .C_STATIC_DLY_1(12),
               .C_STATIC_DLY_2(25), .C_STATIC_DLY_3(37)) dut (
        .D(pin), .Q(samples), .RESET(reset), .PCLK(wordclk),
        .FCLKP(p), .FCLKQP(qp), .FCLKN(n), .FCLKQN(qn),
        .SDTAP0(1'b0), .VALUE0(1'b0), .DLYSTEP0(8'd0), .DF0(),
        .SDTAP1(1'b0), .VALUE1(1'b0), .DLYSTEP1(8'd0), .DF1(),
        .SDTAP2(1'b0), .VALUE2(1'b0), .DLYSTEP2(8'd0), .DF2(),
        .SDTAP3(1'b0), .VALUE3(1'b0), .DLYSTEP3(8'd0), .DF3());
endmodule

module lane32(input wire pin, p, qp, n, qn, wordclk, reset, output wire [31:0] samples);
    OSIDES32 #(.C_STATIC_DLY_0(0), .C_STATIC_DLY_1(25)) dut (
        .D(pin), .Q(samples), .RESET(reset), .PCLK(wordclk),
        .FCLKP(p), .FCLKQP(qp), .FCLKN(n), .FCLKQN(qn),
        .SDTAP0(1'b0), .VALUE0(1'b0), .DLYSTEP0(8'd0), .DF0(),
        .SDTAP1(1'b0), .VALUE1(1'b0), .DLYSTEP1(8'd0), .DF1());
endmodule
