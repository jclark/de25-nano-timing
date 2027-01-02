// Drive resolved sampler events at an accelerated rate. The packet test
// covers the actual bus, IDES14 and FIFO with shorter periods.
module prescale;
    bit clk_f, clk_s;
    bit rst_s_n;
    bit [2:0] fall_s=0;
    bit [2:0] en_s, ack_s, hit, falling;
    logic [23:0] div_s [3] = '{24'd0, 24'd9999999, 24'd9999};
    logic [63:0] tick [3];
    logic [3:0] bin [3];
    wire [67:0] ts_f [3];
    wire [2:0] edg_f, req_s, idle;
    wire [3:0] miss [3];
    ts_capture #(.NCH(3), .PRE(3'b110), .BIN_W(4)) dut (.*);

    int lost;
    task automatic cycle;
        #1; clk_s=1; clk_f=1;
        #1; clk_s=0; clk_f=0;
        lost+=int'(miss[2]);
    endtask

    initial begin

        bit [2:0] expected;
        lost=0;
        repeat(4) cycle();
        rst_s_n=1;
        repeat(32) cycle();
        if (idle!=7) $fatal(1,"idle");
        en_s=7;
        repeat(4) cycle();
        for (int n=0; n<=10000000; n++) begin
            hit={2'b11,n==0 || n==10000000};
            for (int i=0; i<3; i++) begin
                tick[i]=64'(n)*10+64'(i);
                bin[i]=4'((n+i)%14);
            end
            falling=0;
            cycle();
            hit=6;
            falling=6;
            cycle();
            hit=0;
            cycle();
            expected={n%10000==0 || (n>=10000 && n<=20000),n%10000000==0,n%10000000==0};
            if ((req_s^ack_s)!==expected || |edg_f) $fatal(1,"edge %d",n);
            for (int i=0;i<3;i++)
                if (i==2 && n>=10000 && n<=20000) begin
                    if (ts_f[i]!=={4'd6,64'd100002}) $fatal(1,"unstable");
                end else if (expected[i] && ts_f[i]!=={bin[i],tick[i]}) $fatal(1,"payload");
            // Withhold acknowledgement across the third selection.
            // Count exactly one loss, without shifting the following event.
            if (n<10000 || n>=20000) ack_s=req_s;
        end
        repeat(8) cycle();
        if (lost!=1 || miss[0]!=0 || miss[1]!=0) $fatal(1,"unexpected loss");
        $display("PASS 10000001 rising edges, original tick and bin, one forced miss");
        $finish;
    end
endmodule
