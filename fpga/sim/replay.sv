// Test adapter for the held data ports. Inject up to one accepted
// record per cycle. The exposed head is used only for fault injection.
module replay (
    input logic clk, reset, pop, put, channel, falling,
    input logic [1:0] bin,
    input logic [63:0] tick,
    output logic [31:0] header, next_hi,
    output logic [63:0] latch,
    output logic [3:0] level
);
    wire [1:0] ack;
    wire [1:0] req = ack ^ (put ? (2'b01 << channel) : 2'b00);
    wire [65:0] data [2];
    wire [3:0] miss [2];
    for (genvar i = 0; i < 2; i++) begin
        assign data[i] = {bin, tick};
        assign miss[i] = 0;
    end
    ts_fifo #(.NCH(2), .FIFO_AW(3)) fifo (
        .clk_s(clk), .rst_s_n(!reset), .clear(1'b0), .clk_busy(1'b0),
        .resync(1'b0), .rd_evt(pop), .req_s(req), .edg_f({2{falling}}),
        .ts_f(data), .miss, .ack_s(ack), .level, .empty(), .missed(),
        .evt(header), .evt_ts(latch));
    assign next_hi = fifo.head[63:32];
endmodule
