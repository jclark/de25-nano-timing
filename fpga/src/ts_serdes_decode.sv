// Bit 0 is earliest. Word T+1 supplies the far endpoint of bin BINS-1 of T.
// The wrapper must deassert valid during reset and whenever alignment is lost.
module ts_serdes_decode #(
    parameter int BINS = 14,
    localparam int W = $clog2(BINS)
) (
    input logic clk, valid,
    input logic [BINS-1:0] samples,
    input logic [63:0] tick,
    output logic hit, ambiguous, falling,
    output logic [W-1:0] bin,
    output logic [63:0] event_tick
);
    logic have = 0;
    logic [BINS-1:0] prev;
    logic [63:0] tag;
    wire [BINS-1:0] delta = prev ^ {samples[0], prev[BINS-1:1]};
    wire many = |(delta & (delta - 1'b1));
    logic [W-1:0] index;
    always_comb begin
        index = 0;
        for (int k=0; k<BINS; k++)
            if (delta[k]) index = index | W'(k);
    end
    always_ff @(posedge clk) begin
        have <= valid;
        prev <= samples;
        tag <= tick;
        hit <= valid && have && |delta && !many;
        ambiguous <= valid && have && many;
        falling <= prev[0];
        bin <= index;
        event_tick <= tag;
    end
endmodule
