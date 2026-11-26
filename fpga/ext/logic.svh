// The time interval counter's declarations and logic, in the base's hook (ext/logic.svh of
// de25-nano-debian's fpga/). It drives the three signals the hook must drive: the interrupt
// lines, and the timestamp hubs' counter input.

// Fabric to HPS interrupts (GIC SPI 49 + bit), all level: bit 0 the time interval counter's
// (high while its FIFO holds events), bits 1-3 the soft UARTs uart1-3 (SPI 50-52); the rest
// tied off.
wire         tic_irq, uart1_irq, uart2_irq, uart3_irq;
assign fpga2hps_interrupts = {28'b0, uart3_irq, uart2_irq, uart1_irq, tic_irq};

wire         tic_clk, tic_clk90, tic_sclk0, tic_sclk90, tic_pll_locked;
wire [7:0]   tic_csr_address;
wire         tic_csr_read, tic_csr_write, tic_csr_readdatavalid, tic_csr_waitrequest;
wire [31:0]  tic_csr_writedata, tic_csr_readdata;
wire [3:0]   tic_csr_byteenable;
wire [63:0]  tic_cnt;

// The SMTG hubs' fabric counter input: the TIC's counter and its clock. (The base routes
// EMAC1 to the FPGA, which is what makes the SoC offer this input, and ties EMAC1 off.)
assign hub_cnt_clk = tic_clk;
assign hub_cnt     = tic_cnt;

// The PTP reference clock input from the FPGA (de25-nano-debian 0.3's hook): a running clock.
// The overlay does not set altr,f2h_ptp_ref_clk, so ptp0 keeps its internal clock.
assign emac_ptp_ref_clk = sys_clk_100;

    // Time interval counter. Channels 0-7 on JP1 (channel 0: the GNSS PPS on pin 14, which also
    // goes to the MAC's timestamp input), 8-15 on JP2, in pin order; channel 16 is internal:
    // the MAC's PPS output, on its way to JP1 pin 6. Four-phase capture: timestamps in quarter
    // periods of the 400 MHz counter clock (FREQ 1.6 GHz).
    assign jp1_gnd = '0;
    assign jp2_gnd = '0;
    tic #(.NCH(17), .FREQ_HZ(1_600_000_000), .INTERNAL(32'h0001_0000),
         .CAP_B(32'h0000_ff00)) u_tic (   // JP2's channels sampled apart: placement regions in assignments.qsf
        .clk_s             (sys_clk_100),
        .rst_s_n           (sys_clk_100_reset_n),
        .avs_address       (tic_csr_address),
        .avs_read          (tic_csr_read),
        .avs_write         (tic_csr_write),
        .avs_writedata     (tic_csr_writedata),
        .avs_byteenable    (tic_csr_byteenable),
        .avs_readdata      (tic_csr_readdata),
        .avs_readdatavalid (tic_csr_readdatavalid),
        .avs_waitrequest   (tic_csr_waitrequest),
        .clk_f             (tic_clk),
        .clk_f90           (tic_clk90),
        .clk_a0            (tic_sclk0),
        .clk_a90           (tic_sclk90),
        .pll_locked        (tic_pll_locked),
        .tin               ({jp1_6_ptp_pps, jp2_tic, jp1_tic, jp1_14_ptp_trig}),
        .cnt_out           (tic_cnt),
        .irq               (tic_irq)
    );
