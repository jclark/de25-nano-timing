// Test adapter for the held data ports. Inject up to one accepted
// record per cycle. The exposed head is used only for fault injection.
module replay (
    input logic clk, reset, pop, put, channel, falling,
    input logic [7:0] araddr,
    input logic arvalid, rready,
    output logic arready, rvalid, read,
    output logic [1:0] rresp,
    output logic [7:0] address,
    input logic [31:0] value,
    output logic [31:0] rdata,
    input logic [1:0] bin,
    input logic [63:0] tick,
    output logic [31:0] header, next_hi,
    output logic [63:0] latch,
    output logic [3:0] level
);
    // The host shim decodes the accepted address and supplies the word
    // sampled on the same edge as the FIFO pop, as in ts.
    logic valid;
    logic [31:0] result;
    always_ff @(posedge clk) begin
        valid <= !reset && read;
        result <= value;
    end
    ts_axi_lite_regs port (
        .clk, .reset_n(!reset),
        .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rready(rready), .s_axi_rdata(rdata), .s_axi_rvalid(rvalid), .s_axi_rresp(rresp),
        .s_axi_awaddr('0), .s_axi_awvalid('0), .s_axi_awready(), .s_axi_wdata('0),
        .s_axi_wstrb('0), .s_axi_wvalid('0), .s_axi_wready(), .s_axi_bready('0),
        .s_axi_bvalid(), .s_axi_bresp(), .address, .read, .write(), .byteenable(),
        .writedata(), .waitrequest('0), .readdatavalid(valid), .readdata(result));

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
