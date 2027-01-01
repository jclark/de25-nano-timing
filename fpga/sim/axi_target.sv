// Production channel count and register port, with synthetic channel 0
// hits at the sampler boundary. Keep the system clock running throughout.
module axi_target (
    input logic clk, reset_n, clk_f, hit,
    input logic [63:0] stamp,
    output logic irq, pout,
    input logic [7:0] s_axi_awaddr, s_axi_araddr,
    input logic [31:0] s_axi_wdata,
    input logic [3:0] s_axi_wstrb,
    input logic s_axi_awvalid, s_axi_wvalid, s_axi_arvalid, s_axi_bready, s_axi_rready,
    output logic s_axi_awready, s_axi_wready, s_axi_arready, s_axi_bvalid, s_axi_rvalid,
    output logic [1:0] s_axi_bresp, s_axi_rresp,
    output logic [31:0] s_axi_rdata
);
    wire [7:0] address;
    wire read, write, waitrequest, readdatavalid;
    wire [31:0] writedata, readdata;
    wire [3:0] byteenable;
    wire [63:0] tick [21];
    wire [1:0] bin [21];
    for (genvar k = 0; k < 21; k++) begin
        assign tick[k] = stamp;
        assign bin[k] = stamp[1:0];
    end
    ts_axi_lite_regs adapter (.*);
    ts #(.NCH(21), .HAS_PEROUT(1), .NREF(4), .PRESCALE('hf0000),
         .INTERNAL('h100000), .REF_INFO('h93529150)) core (
        .skew_mode(), .cal_run(), .cal_in(1'b0),
        .clk_s(clk), .rst_s_n(reset_n), .clk_f, .pll_locked(1'b1),
        .avs_address(address), .avs_read(read), .avs_write(write),
        .avs_writedata(writedata), .avs_byteenable(byteenable),
        .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest), .tick, .bin, .hit({20'd0,hit}),
        .falling('0), .tin('0), .clk_done('0), .clk_cur('0), .clk_fail('0),
        .clk_lost('0), .ref_ok('0), .ref_valid('0), .irq, .pout,
        .cnt_f(), .sample_data(), .cnt_out(), .clk_sel(), .clk_req());
endmodule
