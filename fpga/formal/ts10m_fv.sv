// Formal harness for src/ts.sv's 10 MHz parts (ts10m.sby): the counter clock switch as the
// timestamper sees it, the snapshot, and the dividers. Multiclock: the system clock clk_s and
// the counter clock clk_f each toggle on the formal steps their enables choose, so their rates
// and phases are anything at all; while the PLL is held in reset clk_f may stop or run on
// (garble). Registers updated every step are fv_step instances (fv_step.v): read_slang does
// not know the global clock.
//
// The clock controller is not tsclk itself but a model of it, constrained only by what
// tsclk.sby proves of tsclk (assume-guarantee): done toggles once per request (P2); the PLL is
// held in reset only while a request is outstanding (P5), or before the controller's first
// release, or during a system reset; it is out of reset when done toggles (P4, P8); the
// reference and failure values change only while a request is outstanding, at the latest
// together with done (P9). Each output (done, fail, and each bit of the reference) reaches
// ts.sv up to one step late, independently (wire and sampling skew).
//
// The system reset (rst_s_n, synchronous to clk_s) is low for the first system clocks and
// then at any time; the bus master holds nothing during it. Otherwise the master is free: it
// may read or write any of the registers below at any time, holding a transfer while
// waitrequest is high.
//
// Event properties (prove task):
//  R1 Each channel's timestamp handshake (req_f -> req_m1 -> req_s -> ack_s -> ack_m1 ->
//     ack_f) has at most one change in flight. The bmc task checks the snapshot handshake.
//  R2 Conservation, per channel (mod 16): captures - acknowledgements = 1 while one is in
//     flight, else 0; every acknowledgement is an event taken into the FIFO or a drop at a
//     resync, which is counted as missed.
// Snapshot and status properties (bmc task):
//  F1 A NOW_LO read that completes returns zero (and NOW_HI too) with NOW_FAILED, or a snapshot of the
//     counter taken between the read's start and its end.
//  F2 A NOW_LO read never waits more than NOW_TO + 2 system clocks.
//  S1 A STATUS read that shows no switch under way shows the last switch's reference and
//     failure, as the controller set them.
// Divider property (prove task):
//  D1 A divided channel (channel 1), enabled with a divider N - 1 that does not change while
//     it is enabled, captures exactly the edges 1, 1+N, 1+2N, ... after it is enabled.
module ts10m_fv (
    // Independent of sampler implementation, latency and input spacing.
    input logic [1:0] hit, falling,
    input logic [63:0] tick [2],
    input logic [1:0] bin [2],
    input logic       step_s, step_f,     // the clocks' enables
    input logic       garble,             // the counter clock runs on while the PLL is in reset
    input logic       sysrst,             // a system reset now
    // the bus master's choices
    input logic       m_go, m_wr,
    input logic [3:0] m_reg,
    input logic [31:0] m_data,
    // the controller model's choices
    input logic       c_boot_go, c_rst_go, c_done_go, c_val_go,
    input logic [2:0] c_cur_new,
    input logic       c_fail_new,
    input logic [4:0] c_skew               // per output (done, fail, cur[0..2]): this step late
);
    localparam int NCH = 2, FIFO_AW = 2, DIV_W = 3, NREF = 2, NOW_TO = 4;

    // ------------------------------------------------------------ clocks and reset
    logic clk_s, clk_f;
    logic c_rst_eff;                       // the PLL held in reset (the model's output)
    logic [13:0] u_clk_pad;
    fv_step u_clk (.d({14'd0, clk_s ^ step_s, clk_f ^ (step_f && (!c_rst_eff || garble))}),
                   .q({u_clk_pad, clk_s, clk_f}));
    always_comb assume (step_s || step_f);
    logic [2:0] rst_cnt = '0;              // reset for the first system clocks
    logic       rst_s_n = 1'b0;
    always_ff @(posedge clk_s) begin
        if (rst_cnt != 3'd4) rst_cnt <= rst_cnt + 1'b1;
        rst_s_n <= (rst_cnt == 3'd4) && !sysrst;
    end

    // ------------------------------------------------------------ the controller model
    logic [2:0] clk_sel;
    logic       clk_req;
    logic       c_done, c_fail, c_rst, c_booted;
    logic [2:0] c_cur;
    wire c_out = (clk_req != c_done);      // a request outstanding (the model sees it directly)
    assign c_rst_eff = c_rst || !c_booted;
    // Next state: reset while a request is outstanding or during a system reset; booted once,
    // for good; values change only while a request is outstanding; done toggles only then and
    // only out of reset.
    wire       n_booted = c_booted || c_boot_go;
    wire       n_rst  = (c_out || !rst_s_n) && c_rst_go;
    wire [2:0] n_cur  = (c_out && c_val_go) ? c_cur_new  : c_cur;
    wire       n_fail = (c_out && c_val_go) ? c_fail_new : c_fail;
    wire       n_done = (c_out && c_done_go && !c_rst_eff) ? ~c_done : c_done;
    logic [8:0] u_ctl_pad;
    fv_step u_ctl (.d({9'd0, n_booted, n_rst, n_done, n_fail, n_cur}),
                   .q({u_ctl_pad, c_booted, c_rst, c_done, c_fail, c_cur}));
    always_comb if (c_out && c_done_go && c_rst_go) assume (0);   // not in the step reset rises
    // A step late, each on its own.
    logic d_done, d_fail;
    logic [2:0] d_cur;
    logic [10:0] u_late_pad;
    fv_step u_late (.d({11'd0, c_done, c_fail, c_cur}), .q({u_late_pad, d_done, d_fail, d_cur}));
    wire       x_done = c_skew[0] ? d_done : c_done;
    wire       x_fail = c_skew[1] ? d_fail : c_fail;
    wire [2:0] x_cur;
    for (genvar b = 0; b < 3; b++) begin : g_cur
        assign x_cur[b] = c_skew[2 + b] ? d_cur[b] : c_cur[b];
    end

    // ------------------------------------------------------------ the timestamper
    logic [7:0]  address = '0;
    logic        read = 1'b0, write = 1'b0;
    logic [31:0] writedata = '0;
    logic [31:0] readdata;
    logic        readdatavalid, waitrequest, irq;
    ts #(.NCH(NCH), .FIFO_AW(FIFO_AW), .INTERNAL(32'd0), .NREF(NREF), .REF_INFO(32'h0000_8140),
         .PRESCALE(32'h2), .DIV_W(DIV_W), .NOW_TO(NOW_TO)) dut (
        .skew_mode(), .cal_run(), .cal_in(1'b0),
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(address), .avs_read(read), .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(4'hf), .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest),
        .clk_f(clk_f), .cnt_f(), .sample_data(), .hit, .falling, .tick, .bin,
        .pll_locked(!c_rst_eff),
        .tin('0), .cnt_out(), .pout(), .irq(irq),
        .clk_sel(clk_sel), .clk_req(clk_req), .clk_done(x_done), .clk_cur(x_cur),
        .clk_fail(x_fail), .clk_lost(1'b0), .ref_ok(7'd0), .ref_valid(1'b1));

    // ------------------------------------------------------------ the bus master
    // Registers: 0 STATUS, 1 CLEAR, 2 ENABLE, 3 NOW_LO, 4 EVT, 5 CLKSEL, 6 DIV, 7 NOW_HI,
    // 8 EVT_LO, 9 CHSEL.
    logic [7:0] m_addr;
    always_comb case (m_reg)
        4'd0: m_addr = 8'h0c; 4'd1: m_addr = 8'h14; 4'd2: m_addr = 8'h18; 4'd3: m_addr = 8'h20;
        4'd4: m_addr = 8'h28; 4'd5: m_addr = 8'h34; 4'd6: m_addr = 8'h94; 4'd7: m_addr = 8'h24;
        4'd9: m_addr = 8'h8c; default: m_addr = 8'h2c;
    endcase
    always_ff @(posedge clk_s)
        if (!rst_s_n) begin read <= 1'b0; write <= 1'b0; end
        else if (!(read || write) || !waitrequest) begin
            read      <= m_go && !m_wr && m_reg <= 4'd9;
            write     <= m_go &&  m_wr && m_reg <= 4'd9;
            address   <= m_addr;
            writedata <= m_data;
        end

    // ------------------------------------------------------------ R1: handshakes
    function automatic int chg6(input logic a, b, c, d, e, f);
        return int'(a != b) + int'(b != c) + int'(c != d) + int'(d != e) + int'(e != f) + int'(f != a);
    endfunction
    for (genvar i = 0; i < NCH; i++) begin : g_r1
        always_comb R1_evt: assert (chg6(dut.u_raw.u_capture.req_f[i], dut.u_raw.u_capture.req_m1[i], dut.u_raw.req_s[i],
                                         dut.u_raw.ack_s[i], dut.u_raw.u_capture.ack_m1[i], dut.u_raw.u_capture.ack_f[i]) <= 2);
    end
    always_comb R1_snap: assert (chg6(dut.u_raw.u_snapshot.snap_req_s, dut.u_raw.u_snapshot.snap_m1, dut.u_raw.u_snapshot.snap_f,
                                      dut.u_raw.u_snapshot.snap_ack_f, dut.u_raw.u_snapshot.snap_ack_m1, dut.u_raw.u_snapshot.snap_ack_s) <= 2);

    // ------------------------------------------------------------ R2: conservation
    logic [3:0] captured [NCH], acked [NCH], taken [NCH], dropped [NCH], n_captured [NCH];
    logic [NCH-1:0] req_f_d;
    initial for (int i = 0; i < NCH; i++) begin acked[i] = '0; taken[i] = '0; dropped[i] = '0; end
    always_comb
        for (int i = 0; i < NCH; i++)
            n_captured[i] = captured[i] + 4'(dut.u_raw.u_capture.req_f[i] != req_f_d[i]);
    logic [5:0] u_cap_pad;
    fv_step u_cap (.d({6'd0, dut.u_raw.u_capture.req_f, n_captured[1], n_captured[0]}),
                   .q({u_cap_pad, req_f_d, captured[1], captured[0]}));
    always_ff @(posedge clk_s)
        for (int i = 0; i < NCH; i++) begin
            if (dut.u_raw.u_fifo.take_ok && 32'(dut.u_raw.u_fifo.take_ch) == i) taken[i] <= taken[i] + 1'b1;
            if (dut.u_raw.resync && dut.u_raw.req_s[i] != dut.u_raw.ack_s[i]) dropped[i] <= dropped[i] + 1'b1;
        end
    always_comb
        for (int i = 0; i < NCH; i++) acked[i] = taken[i] + dropped[i];
    for (genvar i = 0; i < NCH; i++) begin : g_r2
        // (n_captured: the captures so far, this step's included)
        always_comb R2_inflight: assert (4'(n_captured[i] - acked[i]) == 4'(dut.u_raw.u_capture.req_f[i] != dut.u_raw.ack_s[i]));
    end

    // ------------------------------------------------------------ F1, F2: NOW_LO
    logic [63:0] cnt_start = '0;           // the counter when the read under way began
    logic        timed_out = 0;
    logic        rd_now_d = 1'b0, now_ret = 1'b0;
    logic [3:0]  now_wait = '0;
    wire rd_now = read && address == 8'h20;
    always_ff @(posedge clk_s) begin
        rd_now_d <= rd_now && waitrequest;
        if (rd_now && !rd_now_d) cnt_start <= dut.u_raw.cnt_f;
        now_wait <= (rd_now && waitrequest) ? now_wait + 1'b1 : '0;
        timed_out <= dut.u_raw.u_snapshot.now_to;
        now_ret <= rd_now && !waitrequest;     // readdatavalid of a NOW_LO read follows
        if (rd_now && !waitrequest) begin
            if (!dut.u_raw.u_snapshot.now_to)
                F1_fresh: assert (dut.u_raw.u_snapshot.now_f >= cnt_start && dut.u_raw.u_snapshot.now_f <= dut.u_raw.cnt_f);
        end
        F2_bounded: assert (32'(now_wait) <= NOW_TO + 2);
        if (now_ret && readdatavalid && timed_out) F1_none: assert (readdata == 0 && dut.u_raw.now_hi == 0 && dut.u_raw.now_bad);
    end

    // ------------------------------------------------------------ S1: STATUS
    logic st_ret = 1'b0;
    always_ff @(posedge clk_s) begin
        st_ret <= read && address == 8'h0c && !waitrequest;
        if (st_ret && readdatavalid && !readdata[1])
            S1_status: assert (readdata[6:4] == c_cur && readdata[2] == c_fail);
    end

    // ------------------------------------------------------------ D1: the divider
    // Count up modulo N independently of the production down-counter.
    // Only ENABLE is writable in this harness, so all selected edges rise.
    logic [DIV_W-1:0] position = '0, n1 = '0;
    logic en1_d = 0, changed = 0, saw_edge = 0;
    wire edge1 = hit[1] && !falling[1];
    wire enabled = dut.u_raw.u_capture.en_f[1];
    wire same_div = !en1_d || (!changed && dut.u_raw.div_s[1] == n1);
    always_ff @(posedge clk_f) begin
        en1_d <= enabled;
        if (!enabled) begin
            position <= '0;
            changed <= 0;
            saw_edge <= 0;
        end else begin
            if (!en1_d) n1 <= dut.u_raw.div_s[1];
            else if (dut.u_raw.div_s[1] != n1) changed <= 1;
            if (edge1) begin
                if (same_div)
                    D1_div: assert ((dut.u_raw.u_capture.pre_f[1] == '0) == (position == '0));
                position <= position == dut.u_raw.div_s[1] ? '0 : position + 1'b1;
                saw_edge <= 1;
            end
        end
    end

    // ------------------------------------------------------------ covers
    logic stopped_in_req = 1'b0, post = 1'b0, fifo_empty_at = 1'b0;
    logic [1:0] resyncs = '0;
    logic reset_with_snap = 1'b0;
    always_ff @(posedge clk_s) begin
        if (c_out && c_rst_eff) stopped_in_req <= 1'b1;
        if (dut.u_raw.resync) begin
            resyncs <= (resyncs != 2'd3) ? resyncs + 1'b1 : resyncs;
            post <= 1'b0;
            fifo_empty_at <= dut.u_raw.empty && dut.u_raw.u_capture.req_f[0] == dut.u_raw.ack_s[0];
        end else if (dut.u_raw.u_fifo.take_ok && dut.u_raw.u_fifo.take_ch == 1'b0 && fifo_empty_at && resyncs != 0)
            post <= 1'b1;
        if (!rst_s_n && dut.u_raw.u_snapshot.snap_req_s != dut.u_raw.u_snapshot.snap_ack_s) reset_with_snap <= 1'b1;
        C_stop_switch: cover (dut.u_raw.resync && stopped_in_req);
        C_evt_after:   cover (post && readdatavalid && readdata[31] && readdata[23:16] == 8'd0);
        C_two_switch:  cover (resyncs == 2'd2);
        C_now_fail:    cover (now_ret && readdatavalid && timed_out);
        C_full_resync: cover (dut.u_raw.resync && dut.u_raw.u_fifo.full);
        C_reset_snap:  cover (reset_with_snap && now_ret && readdatavalid && !timed_out);
    end
    always_ff @(posedge clk_f)
        C_div_second:  cover (enabled && edge1 && saw_edge && same_div && position == '0 && n1 == 3'd1);
endmodule
