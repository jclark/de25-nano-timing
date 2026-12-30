// One quotient bit per system clock, most significant first.
module ts_divide (
    input logic clk_s, rst_s_n, start,
    input logic [63:0] numerator,
    input logic [41:0] denominator,
    output logic busy,
    output logic [63:0] bits
);
    logic [41:0] rem, divisor;
    logic [6:0] remaining;
    wire [42:0] trial = {rem, bits[63]};
    wire digit = trial >= {1'b0, divisor};
    assign busy = remaining != 0;
    always_ff @(posedge clk_s) begin
        bits <= start ? numerator : busy ? {bits[62:0], digit} : bits;
        rem <= start ? 0 : busy ? trial[41:0] - (digit ? divisor : 42'd0) : rem;
        if (start) divisor <= denominator;
        remaining <= !rst_s_n ? 0 : start ? 64 : busy ? remaining - 1'b1 : 0;
    end
endmodule
