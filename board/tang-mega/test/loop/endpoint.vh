    wire tl_rx_wait, wordclk, locked;
    wire [63:0] samples;
    assign tl_int_msinum = 5'd0;
    reg [1:0] link_sync = 0;
    always @(posedge tlp_clk)
        link_sync <= {link_sync[0], pcie_linkup_r};

    measurement capture (.clk50(sys_clk_p), .clk(tlp_clk), .pin(return_in),
        .wordclk(wordclk), .locked(locked), .samples(samples));
    dock_endpoint #(.IMAGE(128'h@BUILD_ID@)) endpoint (
        .clk(tlp_clk), .rst(tlp_rst || !link_sync[1]), .busdev(tl_cfg_busdev),
        .wordclk(wordclk), .locked(locked), .samples(samples),
        .ref10(ref10), .feedback(feedback), .pulse(pout), .send(send),
        .rx_sop(tl_rx_sop), .rx_eop(tl_rx_eop), .rx_valid(tl_rx_valid),
        .rx_data(tl_rx_data), .rx_err(nc_rx_err), .bar(tl_bardec), .rx_wait(tl_rx_wait),
        .tx_sop(tl_tx_sop), .tx_eop(tl_tx_eop), .tx_valid(tl_tx_valid),
        .tx_data(tl_tx_data), .tx_wait(tl_tx_wait),
        .int_req(tl_int_req), .int_status(tl_int_status), .int_ack(tl_int_ack));
