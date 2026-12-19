// AXI4-Lite to a single register port. Based on de25-nano-debian's
// HDLCD adapter. Keep the local name until the base supports stalls.
// Independent AW and W slots. A complete write wins unless a read
// already owns the port. All three endpoints share synchronous reset.
module ts_axi_lite_regs #(parameter int ADDR_WIDTH = 8) (
    input  logic clk, reset_n,
    input  logic [ADDR_WIDTH-1:0] s_axi_awaddr,
    input  logic s_axi_awvalid,
    output logic s_axi_awready,
    input  logic [31:0] s_axi_wdata,
    input  logic [3:0] s_axi_wstrb,
    input  logic s_axi_wvalid,
    output logic s_axi_wready,
    output logic [1:0] s_axi_bresp,
    output logic s_axi_bvalid,
    input  logic s_axi_bready,
    input  logic [ADDR_WIDTH-1:0] s_axi_araddr,
    input  logic s_axi_arvalid,
    output logic s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0] s_axi_rresp,
    output logic s_axi_rvalid,
    input  logic s_axi_rready,

    output logic [ADDR_WIDTH-1:0] address,
    output logic read, write,
    output logic [3:0] byteenable,
    output logic [31:0] writedata,
    input  logic [31:0] readdata,
    input  logic readdatavalid, waitrequest
);
    logic [ADDR_WIDTH-1:0] awaddr, araddr;
    logic have_aw, have_w, have_ar, held, reading;
    assign s_axi_awready = reset_n && !have_aw && !s_axi_bvalid;
    assign s_axi_wready  = reset_n && !have_w  && !s_axi_bvalid;
    assign s_axi_arready = reset_n && !have_ar && !reading && !s_axi_rvalid;
    assign s_axi_bresp = 0;
    assign s_axi_rresp = 0;

    wire select_write = have_aw && have_w && !held;
    assign address = select_write ? awaddr : araddr;
    assign write = reset_n && select_write;
    assign read = reset_n && have_ar && !select_write;
    wire store = write && !waitrequest;
    wire load = read && !waitrequest;
    wire reply = reading && readdatavalid;

    always_ff @(posedge clk) begin
        if (s_axi_awvalid && s_axi_awready) awaddr <= s_axi_awaddr;
        if (s_axi_wvalid && s_axi_wready) begin
            writedata <= s_axi_wdata;
            byteenable <= s_axi_wstrb;
        end
        if (s_axi_arvalid && s_axi_arready) araddr <= s_axi_araddr;
        if (reply) s_axi_rdata <= readdata;

        if (!reset_n) begin
            have_aw <= 0;
            have_w <= 0;
            have_ar <= 0;
            held <= 0;
            reading <= 0;
            s_axi_bvalid <= 0;
            s_axi_rvalid <= 0;
        end else begin
            have_aw <= (s_axi_awvalid && s_axi_awready) || (have_aw && !store);
            have_w <= (s_axi_wvalid && s_axi_wready) || (have_w && !store);
            have_ar <= (s_axi_arvalid && s_axi_arready) || (have_ar && !load);
            held <= read && waitrequest;
            reading <= load || (reading && !readdatavalid);
            s_axi_bvalid <= store || (s_axi_bvalid && !s_axi_bready);
            s_axi_rvalid <= reply || (s_axi_rvalid && !s_axi_rready);
        end
    end
endmodule
