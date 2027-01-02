`timescale 1ns/1ps
module tb;
    bit wordclk, clk, rst=1, locked=1, ref10, feedback, rd, wr;
    bit [7:0] addr;
    bit [31:0] value;
    wire reply, send, pulse;
    wire [31:0] data;
    reg [63:0] samples = 64'hba123456f00d0000;
    always #5 wordclk = !wordclk;
    always #4 clk = !clk;
    always @(posedge wordclk) samples <= samples + 1'b1;
    loop_regs dut(.*);
    bit [1:0] mode;
    bit req;
    wire full, store, out, tick;
    wire [10:0] index;
    burst vec (.wordclk,.mode,.req,.ref10,.send(out),.pulse(tick),.full,.store,.index);
    task write(input [7:0] a, input [31:0] v);
        @(negedge clk); addr=a; value=v; wr=1;
        @(negedge clk); wr=0;
    endtask
    task read(input [7:0] a, input [31:0] expected);
        @(negedge clk); addr=a; rd=1;
        @(negedge clk); rd=0;
        if (!reply || data!==expected) $fatal(1,"addr %d got %h expected %h", a,data,expected);
    endtask
    integer fd, p, n, next, expected, phase;
    reg [63:0] want;
    initial begin
        fd=$fopen("vectors","r");
        repeat(8240) begin
            @(negedge wordclk);
            if ($fscanf(fd,"%d %d %d %d %d %d %d",mode,p,req,n,next,expected,phase)!=7)
                $fatal(1, "stimulus");
            if (p>99000 && n==0) vec.phase=p;
            ref10 = !p[0] ? 0 : 1;
            #1;
            if (vec.used!==n || vec.phase!==p || store!==(next>n)) $fatal(1,"state");
            @(posedge wordclk); #1;
            if (vec.used!==next || vec.phase!==phase || out!==expected[0]) $fatal(1,"step %d %d",mode,p);
        end
        rst=0;
        read(0,32'h4f534136);
        read(4,256);
        write(4,1);
        repeat (6) @(posedge wordclk);
        if(send!==ref10 || pulse!==0) $fatal(1,"source");
        write(4,5);
        wait(dut.store);
        @(negedge wordclk); want=dut.observed;
        wait(dut.done[2]);
        read(4,773);
        write(8,0);
        for (integer k=0;k<2048;k++) begin
            read(12,want[31:0]);
            read(16,want[63:32]);
            want=want+1;
        end
        read(8,0);
        write(4,0);
        wait(!dut.done[2]);
        write(4,2);
        wait(pulse);
        repeat(100) begin @(negedge wordclk); if(!send || !pulse) $fatal(1,"short pulse"); end
        @(negedge wordclk); if(send || pulse) $fatal(1,"long pulse");
        write(4,6);
        wait(dut.done[2]);
        read(4,774);
        rst=1;
        repeat (10) @(posedge wordclk);
        if(send || pulse || dut.done[2]) $fatal(1,"reset");
        $display("PASS: 8240 steps, all 2048 samples, wrap, pulse, rearm and reset");
        $finish;
    end
    initial #3000000 $fatal(1,"timeout");
endmodule
