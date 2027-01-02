`timescale 1ps/1ps
module tb;
    GSR GSR(.GSRI(1'b1));
    bit p, qp, n, qn, wordclk, pin, reset=1;
    wire [63:0] full_samples;
    wire [31:0] half_samples;
    lane dut (.samples(full_samples), .*);
    lane32 dut32 (.samples(half_samples), .*);
    integer width;
    wire [63:0] samples = width==64 ? full_samples : {32'b0, half_samples};
    wire [63:0] mask = width==64 ? '1 : 64'hffff_ffff;
    always #1250 p = !p;
    initial #625 forever #1250 qp = !qp;
    initial #1250 forever #1250 n = !n;
    initial #1875 forever #1250 qn = !qn;
    initial #1250 forever #5000 wordclk = !wordclk;

    integer file, i, offset;
    reg [63:0] expected;
    initial begin
        file = $fopen("grid", "r");
        if (!file) $fatal(1, "missing grid");
        // The vendor delay model updates only on an input change.
        #1000 pin=1;
        #1000 pin=0;
        #8000 reset=0;
        repeat(8) @(posedge wordclk);
        for (width=32; width<=64; width=width*2) begin
          for (integer k=0; k<width; k++) begin
            if ($fscanf(file, "%d %d", i, offset)!=2 || i!=k)
                $fatal(1, "missing stimulus at %d", k);
            repeat (2) begin
                @(posedge wordclk);
                fork
                    #(offset) pin = !pin;
                    repeat (2) @(posedge wordclk);
                join
                expected = (64'hffff_ffff_ffff_ffff << (i+1)) ^ {64{!pin}};
                #1;
                if (samples !== ({64{!pin}} & mask)) $fatal(1, "early %d %h", i, samples);
                @(posedge wordclk); #1;
                if (samples !== (expected & mask)) $fatal(1, "bin %d saw %h expected %h",i,samples,expected);
                @(posedge wordclk); #1;
                if (samples !== ({64{pin}} & mask)) $fatal(1, "late %d %h", i, samples);
            end
          end
          $display("PASS: OSIDES%0d both polarities, all positions", width);
        end
        $finish;
    end
endmodule
