`timescale 1ps/1ps
// Use the image's actual lane wiring up to the common sampler port.
module tb_bank;
    GSR GSR(.GSRI(1'b1));
    bit tlp_clk, sys_clk_p, serdes_refclk;
    wire pcie_linkup_r = 1;
    wire [4:0] tl_int_msinum;
    wire skew_pad;
    bit [7:0] pps;
    bit [1:0] osc;
    always #5000 tlp_clk = !tlp_clk;
    always #10000 sys_clk_p = !sys_clk_p;
    always #4999 serdes_refclk = !serdes_refclk;
    `include "bank.vh"
    assign mode = 0;
    bit [63:0] counter = -71;
    assign count = counter;
    always @(posedge count_clk) counter <= counter + 1;

    // Independent expectation for the fine inputs on J9 and J8.
    localparam bit [7:0] FINE = 8'b0110_0011;
    bit checking;
    int seen[11];
    bit [63:0] first[11];
    always @(negedge count_clk) begin
        if (checking && $isunknown(hit)) $fatal(1,"undefined event flags");
        for (int i=0; i<11; i++) if (hit[i]) begin
            if (falling[i] !== seen[i][0]) $fatal(1,"polarity %d",i);
            if (!seen[i]) first[i] = tick[i];
            if (tick[i] - first[i] !== 64'(seen[i]*5))
                $fatal(1,"interval %d edge %d tick %d",i,seen[i],tick[i]);
            if (i<8 && bin[i] !== (FINE[i] ? 6'd2 : 6'd4))
                $fatal(1,"PMOD bin %d on %d",bin[i],i);
            seen[i]++;
        end
    end
    initial begin
        for (int i=0; i<11; i++) seen[i]=0;
        // The vendor delay models update on a change of D.
        #1000 pps=255; #2000 pps=0;
        wait(locked);
        repeat(30) @(posedge count_clk);
        checking=1;
        for (int i=0; i<11; i++) begin
            @(posedge count_clk);
            #400;
            if (i<8) pps[i]=1;
            else if (i<10) osc[i-8]=1;
            else force skew_source.level=1;
            #50000;
            pps=0; osc=0;
            if (i==10) force skew_source.level=0;
            repeat(15) @(negedge count_clk);
            for (int j=0; j<11; j++)
                if (seen[j] != (i==j ? 2 : 0)) $fatal(1,"pin %d channel %d",i,j);
            seen[i]=0;
        end
        // A and B are both 10 MHz. Offset them by two complete ticks.
        @(posedge count_clk); #400;
        fork
            repeat(200) begin osc[0]=!osc[0]; #50000; end
            begin #20000; repeat(200) begin osc[1]=!osc[1]; #50000; end end
            begin pps='1; #50000; pps=0; end
        join
        repeat(15) @(negedge count_clk);
        for (int i=0; i<8; i++)
            if (seen[i]!=2 || first[i]!=first[0]) $fatal(1,"simultaneous PMOD %d",i);
        if (seen[8]!=200 || seen[9]!=200 || seen[10] || first[9]-first[8]!=2)
            $fatal(1,"oscillator counts or phase");
        $display("PASS all eleven inputs, simultaneous PMOD edges and two 10 MHz sources");
        $finish;
    end
    initial #100000000 $fatal(1,"timeout");
endmodule
