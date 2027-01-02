`timescale 1ps/1ps
module skew;
    GSR GSR(.GSRI(1'b1));
    bit ref_clk, run, fixed_div, stopped;
    always #5001 if (!stopped) ref_clk = !ref_clk;
    wire level, pad, sense;
    ts_skew_div source (.ring_clk(ref_clk), .run, .fixed_div,
        .burst(1'b0), .ethernet(1'b0), .power(), .level, .sample());
    IOBUF skew_io (.IO(pad), .I(level), .O(sense), .OEN(1'b0));

    integer cycles = 0;
    always @(posedge ref_clk) cycles++;
    initial #10000000000 $fatal(1,"source timeout");
    initial begin
        for (int mode=0; mode<2; mode++) begin
            integer first;
            repeat (8) @(negedge ref_clk);
            if (sense !== 0) $fatal(1,"idle");
            fixed_div = mode[0];
            run = 1;
            @(posedge sense);
            first = cycles;
            @(negedge sense);
            if (cycles-first != (fixed_div ? 65536 : 65535)) $fatal(1,"divider");
            @(posedge sense);
            stopped = 1;
            #100000;
            if (sense !== 1) $fatal(1,"stopped clock");
            run = 0;
            #1000;
            if (sense !== 0) $fatal(1,"output stuck");
            stopped = 0;
        end
        $display("PASS divided PCIe reference, pad feedback and asynchronous stop");
        $finish;
    end
endmodule
