// Compare every decoder input with TsSpec.Edge, including out-of-order samples.
`timescale 1ps/1fs
module tb_edge;
    logic clk_f = 0, clk_r0 = 0, clk_r90 = 0, clk_r135 = 0, pin = 0;
    always #1250 clk_f = ~clk_f;
    initial begin #625; forever #625 clk_r0 = ~clk_r0; end
    initial begin #937.5; forever #625 clk_r90 = ~clk_r90; end
    initial begin #1093.75; forever #625 clk_r135 = ~clk_r135; end

    ts #(.NCH(2), .FIFO_AW(1)) dut (
        .clk_f, .clk_r0, .clk_r90, .clk_r135, .tin({1'b0, pin}),
        .clk_s(1'b0), .rst_s_n(1'b0), .pll_locked(1'b1),
        .avs_address('0), .avs_write('0), .avs_read('0), .avs_writedata('0),
        .avs_byteenable('0), .clk_done('0), .clk_cur('0), .clk_fail('0),
        .clk_lost('0), .ref_ok('0), .ref_valid('0));

    initial begin
        int fd, word, pos, hit;
        fd = $fopen("vectors", "r");
        // Select the histogram tap independently of the oscillator and bus.
        force dut.cal_sel_f = 2'b01;
        for (int w = 0; w < 512; w++) begin
            if ($fscanf(fd, "%d %d %d", word, pos, hit) != 3 || word != w)
                $fatal(1, "bad vector %0d", w);
            @(posedge clk_f);
            pin = word[0];
            #2343.75;
            for (int k = 1; k <= 8; k++) begin
                pin = word[k];
                #312.5;
            end
            repeat (5) @(posedge clk_f);
            #1;
            if ({dut.end_f[0], dut.last_f[0]} !== {word[8], word[0]} || dut.pos[0] !== pos[2:0])
                $fatal(1, "vector %0d: last=%b end=%b position=%d expected %d",
                       w, dut.last_f[0], dut.end_f[0], dut.pos[0], pos);
            @(posedge clk_f);
            #1;
            for (int k = 0; k < 8; k++)
                if (dut.cal_hit[k][0] !== hit[k]) $fatal(1, "vector %0d: bin %0d", w, k);
        end
        $display("PASS: all 512 Lean decoder and calibration vectors");
        $finish;
    end
endmodule
