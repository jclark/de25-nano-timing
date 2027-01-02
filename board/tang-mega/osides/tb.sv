`timescale 1ps/1ps
module tb;
    GSR GSR(.GSRI(1'b1));
    bit clk,reference,pin;
    wire clk_f,locked,fast,qp,n,qn,fast14,word14;
    always #5000 clk=!clk;
    always #10000 reference=!reference;
    dock_clock clocks(.*);
    bit [63:0] cnt_f = -24;
    always @(posedge clk_f) cnt_f <= cnt_f+1;
    wire hit, falling, ambiguous, ch, cf, ca;
    wire [63:0] tick,ct;
    wire [5:0] bin,cb;
    fine_input fine(.*);
    standard_input coarse(.hit(ch),.falling(cf),.ambiguous(ca),.tick(ct),.bin(cb),.*);
    reg [63:0] q;
    wire dh,dm,df;
    wire [5:0] db;
    wire [63:0] dt;
    osides_align raw(.hit(dh),.ambiguous(dm),.falling(df),.bin(db),.tick(dt),.*);
    integer hits=0,coarse_hits=0,events=0;
    always @(negedge clk_f) begin
        if (hit || ambiguous) hits++;
        if (ch || ca) coarse_hits++;
        if (dh || dm) events++;
    end

    initial begin
        integer fd, k, pol;
        reg [63:0] a,b,c,t;
        fd=$fopen("grid","r");
        #1000 pin=1; #2000 pin=0;
        wait(locked);
        repeat(12) @(negedge clk_f);
        for (int i=0;i<64;i++) repeat(2) begin
            @(posedge clk_f); t=cnt_f+1;
            #(i*10000/64+70) pin=!pin;
            repeat(6) @(posedge clk_f); #1;
            if ({hit,falling,ambiguous,bin,tick} !== {1'b1,!pin,1'b0,i[5:0],t})
                $fatal(1,"fine %d expected %h got %b %d %h",i,t,hit,bin,tick);
            if ({ch,cf,ca,cb,ct} !== {1'b1,!pin,1'b0,i[5:3],3'd4,t})
                $fatal(1,"coarse %d expected %h got %b %d %h",i,t,ch,cb,ct);
        end
        repeat(256) begin
            if ($fscanf(fd,"%d %d %d %d %d",a,b,c,k,pol)!=5) $fatal(1,"missing vector");
            @(negedge clk_f); q=a; t=cnt_f-1;
            @(negedge clk_f); q=b;
            @(negedge clk_f); q=c;
            repeat(3) @(negedge clk_f);
            if ({dh,dm,df,db,dt} !== {1'b1,1'b0,pol[0],k[5:0],t})
                $fatal(1,"grid %d expected %h got %b %d %h",k,t,dh,db,dt);
        end
        repeat (5) @(negedge clk_f);
        if(hits!=128 || coarse_hits!=128 || events!=256) $fatal(1,"counts %d %d %d",hits,coarse_hits,events);
        repeat(60) begin
            if ($fscanf(fd,"%d %d %d %d %d",a,b,c,k,pol)!=5) $fatal(1,"missing pulse");
            @(negedge clk_f); q=a;
            @(negedge clk_f); q=b;
            @(negedge clk_f); q=c;
            repeat(3) @(negedge clk_f);
            if ({dh,dm} !== 2'b01) $fatal(1,"double edge %d",k);
        end
        $fclose(fd);
        // Lose lock with a hit in both output registers. Leave pin high
        // through restart, then time the first falling edge.
        @(posedge clk_f); #70 pin=1;
        repeat(6) @(posedge clk_f); #1;
        if ({hit,ch} !== 2'b11) $fatal(1,"missing pre-stop event");
        force clocks.lock2=0;
        #2000 release clocks.lock2;
        #100;
        if ({locked,hit,ch,ambiguous,ca} !== 0) $fatal(1,"stale event at reset");
        wait(locked);
        repeat(16) begin
            @(posedge clk_f);
            if ({hit,ch,ambiguous,ca} !== 0) $fatal(1,"stale event on restart");
        end
        t=cnt_f+1;
        #70 pin=0;
        repeat(6) @(posedge clk_f); #1;
        if ({hit,falling,ambiguous,bin,tick} !== {3'b110,6'd0,t} ||
            {ch,cf,ca,cb,ct} !== {3'b110,6'd4,t}) $fatal(1,"relock alignment");
        $display("PASS 128 clocked edges per sampler, 256 clean and bubble vectors, 60 double edges, relock");
        $finish;
    end
    initial #200000000 $fatal(1,"clock timeout");
endmodule
