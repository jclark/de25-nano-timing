// GW5AST CLKDIV/7, CALIB tied low. See Micro/IdesAlign.lean.
module ts_ides14 (
    input wire fast, clk_f, locked, pin,
    input wire [63:0] cnt_f,
    output wire hit, falling, ambiguous,
    output wire [63:0] tick,
    output wire [3:0] bin
);
    wire [13:0] q;
    IDES14 cell_in (.D(pin), .FCLK(fast), .PCLK(clk_f), .RESET(!locked), .CALIB(1'b0),
        .Q0(q[0]), .Q1(q[1]), .Q2(q[2]), .Q3(q[3]), .Q4(q[4]), .Q5(q[5]),
        .Q6(q[6]), .Q7(q[7]), .Q8(q[8]), .Q9(q[9]), .Q10(q[10]), .Q11(q[11]),
        .Q12(q[12]), .Q13(q[13]));
    wire valid, decoded_hit, decoded_ambiguous;
    wire [13:0] samples;
    wire [63:0] tag;
    ts_ides_align align (.clk_f, .locked, .q, .cnt_f, .decoded_hit,
        .decoded_ambiguous, .valid, .hit, .ambiguous, .samples, .tag);
    ts_serdes_decode #(.BINS(14)) decode (
        .clk(clk_f), .valid, .samples, .tick(tag), .hit(decoded_hit),
        .ambiguous(decoded_ambiguous), .falling, .bin, .event_tick(tick));
endmodule
