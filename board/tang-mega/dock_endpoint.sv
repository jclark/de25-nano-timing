// The register clock is independent of the sampler. The clock source,
// calibration path and lane wiring belong to the board integration.
module dock_endpoint #(
    parameter logic [127:0] IMAGE = 0,
    parameter int NCH = 8,
    parameter int BINS = 14,
    parameter logic [31:0] PRESCALE = 0,
    parameter bit HAS_SKEW = 0, AUTO_CAL = 0
) (
    input wire clk, rst, clk_f, locked,
    input wire [NCH-1:0] tin, hit, falling,
    input wire [63:0] tick [NCH],
    input wire [$clog2(BINS)-1:0] bin [NCH],
    output wire [63:0] cnt_f,
    output wire [NCH-1:0] sample_data,
    input wire cal_in,
    output wire cal_run,
    output wire [1:0] skew_mode,
    output wire pout,
    input wire [12:0] busdev,
    input wire rx_sop, rx_eop,
    input wire [7:0] rx_valid, rx_err,
    input wire [255:0] rx_data,
    input wire [5:0] bar,
    output wire rx_wait, tx_sop, tx_eop,
    output wire [7:0] tx_valid,
    output wire [255:0] tx_data,
    input wire tx_wait, int_ack,
    output wire int_req, int_status
);
    wire [127:0] packet;
    wire pending, ready;
    ts_pcie_rx receive_word (
        .clk, .reset(rst), .ready, .sop(rx_sop), .eop(rx_eop),
        .lanes(rx_valid), .err(rx_err), .bar, .rx(rx_data),
        .blocked(rx_wait), .valid(pending), .packet);

    wire first, last, valid;
    wire [127:0] data;
    wire [31:0] be;
    assign tx_sop = !rst && valid && first;
    assign tx_eop = !rst && valid && last;
    assign tx_valid = !rst && valid ? {|be[3:0],|be[7:4],|be[11:8],|be[15:12],4'b0} : 0;
    assign tx_data = {data[31:0],data[63:32],data[95:64],data[127:96],128'b0};
    wire awv, awr, wv, wr, bv, br, arv, arr, rv, rr;
    wire [31:0] aw, ar, wd, rd;
    wire [3:0] strb;
    wire [1:0] bresp, rresp;
    litepcie_bridge bridge (
        .sys_clk(clk), .sys_rst(rst), .busdev,
        .rx_valid(pending), .rx_ready(ready), .rx_data(packet),
        .tx_valid(valid), .tx_ready(!tx_wait), .tx_first(first), .tx_last(last),
        .tx_be(be), .tx_data(data),
        .aw_valid(awv), .aw_ready(awr), .aw_addr(aw),
        .w_valid(wv), .w_ready(wr), .w_data(wd), .w_strb(strb),
        .b_valid(bv), .b_ready(br), .b_resp(bresp),
        .ar_valid(arv), .ar_ready(arr), .ar_addr(ar),
        .r_valid(rv), .r_ready(rr), .r_data(rd), .r_resp(rresp));

    wire [9:0] addr;
    wire [31:0] value, result;
    wire [3:0] bytes;
    wire read, write, reply, stall, irq, armed;
    wire core_read, core_write, msi_write, core_reply;
    wire [31:0] core_data;
    ts_axi_lite_regs #(.ADDR_WIDTH(10)) bus (
        .clk, .reset_n(!rst),
        .s_axi_awvalid(awv), .s_axi_awready(awr), .s_axi_awaddr(aw[9:0]),
        .s_axi_wvalid(wv), .s_axi_wready(wr), .s_axi_wdata(wd), .s_axi_wstrb(strb),
        .s_axi_bvalid(bv), .s_axi_bready(br), .s_axi_bresp(bresp),
        .s_axi_arvalid(arv), .s_axi_arready(arr), .s_axi_araddr(ar[9:0]),
        .s_axi_rvalid(rv), .s_axi_rready(rr), .s_axi_rdata(rd), .s_axi_rresp(rresp),
        .address(addr), .read, .write, .writedata(value), .byteenable(bytes),
        .readdata(result), .readdatavalid(reply), .waitrequest(stall));

    ts_pcie_regs pages (
        .clk, .reset(rst), .rd(read), .wr(write), .stall, .armed, .busy(int_status),
        .image(IMAGE), .reply(core_reply), .addr, .bytes, .data(core_data),
        .core_read, .core_write, .msi_write, .valid(reply), .result);
    ts_msi notify (.clk, .reset(rst), .wr(msi_write),
        .arm(value[0]), .irq, .ack(int_ack), .armed, .busy(int_status), .req(int_req));

    // Only images with a skew source have an internal channel.
    ts #(.NCH(NCH), .BINS(BINS), .PRESCALE(PRESCALE), .FREQ_HZ(100000000), .INTERNAL(HAS_SKEW ? 32'd1 << (NCH-1) : 0),
         .HAS_PEROUT(1'b1), .HAS_SKEW(HAS_SKEW), .AUTO_CAL(AUTO_CAL)) core (
        .clk_s(clk), .rst_s_n(!rst), .clk_f, .cnt_f, .hit, .falling, .tick, .bin,
        .tin, .sample_data, .pout, .irq, .pll_locked(locked),
        .avs_address(addr[7:0]), .avs_read(core_read), .avs_write(core_write),
        .avs_writedata(value), .avs_byteenable(bytes),
        .avs_readdata(core_data), .avs_readdatavalid(core_reply), .avs_waitrequest(stall),
        .cal_run, .cal_in, .skew_mode, .cnt_out(), .clk_sel(), .clk_req(),
        .clk_done(1'b0), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b1));
endmodule
