`timescale 1ps/1ps
// Integer periods keep both domains at exactly the same frequency.
// Sweep the unknown phase over a tick, including near-coincident clocks.
module tb_transfer;
    GSR GSR(.GSRI(1'b1));
    bit fast14, clk_f, locked, pin;
    wire word14;
    always #50 fast14=!fast14;
    CLKDIV #(.DIV_MODE("7")) div (.CLKOUT(word14), .HCLKIN(fast14),
        .RESETN(locked), .CALIB(1'b0));
    bit [63:0] cnt_f = -47;
    always @(posedge clk_f) cnt_f <= cnt_f + 1;
    wire [13:0] q;
    wire [41:0] words;
    wire valid14,hit,ambiguous,falling;
    wire [5:0] bin;
    wire [63:0] tick;
    word_transfer bridge (.word14, .clk_f, .locked, .data({~q,q,q}),
                          .result(words), .valid(valid14));
    reference_input_lane dut (.samples(words[13:0]), .*);
    // An independent sequence marks every word, including wraps and
    // the first accepted slot after re-lock. Never inspect startup reads.
    bit [41:0] sent, received;
    wire [41:0] out;
    wire ready;
    word_transfer stream (.word14, .clk_f, .locked, .data(sent),
                          .result(out), .valid(ready));
    always @(posedge word14 or negedge locked)
        if (!locked) sent <= 0;
        else sent <= sent + 42'h32ab5a7453;
    always @(posedge clk_f or negedge locked)
        if (!locked) received <= 0;
        else if (ready) begin
            #1;
            if (out !== received) $fatal(1,"word order %h vs %h",out,received);
            received <= received + 42'h32ab5a7453;
        end
    int hits=0,expected[14],fd;
    always @(negedge clk_f) begin
        if (hit) hits++;
        if (ambiguous) $fatal(1,"unexpected double edge");
        if (hit && (words[27:14] !== words[13:0] || words[41:28] !== ~words[13:0]))
            $fatal(1,"word corruption");
    end
    initial begin
        reg [63:0] target;
        fd=$fopen("indices","r");
        repeat(18) @(posedge word14);
        for (int i=0;i<14;i++)
            if ($fscanf(fd,"%d",expected[i])!=1) $fatal(1,"missing index");
        for (int k=0;k<14;k++) repeat (2) begin
            @(posedge word14);
            target=cnt_f+1;
            #(k*50+25) pin=!pin;
            repeat (8) @(posedge word14);
            @(posedge clk_f); #1;
            if ({hit,falling,ambiguous,bin,tick} !== {1'b1,!pin,1'b0,expected[k][5:0],target})
                $fatal(1,"bin %d tick %h got %d %h %b%b%b",k,target,bin,tick,hit,falling,ambiguous);
            repeat(2) @(posedge clk_f);
        end
        if (hits!=28) $fatal(1,"wrong count");
        @(negedge clk_f); locked=0; #4;
        if (hit || valid14) $fatal(1,"stale event");
        repeat(7) @(negedge clk_f);
        #43 locked=1;
        repeat(40) @(negedge clk_f);
        if (!valid14 || hits!=28) $fatal(1,"bad restart");
        @(posedge word14); #25 pin=1;
        repeat(13) @(negedge clk_f);
        if (hits!=29) $fatal(1,"missing edge on restart");
        $finish;
    end
    initial begin
        int phase;
        if (!$value$plusargs("phase=%d",phase)) $fatal;
        #520 locked=1;
        @(posedge word14);
        #(phase) clk_f=1;
        forever #350 clk_f=!clk_f;
    end
    initial #500000 $fatal(1,"clock timeout");
endmodule
