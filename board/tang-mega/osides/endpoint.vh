    wire tl_rx_wait, count_clk, fast, qp, n, qn, fast14, word14, locked;
    assign tl_int_msinum = 5'd0;
    reg [1:0] link_sync = 0;
    always @(posedge tlp_clk)
        link_sync <= {link_sync[0], pcie_linkup_r};

    dock_clock clocks (
        .clk(tlp_clk), .reference(sys_clk_p), .clk_f(count_clk),
        .fast(fast), .qp(qp), .n(n), .qn(qn), .fast14(fast14), .word14(word14), .locked(locked));
    wire [1:0] mode;
    wire drive, sense;
    ts_skew_div skew_source (.ring_clk(serdes_refclk), .run(mode[0]), .fixed_div(mode[1]),
        .burst(1'b0), .ethernet(1'b0), .power(), .level(drive), .sample());
    IOBUF skew_io (.IO(skew_pad), .I(drive), .O(sense), .OEN(1'b0));
    wire [10:0] lanes = {sense,osc,pps};
    wire [63:0] count, tick [11];
    wire [10:0] hit, falling;
    wire [5:0] bin [11];
    wire [41:0] raw14, data14;
    wire valid14;
    word_transfer transfer (.word14(word14), .clk_f(count_clk), .locked(locked),
        .data(raw14), .result(data14), .valid(valid14));
    for (genvar k=0; k<11; k++) begin: ch
        if (k >= 8) begin: reference_input
            reference_input_lane sampler (.fast14(fast14), .word14(word14), .locked(locked),
                .pin(lanes[k]), .q(raw14[(k-8)*14+:14]), .samples(data14[(k-8)*14+:14]),
                .clk_f(count_clk), .valid14(valid14), .cnt_f(count), .hit(hit[k]),
                .falling(falling[k]), .tick(tick[k]), .bin(bin[k]), .ambiguous());
        end else if (k == 0 || k == 1 || k == 5 || k == 6) begin: fine
            fine_input sampler (.fast(fast), .qp(qp), .n(n), .qn(qn), .clk_f(count_clk),
                .locked(locked), .pin(lanes[k]), .cnt_f(count), .hit(hit[k]),
                .falling(falling[k]), .tick(tick[k]), .bin(bin[k]), .ambiguous());
        end else begin: standard
            standard_input sampler (.fast(fast), .clk_f(count_clk), .locked(locked),
                .pin(lanes[k]), .cnt_f(count), .hit(hit[k]), .falling(falling[k]),
                .tick(tick[k]), .bin(bin[k]), .ambiguous());
        end
    end
    dock_endpoint #(.NCH(11), .BINS(64), .PRESCALE(32'h300), .HAS_SKEW(1), .IMAGE(128'h@BUILD_ID@)) endpoint (
        .clk(tlp_clk), .rst(tlp_rst || !link_sync[1]), .busdev(tl_cfg_busdev),
        .clk_f(count_clk), .locked(locked),
        .tin(11'b0), .hit(hit), .falling(falling), .tick(tick), .bin(bin),
        .cnt_f(count), .sample_data(), .cal_in(1'b0), .cal_run(), .skew_mode(mode), .pout(pout),
        .rx_sop(tl_rx_sop), .rx_eop(tl_rx_eop), .rx_valid(tl_rx_valid),
        .rx_data(tl_rx_data), .rx_err(nc_rx_err), .bar(tl_bardec), .rx_wait(tl_rx_wait),
        .tx_sop(tl_tx_sop), .tx_eop(tl_tx_eop), .tx_valid(tl_tx_valid),
        .tx_data(tl_tx_data), .tx_wait(tl_tx_wait),
        .int_req(tl_int_req), .int_status(tl_int_status), .int_ack(tl_int_ack));
