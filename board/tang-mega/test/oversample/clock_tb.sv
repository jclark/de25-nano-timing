`timescale 1ps/1ps
module clock_tb;
    GSR GSR(.GSRI(1'b1));
    bit clk50, pin;
    wire result;
    probe dut(.*);
    always #10000 clk50 = !clk50;

    time tp, tq, tn, tr, tw;
    always @(posedge dut.p)  tp = $time;
    always @(posedge dut.qp) tq = $time;
    always @(posedge dut.n)  tn = $time;
    always @(posedge dut.qn) tr = $time;
    initial begin
        wait (dut.locked);
        repeat(12) @(posedge dut.wordclk);
        tw = $time;
        repeat(32) begin
            @(posedge dut.wordclk);
            if ($time-tw != 10000) $fatal(1,"word period %d", $time-tw);
            tw = $time;
            @(posedge dut.qn); #1;
            if (tq-tp != 625 || tn-tq != 625 || tr-tn != 625)
                $fatal(1,"phase edges %d %d %d %d",tp,tq,tn,tr);
            @(posedge dut.p); #1;
            if (tp-tr != 625) $fatal(1,"wrap edges %d %d",tr,tp);
        end
        $display("PASS: simulated quadrature and word clock");
        $finish;
    end
    initial #100000000 $fatal(1,"clock timeout");
endmodule
