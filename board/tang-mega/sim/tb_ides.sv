`timescale 1ps/1ps
module tb_ides;
    GSR GSR(.GSRI(1'b1));
    bit fast, locked, pin;
    wire clk_f, hit, falling, ambiguous;
    wire [63:0] tick;
    wire [3:0] bin;
    bit [63:0] cnt_f = -20;
    CLKDIV #(.DIV_MODE("7")) divider (.HCLKIN(fast), .CLKOUT(clk_f),
        .RESETN(locked), .CALIB(1'b0));
    ts_ides14 dut (.*);
    always #50 fast = !fast;
    always @(posedge clk_f) cnt_f <= cnt_f + 1;
    integer seen = 0;
    always @(negedge clk_f) if (hit || ambiguous) seen++;
    initial begin
        reg [63:0] target;
        #520 locked = 1;
        repeat (2) begin
            repeat (10) @(posedge clk_f);
            for (int k=0; k<14; k++) begin
                repeat (2) begin
                    @(posedge clk_f);
                    target = cnt_f + 1;
                    #(k*50+25) pin = !pin;
                    repeat(4) @(posedge clk_f);
                    #1;
                    if ({hit,ambiguous,falling,bin,tick} !== {1'b1,1'b0,!pin,k[3:0],target})
                        $fatal(1,"bin %d tick %h got %d %h %b%b%b",k,target,bin,tick,hit,ambiguous,falling);
                end
            end
            repeat (3) @(posedge clk_f);
            #20 locked = 0;
            #570 locked = 1;
        end
        if (seen != 56) $fatal(1,"hit count %d",seen);
        $display("PASS IDES14 every bin and polarity across wrap and relock");
        $finish;
    end
endmodule
