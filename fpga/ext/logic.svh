// The timestamper's declarations and logic, in the base's hook (ext/logic.svh of
// de25-nano-debian's fpga/). It drives the three signals the hook must drive: the interrupt
// lines, and the timestamp hubs' counter input.

// Fabric to HPS interrupts (GIC SPI 49 + bit), all level: bit 0 the timestamper's
// (high while its FIFO holds events), bits 1-3 the soft UARTs uart1-3 (SPI 50-52); the rest
// tied off.
wire         ts_irq, uart1_irq, uart2_irq, uart3_irq;
assign fpga2hps_interrupts = {28'b0, uart3_irq, uart2_irq, uart1_irq, ts_irq};

wire         ts_clk, ts_clk90, ts_sclk0, ts_sclk90, ts_pll_locked;
wire         ts_ref, ts_pll_rst, ts_mac_ref, ts_mac_pll_rst, ts_mac_clk, ts_mac_locked;
wire [2:0]   ts_clk_sel, ts_clk_cur, ts_mac_src;
wire         ts_clk_req, ts_clk_done, ts_clk_fail, ts_clk_lost, ts_mac_chosen;
wire         ts_ref_valid, ts_mac_lost, ts_mac_dead;
wire [3:0]   ts_ref_ok;
wire [7:0]   ts_csr_address;
wire         ts_csr_read, ts_csr_write, ts_csr_readdatavalid, ts_csr_waitrequest;
wire [31:0]  ts_csr_writedata, ts_csr_readdata;
wire [3:0]   ts_csr_byteenable;
wire [63:0]  ts_cnt;

// The SMTG hubs' fabric counter input: the timestamper's counter and its clock. (The base routes
// EMAC1 to the FPGA, which is what makes the SoC offer this input, and ties EMAC1 off.)
assign hub_cnt_clk = ts_clk;
assign hub_cnt     = ts_cnt;

// The PTP reference clock input from the FPGA (de25-nano-debian 0.3's hook): 400 MHz from the
// MAC's PLL, whose reference tsclk chooses once after the reset (a timing board's TCXO if one
// runs, JP1's first; else the board's 50 MHz). The overlay sets altr,f2h_ptp_ref_clk on gmac0,
// asking for eth0's PHC to count it.
assign emac_ptp_ref_clk = ts_mac_clk;

// Clock control, on the board's 50 MHz: the 10 MHz references of the two PLLs. References:
// 0 the 50 MHz divided by 5; 1 JP1 pin 1 (SMA); 2 JP1 pin 3 (TCXO); 3 JP2 pin 1 (SMA); 4 JP2
// pin 3 (TCXO). The MAC takes JP1's TCXO, else JP2's, else 0. Held in reset by the base's
// system reset, which is low until the device has entered user mode.
tsclk #(.NREF(4), .MAC_PREF(32'h0000_0402)) u_tsclk (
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
    .ts_lost     (ts_clk_lost),
    .mac_ref     (ts_mac_ref),
    .mac_pll_rst (ts_mac_pll_rst),
    .mac_locked  (ts_mac_locked),
    .mac_src     (ts_mac_src),
    .mac_chosen  (ts_mac_chosen),
    .mac_lost    (ts_mac_lost),
    .mac_dead    (ts_mac_dead)
);

    // Timestamper. Channels 0-7 on JP1 (channel 0: the GNSS PPS on pin 14, which also
    // goes to the MAC's timestamp input), 8-15 on JP2, in pin order; channel 16 is internal:
    // the MAC's PPS output, on its way to JP1 pin 6. Channels 17-20: the 10 MHz references 1-4
    // (JP1 pins 1, 3, JP2 pins 1, 3), each with a divider (timestamps every Nth edge).
    // Four-phase capture: timestamps in quarter periods of the 400 MHz counter clock (FREQ
    // 1.6 GHz).
    assign jp1_gnd = '0;
    assign jp2_gnd = '0;
    ts #(.NCH(21), .FREQ_HZ(1_600_000_000), .INTERNAL(32'h0001_0000),
         .CAP_B(32'h0018_ff00),           // JP2's channels sampled apart: placement regions in assignments.qsf
         .NREF(4), .REF_INFO(32'h9453_9251), // references 1-4: channels 17-20; SMA, TCXO, SMA, TCXO
         .PRESCALE(32'h001e_0000)) u_ts (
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
        .clk_f             (ts_clk),
        .clk_f90           (ts_clk90),
        .clk_a0            (ts_sclk0),
        .clk_a90           (ts_sclk90),
        .pll_locked        (ts_pll_locked),
        .tin               ({jp2_3_10m, jp2_1_10m, jp1_3_10m, jp1_1_10m,
                             jp1_6_ptp_pps, jp2_ts, jp1_ts, jp1_14_ptp_trig}),
        .cnt_out           (ts_cnt),
        .irq               (ts_irq),
        .clk_sel           (ts_clk_sel),
        .clk_req           (ts_clk_req),
        .clk_done          (ts_clk_done),
        .clk_cur           (ts_clk_cur),
        .clk_fail          (ts_clk_fail),
        .clk_lost          (ts_clk_lost),
        .ref_ok            ({3'd0, ts_ref_ok}),
        .ref_valid         (ts_ref_valid),
        .mac_src           (ts_mac_src),
        .mac_chosen        (ts_mac_chosen),
        .mac_locked        (ts_mac_locked),
        .mac_lost          (ts_mac_lost),
        .mac_dead          (ts_mac_dead)
    );
