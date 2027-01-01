// Based on HDLCD's token checks. Even a master that changes its
// payload while stalled can affect the port only at a handshake.
// No fairness assumptions. CORE covers use a small production ts.
module axi_fv #(parameter int WIDTH = 8) (
    input logic clk, reset_n, stall,
    input logic s_axi_awvalid, s_axi_wvalid, s_axi_arvalid, s_axi_bready, s_axi_rready,
    input logic [WIDTH-1:0] s_axi_awaddr, s_axi_araddr,
    input logic [31:0] s_axi_wdata, data,
    input logic [3:0] s_axi_wstrb
);
    wire s_axi_awready, s_axi_wready, s_axi_arready, s_axi_bvalid, s_axi_rvalid;
    wire [1:0] s_axi_bresp, s_axi_rresp;
    wire [31:0] s_axi_rdata, writedata;
    wire [3:0] byteenable;
    wire [WIDTH-1:0] address;
    wire read, write;
    logic readdatavalid, waitrequest;
    logic [31:0] readdata;
    ts_axi_lite_regs #(.ADDR_WIDTH(WIDTH)) dut (.*);

    wire aw = s_axi_awvalid && s_axi_awready;
    wire w = s_axi_wvalid && s_axi_wready;
    wire ar = s_axi_arvalid && s_axi_arready;
    wire store = write && !waitrequest;
    wire load = read && !waitrequest;
`ifdef CORE
    wire [63:0] tick [2] = '{64'd1, 64'd2};
    wire [1:0] bin [2] = '{2'd0, 2'd1};
    ts #(.NCH(2), .FIFO_AW(1)) core (
        .skew_mode(), .cal_run(), .cal_in(1'b0),
        .clk_s(clk), .clk_f(clk), .rst_s_n(reset_n), .pll_locked(1'b1),
        .avs_address(address), .avs_read(read), .avs_write(write),
        .avs_writedata(writedata), .avs_byteenable(byteenable),
        .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest), .tick, .bin, .hit(data[1:0]),
        .falling('0), .tin('0), .clk_done('0), .clk_cur('0), .clk_fail('0),
        .clk_lost('0), .ref_ok('0), .ref_valid('0));
`else
    assign waitrequest = stall;
    always_ff @(posedge clk) begin
        readdatavalid <= load;
        readdata <= data;
    end
`endif

    // Outstanding channel tokens, held from handshake to acceptance.
    logic past = 0, addr_due, data_due, read_due, b_due, r_due, locked;
    logic [WIDTH-1:0] wa, ra;
    logic [31:0] wd, rd;
    logic [3:0] lanes;
    always_ff @(posedge clk) begin
        past <= 1;
        if (!past) assume (!reset_n);
        if (!reset_n) begin
            addr_due <= 0;
            data_due <= 0;
            read_due <= 0;
            b_due <= 0;
            r_due <= 0;
            locked <= 0;
        end else begin
            addr_due <= (addr_due || aw) && !store;
            data_due <= (data_due || w) && !store;
            read_due <= (read_due || ar) && !load;
            b_due <= store || (b_due && !s_axi_bready);
            r_due <= readdatavalid || (r_due && !s_axi_rready);
            locked <= read && waitrequest;
            if (aw) wa <= s_axi_awaddr;
            if (w) begin wd <= s_axi_wdata; lanes <= s_axi_wstrb; end
            if (ar) ra <= s_axi_araddr;
            if (readdatavalid) rd <= readdata;
        end
        if (past) begin
            A_aw: assert (addr_due == dut.have_aw);
            A_w: assert (data_due == dut.have_w);
            A_ar: assert (read_due == dut.have_ar);
            A_wait: assert (readdatavalid == dut.reading);
            A_hold: assert (locked == dut.held && (!locked || read_due));
            if (addr_due) A_address: assert (dut.awaddr == wa);
            if (data_due) A_data: assert (writedata == wd && byteenable == lanes);
            if (read_due) A_target: assert (dut.araddr == ra);
            A_slots: assert (!(b_due && (addr_due || data_due)) &&
                             !(r_due && (read_due || readdatavalid)) &&
                             !(read_due && readdatavalid));

            P_aw: assert (s_axi_awready == (reset_n && !addr_due && !b_due));
            P_w: assert (s_axi_wready == (reset_n && !data_due && !b_due));
            P_ar: assert (s_axi_arready == (reset_n && !read_due && !readdatavalid && !r_due));
            P_write: assert (write == (reset_n && addr_due && data_due && !locked));
            P_read: assert (read == (reset_n && read_due && !write));
            if (write) P_payload: assert (address == wa && byteenable == lanes && writedata == wd);
            if (read) P_target: assert (address == ra);
            P_b: assert (s_axi_bvalid == b_due && s_axi_bresp == 0);
            P_r: assert (s_axi_rvalid == r_due && s_axi_rresp == 0);
            if (r_due) P_data: assert (s_axi_rdata == rd);
            if (reset_n && $past(read && waitrequest))
                P_locked: assert (read && address == $past(address));
            if (reset_n && $past(write && waitrequest))
                P_store: assert (write && {address,writedata,byteenable} ==
                                         $past({address,writedata,byteenable}));
`ifndef CORE
            if (readdatavalid) P_word: assert (readdata == $past(data));
            C_addr_first: cover (addr_due && w && load);
            C_data_first: cover (data_due && aw && load);
            C_conflict: cover (store && read_due);
            C_stalls: cover (b_due && r_due && !s_axi_rready && !s_axi_bready);
            C_store: cover (store && $past(write && waitrequest));
            C_read: cover (load && locked && data_due && addr_due);
            C_half: cover ($past(past && addr_due && !data_due && !reset_n) && aw && w);
            C_recover: cover ($past(past && b_due && r_due && !reset_n) && aw && w && ar);
`else
            C_now: cover (locked && address == 'h20 && waitrequest &&
                          aw && w && s_axi_awaddr == 'h14 && s_axi_wdata[0] && s_axi_wstrb[0]);
            C_evt: cover (reset_n && s_axi_rvalid && !s_axi_rready && ra == 'h28 &&
                          s_axi_rdata[31] && !core.u_raw.u_fifo.empty);
            C_reset: cover ($past(past && !reset_n && locked) && ar && s_axi_araddr == 'h20);
`endif
        end
    end
endmodule
