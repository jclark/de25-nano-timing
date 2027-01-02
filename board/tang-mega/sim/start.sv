`timescale 1ps/1ps
module start;
    localparam integer LANES = 16;
    GSR GSR(.GSRI(1'b1));
    bit reference, clk, pin;
    wire clk_f, fast, locked;
    always #10000 reference = !reference;
    always #5000 clk = !clk;
    dock_clock clocks (.*);
    wire raw_lock = clocks.raw_lock;
    integer age=0;
    bit stopping;
    always @(posedge clk or negedge raw_lock)
        if (!raw_lock) begin age<=0; stopping<=age==8; end
        else if (age<8) begin age<=age+1; stopping<=0; end
    // The vendor model briefly produces X on its first internal cycle in reset.
    always @(negedge clk)
        if (locked !== (age>=4)) $fatal(1,"lock age %d",age);
    always @(posedge locked) if (fast!==0) $fatal(1,"live FCLK at reset release");
    always @(fast) begin
        if (locked && $isunknown(fast)) $fatal(1,"unknown after lock");
        if (fast===1 && !stopping && (!locked || age!=8)) $fatal(1,"early FCLK %d", age);
    end
    bit [63:0] cnt_f;
    always @(posedge clk_f) cnt_f<=cnt_f+1;
    wire [LANES-1:0] hit;
    wire [3:0] bin [LANES];
    wire [63:0] tick [LANES];
    wire [LANES-1:0] falling, ambiguous;
    for (genvar i=0; i<LANES; i++) begin: ch
        wire delayed;
        assign #(250+i*350) delayed=locked;
        ts_ides14 lane(.fast, .clk_f, .locked(delayed), .pin, .cnt_f,
            .hit(hit[i]), .bin(bin[i]), .tick(tick[i]), .falling(falling[i]), .ambiguous(ambiguous[i]));
    end
    initial #100000000 $fatal(1,"clock startup timeout");
    initial begin
        for (int trial=0; trial<4; trial++) begin
            repeat (16) begin
                @(posedge clk_f);
                if (hit !== 0 || ambiguous !== 0) $fatal(1,"stale event during startup");
            end
            // Alternate the idle level across restarts. The extra edge
            // also reverses the polarity exercised in each bin.
            for (int n=0;n<15;n++) begin
                int k;
                k = n % 14;
                @(posedge clk_f);
                #(k*714+357) pin=!pin;
                repeat(4) @(posedge clk_f);
                #1;
                if (hit!=='1 || ambiguous!==0) $fatal(1,"missing edge %d %b", k, hit);
                for (int j=0;j<LANES;j++)
                    if (bin[j]!==k[3:0] || tick[j]!==cnt_f-4 || falling[j]!==!pin)
                        $fatal(1,"lane %d expected %d got %d tick %d count %d", j,k,bin[j],tick[j],cnt_f);
            end
            // Stop with the last hit still registered. The monitor must
            // see the loss even when it falls between register clocks.
            // Leave the entire unlock pulse between two system edges.
            if (($time + 5000) % 10000 >= 7500) begin
                @(posedge clk);
                #100;
            end
            if (hit !== '1) $fatal(1,"lost test stimulus before stop");
            force clocks.raw_lock=0;
            #2000 release clocks.raw_lock;
            #100;
            if (locked!==0 || raw_lock!==1 || age!=0) $fatal(1,"missed brief loss");
            // Slowest lane sees the stretched reset after 5500 ps.
            #4000;
            if (hit!==0 || ambiguous!==0) $fatal(1,"stale event after reset");
        end
        $display("PASS PLL startup, brief loss, relock and sixteen skewed lane resets");
        $finish;
    end
endmodule
