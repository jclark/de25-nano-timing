`timescale 1ps/1ps
module double_tb;
    logic clk = 0, pin = 0;
    wire doubled;
    dock_double dut (.*);
    always #5000 clk = ~clk;
    time started;
    integer pulses = 0;
    always @(posedge doubled) begin
        pulses = pulses + 1;
        started = $time;
    end
    always @(negedge doubled)
        if (pulses && ($time-started < 20000 || $time-started > 30000))
            $fatal(1, "pulse width %0t", $time-started);

    task automatic transition(input integer gap);
        integer before_edge;
        before_edge = pulses;
        if (doubled !== 0) $fatal(1, "pulse stuck");
        pin = !pin;
        #1;
        if (doubled !== 1 || pulses != before_edge+1) $fatal(1, "start");
        #(gap-1);
        if (doubled !== 0 || pulses != before_edge+1) $fatal(1, "extra pulse");
    endtask

    initial begin
        #50000;
        for (integer duty=45000; duty<=55000; duty+=500)
            for (integer phase=0; phase<100; phase++) begin
                #100;
                transition(duty);
                transition(100000-duty);
            end
        transition(1000000);
        transition(1000000);
        if (pulses != 4202) $fatal(1, "count");
        $display("PASS %0d transitions, including stops high and low", pulses);
        $finish;
    end
endmodule
