// A synthetic sampler drives the real core. No sampler clocks, decoder
// internals or assumptions about the delay between sample and hit.
`timescale 1ps/1ps
module tb_bins;
    logic clk_f = 0, clk_s = 0;
    always #1250 clk_f = ~clk_f;
    always #5019 clk_s = ~clk_s;

    wire [4:0] done;
    bin_test #(.BINS(1))   single_bin (.clk_f, .clk_s, .done(done[0]));
    bin_test #(.BINS(5))   uneven    (.clk_f, .clk_s, .done(done[1]));
    bin_test #(.BINS(8))   eight     (.clk_f, .clk_s, .done(done[2]));
    bin_test #(.BINS(128)) largest   (.clk_f, .clk_s, .done(done[3]));
    bin_test #(.BINS(12))  twelve    (.clk_f, .clk_s, .done(done[4]));

    initial begin
        wait (&done);
        $display("PASS sampler-independent core");
        $finish;
    end
    initial #1ms $fatal(1, "timeout, completed %b", done);
endmodule

module bin_test #(parameter int BINS = 8) (
    input logic clk_f, clk_s,
    output bit done
);
    localparam int W = BINS > 1 ? $clog2(BINS) : 1;
    bit rst_n, rd, wr;
    bit [7:0] addr;
    bit [31:0] data;
    wire [31:0] result;
    wire valid, irq;
    bit hit, falling;
    bit [63:0] tick [1];
    bit [W-1:0] bin [1];

    ts #(.NCH(1), .BINS(BINS), .INTERNAL(0)) core (
        .cal_run(), .cal_in(1'b0),
        .clk_s, .rst_s_n(rst_n), .avs_address(addr), .avs_read(rd), .avs_write(wr),
        .avs_writedata(data), .avs_byteenable(4'hf), .avs_readdata(result),
        .avs_readdatavalid(valid), .avs_waitrequest(), .clk_f, .cnt_f(),
        .sample_data(), .hit, .falling, .tick, .bin, .pll_locked(1'b1), .tin(1'b0),
        .cnt_out(), .pout(), .irq, .clk_sel(), .clk_req(), .clk_done(1'b0),
        .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0), .ref_ok(7'd0), .ref_valid(1'b0));

    task automatic write_reg(input bit [7:0] regno, input bit [31:0] value);
        @(negedge clk_s);
        addr = regno; data = value; wr = 1;
        @(negedge clk_s);
        wr = 0;
    endtask

    task automatic check_reg(input bit [7:0] regno, input bit [31:0] expected);
        @(negedge clk_s);
        addr = regno; rd = 1;
        @(negedge clk_s);
        rd = 0;
        if (!valid || result !== expected)
            $fatal(1, "%0d bins reg %h expected %h got %h valid %b",
                   BINS, regno, expected, result, valid);
    endtask

    task automatic emit_hit(input int k, input bit fall, input bit [63:0] stamp);
        @(negedge clk_f);
        hit = 1; falling = fall; tick[0] = stamp; bin[0] = W'(k);
        @(negedge clk_f);
        hit = 0; falling = 0; tick[0] = 0; bin[0] = 0;
    endtask

    initial begin
        repeat (4) @(negedge clk_s);
        rst_n = 1;
        repeat (32) @(negedge clk_s);
        check_reg('h90, 'h10000 + BINS); // CHINFO
        check_reg('h84, 1);              // IDLE
        write_reg('h14, 1);              // CLEAR
        write_reg('h10, 1);              // IRQ enable
        write_reg('h18, 1);
        write_reg('h3c, 1);
        repeat (4) @(posedge clk_s);
        for (int k = 0; k < BINS; k++) begin
            for (int f = 0; f < 2; f++) begin
                bit [63:0] stamp;
                stamp = 64'hffff_ffff_ffff_ffff - 64'(k) * 64'h1_0000_0001 - 64'(f);
                emit_hit(k, f[0], stamp);
                wait (irq);
                check_reg('h28, 32'h8000_0000 | (f << 30) | k);
                check_reg('h2c, stamp[31:0]);
                check_reg('h30, stamp[63:32]);
                check_reg('h28, 0);
            end
        end

        write_reg('h18, 0);
        write_reg('h3c, 0);
        repeat (32) @(posedge clk_s);
        check_reg('h84, 1);
        write_reg('h98, 'h100);           // start calibration
        repeat (64) @(posedge clk_s);
        check_reg('h98, 'h200);           // BUSY
        for (int k = 0; k < BINS; k++) begin
            // Distinct widths expose swapped bins. Falls must be ignored.
            repeat (k + 1) begin
                emit_hit(k, 0, 0);
                emit_hit(k, 1, 0);
            end
        end
        repeat (65536) @(posedge clk_s);
        check_reg('h98, 'h400);           // DONE
        for (int k = 0; k <= BINS; k++) begin
            write_reg('h9c, k);
            check_reg('ha0, k < BINS ? k + 1 : 0);
        end
        check_reg('h28, 0);
        check_reg('h40, 0);
        $display("%0d bins: CHINFO, events and histogram passed", BINS);
        done = 1;
    end
endmodule
