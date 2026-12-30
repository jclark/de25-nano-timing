// Reset and DEFAULT select the ROM. The inactive RAM bank is private
// to the calculator until publication.
module ts_banks #(parameter int NCH = 2) (
    input logic clk_s, rst_s_n, publish, restore,
    input logic [4:0] channel,
    output logic [NCH-1:0] active, custom
);
    wire [NCH-1:0] mask = NCH'(1) << channel;
    always_ff @(posedge clk_s) begin
        if (publish) active <= active ^ mask;
        if (restore) custom <= custom & ~mask;
        else if (publish) custom <= custom | mask;
        if (!rst_s_n) begin
            active <= '0;
            custom <= '0;
        end
    end
endmodule
