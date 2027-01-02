    wire tl_rx_wait, count_clk, fast, locked;
    assign tl_int_msinum = 5'd0;
    reg [1:0] link_sync = 0;
    always @(posedge tlp_clk)
        link_sync <= {link_sync[0], pcie_linkup_r};

    dock_clock clocks (
        .clk(tlp_clk), .reference(sys_clk_p), .clk_f(count_clk),
        .fast(fast), .locked(locked));
    wire [63:0] count, tick [8];
    wire [7:0] hit, falling;
    wire [3:0] bin [8];
    for (genvar k=0; k<8; k++) begin: ch
        ts_ides14 sampler (.fast(fast), .clk_f(count_clk), .locked(locked),
            .pin(pps[k]), .cnt_f(count), .hit(hit[k]), .falling(falling[k]),
            .tick(tick[k]), .bin(bin[k]), .ambiguous());
    end
    dock_endpoint #(.IMAGE(128'h@BUILD_ID@)) endpoint (
        .clk(tlp_clk), .rst(tlp_rst || !link_sync[1]), .busdev(tl_cfg_busdev),
        .clk_f(count_clk), .locked(locked),
        .tin(8'b0), .hit(hit), .falling(falling), .tick(tick), .bin(bin),
        .cnt_f(count), .sample_data(), .cal_in(1'b0), .cal_run(), .skew_mode(), .pout(pout),
        .rx_sop(tl_rx_sop), .rx_eop(tl_rx_eop), .rx_valid(tl_rx_valid),
        .rx_data(tl_rx_data), .rx_err(nc_rx_err), .bar(tl_bardec), .rx_wait(tl_rx_wait),
        .tx_sop(tl_tx_sop), .tx_eop(tl_tx_eop), .tx_valid(tl_tx_valid),
        .tx_data(tl_tx_data), .tx_wait(tl_tx_wait),
        .int_req(tl_int_req), .int_status(tl_int_status), .int_ack(tl_int_ack));
