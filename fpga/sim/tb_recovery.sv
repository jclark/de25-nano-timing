// Retry immediately after loss of lock, with a previous gate acknowledgement
// still high. Exercise both a resumed fast clock and a stuck acknowledgement.
module tb_recovery;
    logic clk_s = 0, clk_f = 0, rst_s_n = 0, pll_locked = 1, run = 1;
    logic [7:0] addr;
    logic [31:0] din, dout;
    logic rd = 0, wr = 0, valid, stall;
    logic [63:0] ticks[2];
    logic [1:0] bin_in[2];
    always #4 clk_s = ~clk_s;
    always #1 if (run) clk_f = ~clk_f;
    ts #(.NCH(2), .HAS_PEROUT(1), .PRESCALE(3), .NREF(4), .FIFO_AW(1)) dut (
        .skew_mode(), .cal_run(), .cal_in(1'b0),
        .clk_s, .clk_f, .rst_s_n, .pll_locked, .avs_address(addr), .avs_writedata(din),
        .avs_byteenable(4'hf), .avs_read(rd), .avs_write(wr), .avs_readdata(dout),
        .avs_readdatavalid(valid), .avs_waitrequest(stall),
        .hit(0), .falling(0), .tick(ticks), .bin(bin_in), .tin(0), .clk_done(0),
        .clk_cur(0), .clk_fail(0), .clk_lost(0), .ref_ok(0), .ref_valid(0),
        .cnt_f(), .sample_data(), .cnt_out(), .pout(), .irq(), .clk_sel(), .clk_req());

    task automatic write(input logic [7:0] o, input logic [31:0] val);
        addr = o; din = val; wr = 1;
        @(posedge clk_s);
        if (stall) $fatal(1, "write stalled at %x", o);
        @(negedge clk_s); wr = 0;
    endtask

    task automatic check(input logic [7:0] o, input logic [31:0] mask, exp);
        addr = o; rd = 1;
        @(negedge clk_s); rd = 0;
        if (!valid || (dout & mask) != exp)
            $fatal(1, "register %x returned %x, mask %x expected %x", o, dout, mask, exp);
    endtask

    task automatic retry(input logic resume_clock);
        write('h98, 'h100);
        repeat (32) @(negedge clk_s);
        check('h98, 'h600, 'h200);
        pll_locked = 0; run = 0;
        repeat (6) @(negedge clk_s);
        check('h0c, 3, 0);
        check('h6c, 'h2f, 'h28);  // FIRED and IE
        write('h6c, 3);           // rejected ARM+EN, IE written as zero
        check('h6c, 'h2f, 'h28);
        check('h98, 'h600, 0);
        check('h84, 1, 1);
        pll_locked = 1; run = resume_clock;
        repeat (2) @(negedge clk_s);
        if (!dut.u_raw.lock_m[1] || !dut.u_raw.u_cal.cal_ack_s) $fatal(1, "missed retry window");
        write('h98, 'h100);
        check('h98, 'h600, 'h200);
    endtask

    initial begin
        repeat (4) @(negedge clk_s);
        rst_s_n = 1;
        repeat (12) @(negedge clk_s);
        write('h70, 160); write('h78, 8); write('h6c, 'h23);
        repeat (36) @(negedge clk_s);
        retry(1);
        repeat (65600) @(negedge clk_s);
        if (!dut.cal_done) $fatal(1, "burst failed to recover"); // zero edges, table rejected
        check('h98, 'h600, 0);
        retry(0);
        repeat (18) begin
            @(negedge clk_s);
            if (dut.u_raw.u_cal.cal_gate_s) $fatal(1, "opened gate with stale acknowledgement");
        end
        check('h98, 'h600, 0);
        $display("Lock recovery PASS");
        $finish;
    end
endmodule
