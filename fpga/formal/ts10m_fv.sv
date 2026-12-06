// Formal harness for src/ts.sv's 10 MHz parts (ts10m.sby): the counter clock switch as the
// timestamper sees it, and the dividers. Multiclock: the system clock clk_s and the counter
// clock clk_f each toggle on the formal steps their enables choose, so their rates and phases
// are anything at all; clk_f stops while the PLL is held in reset. Registers updated every
// step are fv_step instances (fv_step.v): read_slang does not know the global clock.
//
// The clock controller is not tsclk itself but a model of it, constrained only by what
// tsclk.sby proves of tsclk (assume-guarantee): its done toggles once per request (P2); the
// PLL is held in reset only while a request is outstanding (P5), and is out of reset when
// done toggles (P8); the reference and failure values it reports change only while a request
// is outstanding, at the latest together with done (as tsclk's "absent" path does). Each of
// its outputs reaches ts.sv up to one gclk step late, independently of the others (wire and
// sampling skew): a change at one edge of tsclk's clock may land on either side of a
// system clock edge.
//
// The bus master is well behaved (it holds a transfer while waitrequest is high) and keeps
// the driver's rule for the dividers: it writes one only while its channel is disabled on
// both sides. It may read NOW_LO at any time, even during a switch.
//
// Properties:
//  R1 Each channel's timestamp handshake (req_f -> req_m1 -> req_s -> ack_s -> ack_m1 ->
//     ack_f -> req_f) has at most one change in flight; so has the snapshot handshake.
//  R2 Every event taken into the FIFO is of an edge the fast side captured: per channel,
//     events taken <= edges captured.
//  S1 When STATUS stops showing a switch under way, the reference and the failure bit it
//     shows are the controller's final ones.
//  D1 A divided channel (channel 1) captures the edges 1, 1+N, 1+2N, ... after it is
//     enabled (N = DIV + 1).
module ts10m_fv (
    input logic       step_s, step_f,     // the clocks' enables
    input logic [1:0] tin,                // the inputs: anything
    // the bus master's choices
    input logic       m_go, m_wr,
    input logic [3:0] m_reg,
    input logic [31:0] m_data,
    // the controller model's choices
    input logic       c_rst_go, c_done_go, c_val_go,
    input logic [2:0] c_cur_new,
    input logic       c_fail_new,
    input logic [2:0] c_skew               // per output (done, cur, fail): this step late
);
    localparam int NCH = 2, FIFO_AW = 2, DIV_W = 3, NREF = 2;

    // ------------------------------------------------------------ clocks and reset
    logic clk_s, clk_f;
    logic c_rst;                           // the model controller holds the PLL in reset
    logic [13:0] u_clk_pad;
    fv_step u_clk (.d({14'd0, clk_s ^ step_s, clk_f ^ (step_f && !c_rst)}), .q({u_clk_pad, clk_s, clk_f}));
    always_comb assume (step_s || step_f);
    logic [2:0] rst_cnt = '0;              // reset for the first few system clocks, then never
    always_ff @(posedge clk_s) if (rst_cnt != 3'd4) rst_cnt <= rst_cnt + 1'b1;
    wire rst_s_n = (rst_cnt == 3'd4);

    // ------------------------------------------------------------ the timestamper
    logic [7:0]  address = '0;
    logic        read = 1'b0, write = 1'b0;
    logic [31:0] writedata = '0;
    logic [31:0] readdata;
    logic        readdatavalid, waitrequest, irq;
    logic [2:0]  clk_sel;
    logic        clk_req;
    logic        c_done, c_fail;
    logic [2:0]  c_cur;
    logic        d_done, d_fail;           // a step late
    logic [2:0]  d_cur;
    logic [10:0] u_late_pad;
    fv_step u_late (.d({11'd0, c_done, c_fail, c_cur}), .q({u_late_pad, d_done, d_fail, d_cur}));
    wire       x_done = c_skew[0] ? d_done : c_done;
    wire [2:0] x_cur  = c_skew[1] ? d_cur  : c_cur;
    wire       x_fail = c_skew[2] ? d_fail : c_fail;

    ts #(.NCH(NCH), .FIFO_AW(FIFO_AW), .INTERNAL(32'd0), .NREF(NREF), .REF_INFO(32'h0000_8140),
         .PRESCALE(32'h2), .DIV_W(DIV_W), .DIV_DEF(2)) dut (
        .clk_s(clk_s), .rst_s_n(rst_s_n),
        .avs_address(address), .avs_read(read), .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(4'hf), .avs_readdata(readdata), .avs_readdatavalid(readdatavalid),
        .avs_waitrequest(waitrequest),
        .clk_f(clk_f), .clk_f90(clk_f), .clk_a0(clk_f), .clk_a90(clk_f), .pll_locked(!c_rst),
        .tin(tin), .cnt_out(), .irq(irq),
        .clk_sel(clk_sel), .clk_req(clk_req), .clk_done(x_done), .clk_cur(x_cur),
        .clk_fail(x_fail), .ref_ok(7'd0), .mac_src(3'd0), .mac_chosen(1'b0), .mac_locked(1'b0));

    // ------------------------------------------------------------ the bus master
    // Registers: 0 STATUS, 1 CLEAR, 2 ENABLE, 3 NOW_LO, 4 EVT, 5 CLKSEL, 6 DIV[1], 7 NOW_HI,
    // 8 EVT_LO.
    logic [7:0] m_addr;
    always_comb case (m_reg)
        4'd0: m_addr = 8'h0c; 4'd1: m_addr = 8'h14; 4'd2: m_addr = 8'h18; 4'd3: m_addr = 8'h20;
        4'd4: m_addr = 8'h28; 4'd5: m_addr = 8'h34; 4'd6: m_addr = 8'h84; 4'd7: m_addr = 8'h24;
        default: m_addr = 8'h2c;
    endcase
    // (the transfer under way may itself be an ENABLE write: then not yet)
    wire ok_div  = !(m_go && m_wr && m_reg == 4'd6) ||
                   (!dut.en_s[1] && !dut.en_f[1] && !dut.en_m1[1] && !(write && address == 8'h18));
    always_ff @(posedge clk_s)
        if (!rst_s_n) begin read <= 1'b0; write <= 1'b0; end
        else if (!(read || write) || !waitrequest) begin
            read      <= m_go && !m_wr && m_reg <= 4'd8;
            write     <= m_go &&  m_wr && m_reg <= 4'd8 && ok_div;
            address   <= m_addr;
            writedata <= m_data;
        end

    // ------------------------------------------------------------ the controller model
    wire c_out = (clk_req != c_done);      // a request outstanding (the model sees it directly)
    // Next state: reset only while a request is outstanding; values change only then; done
    // toggles only then, and only out of reset.
    wire       n_rst  = c_out && c_rst_go;
    wire [2:0] n_cur  = (c_out && c_val_go) ? c_cur_new  : c_cur;
    wire       n_fail = (c_out && c_val_go) ? c_fail_new : c_fail;
    wire       n_done = (c_out && c_done_go && !c_rst) ? ~c_done : c_done;
    logic [9:0] u_ctl_pad;
    fv_step u_ctl (.d({10'd0, n_rst, n_done, n_fail, n_cur}), .q({u_ctl_pad, c_rst, c_done, c_fail, c_cur}));
    // done toggles only out of reset (the update above), and never in the step reset rises
    always_comb if (c_out && c_done_go && c_rst_go) assume (0);

    // ------------------------------------------------------------ R1: handshakes
    function automatic int chg6(input logic a, b, c, d, e, f);
        return int'(a != b) + int'(b != c) + int'(c != d) + int'(d != e) + int'(e != f) + int'(f != a);
    endfunction
    for (genvar i = 0; i < NCH; i++) begin : g_r1
        always_comb R1_evt: assert (chg6(dut.req_f[i], dut.req_m1[i], dut.req_s[i],
                                         dut.ack_s[i], dut.ack_m1[i], dut.ack_f[i]) <= 2);
    end
    always_comb R1_snap: assert (chg6(dut.snap_req_s, dut.snap_m1, dut.snap_f,
                                      dut.snap_ack_f, dut.snap_ack_m1, dut.snap_ack_s) <= 2);

    // ------------------------------------------------------------ R2: no event from nothing
    logic [3:0] captured [NCH], taken [NCH], n_captured [NCH];
    logic [NCH-1:0] req_f_d;
    initial for (int i = 0; i < NCH; i++) taken[i] = '0;
    always_comb
        for (int i = 0; i < NCH; i++)
            n_captured[i] = (dut.req_f[i] != req_f_d[i] && captured[i] != 4'hf) ? captured[i] + 1'b1 : captured[i];
    logic [5:0] u_cap_pad;
    fv_step u_cap (.d({6'd0, dut.req_f, n_captured[1], n_captured[0]}),
                   .q({u_cap_pad, req_f_d, captured[1], captured[0]}));
    always_ff @(posedge clk_s)
        for (int i = 0; i < NCH; i++)
            if (dut.take && !dut.full && 32'(dut.take_ch) == i && taken[i] != 4'hf)
                taken[i] <= taken[i] + 1'b1;
    for (genvar i = 0; i < NCH; i++) begin : g_r2
        always_comb if (captured[i] != 4'hf) R2_taken: assert (taken[i] <= captured[i]);
    end

    // ------------------------------------------------------------ S1: status after a switch
    logic busy_d = 1'b0;
    always_ff @(posedge clk_s) busy_d <= dut.clk_busy;
    always_ff @(posedge clk_s)
        if (busy_d && !dut.clk_busy) S1_status: assert (dut.cur_s == c_cur && dut.fail_s == c_fail);

    // ------------------------------------------------------------ D1: the divider
    logic [5:0]       edges = '0;          // channel 1's edges seen since it was enabled
    logic [DIV_W-1:0] n1 = '0;             // its divider when enabled
    logic             en1_d = 1'b0;
    wire edge1 = dut.v2[1][3] && !dut.last_f[1];
    always_ff @(posedge clk_f) begin
        en1_d <= dut.en_f[1];
        if (dut.en_f[1] && !en1_d) n1 <= dut.div_s[1];
        if (!dut.en_f[1]) edges <= '0;
        else if (edge1 && edges != 6'h3f) edges <= edges + 1'b1;
        if (dut.en_f[1] && en1_d && edge1 && dut.pre_f[1] == '0)
            D1_div: assert (edges % (6'(n1) + 6'd1) == '0);
    end

    // ------------------------------------------------------------ covers
    always_ff @(posedge clk_s) begin
        C_switch_fail: cover (busy_d && !dut.clk_busy && dut.fail_s);
        C_switch_ok:   cover (busy_d && !dut.clk_busy && !dut.fail_s && dut.cur_s == 3'd1);
        C_evt_after:   cover (readdatavalid && readdata[31] && dut.cd_s && taken[0] != '0);
    end
    always_ff @(posedge clk_f)
        C_div_second:  cover (dut.en_f[1] && edge1 && dut.pre_f[1] == '0 && edges != '0 && n1 == 3'd1);
endmodule
