// Check the split counters against ordinary full-width addition on every
// cycle. Induction considers the carry boundaries, including 64-bit wrap.
module counter_fv(input logic clk);
    logic [63:0] hub;
    ts #(.NCH(2), .FIFO_AW(1), .NREF(1), .NOW_TO(4), .HAS_PEROUT(1'b1)) dut (
        .clk_s(clk), .rst_s_n(1'b1), .avs_address('0), .avs_read(1'b0),
        .avs_write(1'b0), .avs_writedata('0), .avs_byteenable('0),
        .avs_readdata(), .avs_readdatavalid(), .avs_waitrequest(),
        .clk_f(clk), .clk_align(clk), .clk_a0(clk), .clk_a90(clk), .pll_locked(1'b1),
        .tin(2'd0), .cnt_out(hub), .pout(), .irq(), .clk_sel(), .clk_req(),
        .clk_done(1'b0), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b0));

    logic [63:0] count = 0;
    always_ff @(posedge clk) begin
        count <= count + 64'd1;
        C_main: assert (dut.cnt_f == count);
        C_hub: assert (hub == {count[61:0], 2'b00});
        C_ahead: assert (dut.cnt_p == count[61:0] + 62'd3);
        C_carry: assert (dut.carry_f == (&count[31:0]));
        C_early: assert (dut.carry_p == (&dut.cnt_p[31:0]));
        C_progress: cover (count == 5 && hub == 20 && dut.cnt_p == 8);
    end
endmodule
