// The timestamper's declarations and logic, in the base's hook (ext/logic.svh of
// de25-nano-debian's fpga/). Keep unused SPI inputs high on both versions
// of the hook. The HDLCD branch leaves the tie-offs to the extension.
`define EXT_USES_SPIM0
`define EXT_USES_SPIM1
assign spim0_miso = 1'b1;
assign spim1_miso = 1'b1;

// Fabric to HPS interrupts (GIC SPI 49 + bit), all level: bit 0 the timestamper's
// (high while its FIFO holds events or its periodic output's interrupt is pending), bits 1-3 the soft UARTs uart1-3 (SPI 50-52); the rest
// tied off here. The HDLCD base takes bit 31 outside this hook.
wire         ts_irq, uart1_irq, uart2_irq, uart3_irq;
assign fpga2hps_interrupts = {28'b0, uart3_irq, uart2_irq, uart1_irq, ts_irq};

wire         ts_clk, ts_pll_locked;
localparam int TS_BINS = 12;
wire [TS_BINS/2-1:0] ts_sclk;
wire         ts_ref, ts_pll_rst;
wire [2:0]   ts_clk_sel, ts_clk_cur;
wire         ts_clk_req, ts_clk_done, ts_clk_fail, ts_clk_lost;
wire         ts_ref_valid;
wire [3:0]   ts_ref_ok;
wire [7:0]   ts_csr_awaddr, ts_csr_araddr;
wire         ts_csr_awvalid, ts_csr_awready, ts_csr_wvalid, ts_csr_wready;
wire         ts_csr_bvalid, ts_csr_bready, ts_csr_arvalid, ts_csr_arready;
wire         ts_csr_rvalid, ts_csr_rready;
wire [31:0]  ts_csr_wdata, ts_csr_rdata;
wire [3:0]   ts_csr_wstrb;
wire [1:0]   ts_csr_bresp, ts_csr_rresp;
wire [7:0]   ts_csr_address;
wire         ts_csr_read, ts_csr_write, ts_csr_readdatavalid, ts_csr_waitrequest;
wire [31:0]  ts_csr_writedata, ts_csr_readdata;
wire [3:0]   ts_csr_byteenable;
wire [63:0]  ts_cnt;

// The system bus keeps running during a reference switch or a stopped counter.
ts_axi_lite_regs #(.ADDR_WIDTH(8)) u_ts_axi (
    .clk(sys_clk_100), .reset_n(sys_clk_100_reset_n),
    .s_axi_awaddr         (ts_csr_awaddr),
    .s_axi_awvalid        (ts_csr_awvalid),
    .s_axi_awready        (ts_csr_awready),
    .s_axi_wdata          (ts_csr_wdata),
    .s_axi_wstrb          (ts_csr_wstrb),
    .s_axi_wvalid         (ts_csr_wvalid),
    .s_axi_wready         (ts_csr_wready),
    .s_axi_bresp          (ts_csr_bresp),
    .s_axi_bvalid         (ts_csr_bvalid),
    .s_axi_bready         (ts_csr_bready),
    .s_axi_araddr         (ts_csr_araddr),
    .s_axi_arvalid        (ts_csr_arvalid),
    .s_axi_arready        (ts_csr_arready),
    .s_axi_rdata          (ts_csr_rdata),
    .s_axi_rresp          (ts_csr_rresp),
    .s_axi_rvalid         (ts_csr_rvalid),
    .s_axi_rready         (ts_csr_rready),
    .address(ts_csr_address), .read(ts_csr_read), .write(ts_csr_write),
    .writedata(ts_csr_writedata), .byteenable(ts_csr_byteenable),
    .readdata(ts_csr_readdata), .readdatavalid(ts_csr_readdatavalid),
    .waitrequest(ts_csr_waitrequest)
);

// The SMTG hubs' fabric counter input: the timestamper's counter and its clock. (The base routes
// EMAC1 to the FPGA, which is what makes the SoC offer this input, and ties EMAC1 off.)
assign hub_cnt_clk = ts_clk;
assign hub_cnt     = ts_cnt;

// Clock control, on the board's 50 MHz: the 10 MHz reference of the counter's PLL.
// References: 0 the 50 MHz divided by 5; 1 JP1 pin 1; 2 JP1 pin 3; 3 JP2 pin 1; 4 JP2 pin 3
// (the base's 10 MHz input ports; pin 1 is called an external input and pin 3 an oscillator
// input: REF_INFO below). Held in reset by the base's system reset, which is low until the device has entered
// user mode. (EMAC0's PTP clock from a header pin is the base's, not this design's.)
tsclk #(.NREF(4)) u_tsclk (
    .clk50       (ts_clk50),
    .rst_n       (sys_clk_100_reset_n),
    .ref_in      ({jp2_3_10m, jp2_1_10m, jp1_3_10m, jp1_1_10m}),
    .ref_ok      (ts_ref_ok),
    .ref_valid   (ts_ref_valid),
    .ts_ref      (ts_ref),
    .ts_pll_rst  (ts_pll_rst),
    .ts_locked   (ts_pll_locked),
    .ts_sel      (ts_clk_sel),
    .ts_req      (ts_clk_req),
    .ts_done     (ts_clk_done),
    .ts_cur      (ts_clk_cur),
    .ts_fail     (ts_clk_fail),
    .ts_lost     (ts_clk_lost)
);

    // Timestamper. Channels 0-7 on JP1 (channel 0: the GNSS PPS on pin 14, which also
    // goes to the MAC's timestamp input), 8-15 on JP2, in pin order. Channels 16-19: the 10 MHz
    // references 1-4 (JP1 pins 1, 3, JP2 pins 1, 3), each with a divider (timestamps every Nth
    // edge). Channel 20 is internal: the MAC's PPS output, on its way to JP1 pin 6, or
    // the divided ring on JP2 pin 40 during skew calibration. The
    // timestamper's own periodic output goes to JP2 pin 6; it is not a channel.
    // Twelve bins per tick of the 400 MHz counter: both edges of six sampler clocks.
    assign jp1_gnd = '0;
    assign jp2_gnd = '0;
    localparam int TS_NCH = 21;
    wire [TS_NCH-1:0] ts_sample, ts_hit, ts_falling;
    wire [63:0] ts_tick [TS_NCH], ts_cnt_f;
    wire [$clog2(TS_BINS)-1:0] ts_bin [TS_NCH];
    wire ts_cal_run, ts_cal_in;
    wire [1:0] ts_skew_mode;
    wire ts_ring_on, ts_internal;
    ts_ring_agilex5 u_ts_ring (.run(ts_ring_on), .out(ts_cal_in));
    ts_skew_div u_ts_skew_div (
        .ring_clk(ts_cal_in), .run(ts_skew_mode[0]), .fixed_div(ts_skew_mode[1]),
        .burst(ts_cal_run), .ethernet(jp1_6_ptp_pps),
        .power(ts_ring_on), .level(jp2_40_skew), .sample(ts_internal));

    ts_multiphase #(.NCH(TS_NCH), .PHASES(TS_BINS), .CAP_B(32'h000c_ff00), .CAP_C(32'h0010_0000)) u_sampler (
        .clk_f(ts_clk), .clk_f90(ts_sclk[TS_BINS/4]), .clk_s(ts_sclk),
        .sample_in(ts_sample), .cnt_f(ts_cnt_f), .hit(ts_hit), .falling(ts_falling),
        .tick(ts_tick), .bin(ts_bin));

    ts #(.NCH(TS_NCH), .BINS(TS_BINS), .FREQ_HZ(400_000_000), .INTERNAL(32'h0010_0000),
         .NREF(4), .REF_INFO(32'h9352_9150), // references 1-4: channels 16-19; external, oscillator, external, oscillator
         .PRESCALE(32'h000f_0000), .HAS_PEROUT(1'b1), .HAS_SKEW(1'b1)) u_ts (
        .clk_s             (sys_clk_100),
        .rst_s_n           (sys_clk_100_reset_n),
        .avs_address       (ts_csr_address),
        .avs_read          (ts_csr_read),
        .avs_write         (ts_csr_write),
        .avs_writedata     (ts_csr_writedata),
        .avs_byteenable    (ts_csr_byteenable),
        .avs_readdata      (ts_csr_readdata),
        .avs_readdatavalid (ts_csr_readdatavalid),
        .avs_waitrequest   (ts_csr_waitrequest),
        .skew_mode         (ts_skew_mode),
        .cal_run           (ts_cal_run),
        .cal_in            (ts_cal_in),
        .clk_f             (ts_clk),
        .cnt_f             (ts_cnt_f),
        .sample_data       (ts_sample),
        .hit               (ts_hit),
        .falling           (ts_falling),
        .tick              (ts_tick),
        .bin               (ts_bin),
        .pll_locked        (ts_pll_locked),
        .tin               ({ts_internal,
                             jp2_3_10m, jp2_1_10m, jp1_3_10m, jp1_1_10m,
                             jp2_ts, jp1_ts, jp1_14_ptp_trig}),
        .cnt_out           (ts_cnt),
        .pout              (jp2_6_pps),
        .irq               (ts_irq),
        .clk_sel           (ts_clk_sel),
        .clk_req           (ts_clk_req),
        .clk_done          (ts_clk_done),
        .clk_cur           (ts_clk_cur),
        .clk_fail          (ts_clk_fail),
        .clk_lost          (ts_clk_lost),
        .ref_ok            ({3'd0, ts_ref_ok}),
        .ref_valid         (ts_ref_valid)
    );
