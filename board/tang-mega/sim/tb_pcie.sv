`timescale 1ns/1ps
module tb_pcie #(parameter integer N=17, BINS=14);
    bit clk, stopped, fast;
    localparam bit SKEW = N != 8, AUTO = N == 17;
    localparam EDGES = N < 16 ? 12 : 6;
    bit locked;
    bit rst=1;
`ifdef DIRECT
    bit clk_f;
    initial #22 locked=1;
    always #5 if (!stopped) clk_f=!clk_f;
`else
    wire clk_f;
    GSR GSR(.GSRI(1'b1));
    CLKDIV #(.DIV_MODE("7")) divider (.HCLKIN(fast), .CLKOUT(clk_f),
        .RESETN(locked), .CALIB(1'b0));
    initial #22 locked=1;
    always #0.714 if (!stopped) fast=!fast;
`endif
    always #5 clk = !clk;
    wire pout, rx_wait, tx_sop, tx_eop, int_req, int_status;
    wire [N-1:0] tin;
    wire [1:0] skew_mode;
    wire cal_run;
    bit cal_in;
    bit [N-1:0] stimulus;
`ifdef DIRECT
    bit [$clog2(BINS)-1:0] cal_bin;
    bit pulse;
    assign #0.3 tin = stimulus | {N{pout || pulse}};
`else
    assign #0.3 tin = stimulus | {N{pout}};
`endif
    bit [12:0] busdev=13'h25;
    bit [255:0] rx_data;
    wire [255:0] tx_data;
    bit [5:0] bar=1;
    bit rx_sop, rx_eop, tx_wait, int_ack;
    bit [7:0] rx_valid, rx_err;
    wire [7:0] tx_valid;
`ifdef NETLIST
    pcie_top dut (.*);
`else
    pcie_top #(.N(N), .BINS(BINS)) dut (.*);
`endif
    int interrupts, replies, reads;
    always @(posedge clk) begin
        if (int_req) interrupts++;
        if (tx_valid!=0 && !tx_wait) replies++;
    end
    function automatic [31:0] swap(input [31:0] v);
        swap = {v[7:0],v[15:8],v[23:16],v[31:24]};
    endfunction
    bit [31:0] corrupt_header;
    bit [7:0] corrupt_lanes;
    bit missing_start, missing_end;
    task automatic packet(input bit write, wide, input [19:0] off,
                          input [31:0] value, input [7:0] lanes);
        reg [95:0] h;
        begin
            h = {1'b0,write,wide,19'd0,10'd1,16'h35a8,reads[7:0],lanes,12'h84c,off};
            rx_data = wide ? {h[95:32],32'd7,h[31:0],swap(value),96'd0} :
                             {h,swap(value),128'd0};
            rx_valid = wide ? (write ? 8'hf8 : 8'hf0) : (write ? 8'hf0 : 8'he0);
            rx_data[255:224] ^= corrupt_header;
            rx_valid ^= corrupt_lanes;
            rx_sop=!missing_start; rx_eop=!missing_end;
            do @(posedge clk); while (rx_wait);
            @(negedge clk);
            rx_valid=0; rx_sop=0; rx_eop=0;
        end
    endtask
    task automatic wr(input [19:0] off, input [31:0] value);
        packet(1,off[2],off,value,15);
    endtask
    bit [7:0] enables=15;
    task automatic fetch(input [19:0] off, output [31:0] value);
        reg [95:0] h;
        begin
            reg [15:0] count;
            reg [1:0] first;
            reads++;
            count = 0;
            first = 0;
            for (int k=3; k>=0; k--) if (enables[k]) begin
                count++;
                first = k[1:0];
            end
            if (count==0) count=1;
            h = {32'h4a000001,busdev,3'd0,count,16'h35a8,reads[7:0],1'b0,off[6:2],first};
            tx_wait=1;
            packet(0,reads[0],off,0,enables);
            while (!tx_valid[7]) @(negedge clk);
            value = swap(tx_data[159:128]);
            repeat (4) begin
                if ({tx_sop,tx_eop,tx_valid,tx_data} !== {2'b11,8'hf0,h,swap(value),128'd0})
                    $fatal(1,"bad reply %h %h %h",off,h,tx_data);
                @(negedge clk);
            end
            tx_wait=0;
            @(negedge clk);
            if (reads!=replies) $fatal(1,"reply count");
        end
    endtask
    task automatic expect_word(input [19:0] off, input [31:0] value);
        reg [31:0] got;
        begin
            fetch(off,got);
            if (got!==value) $fatal(1,"at %h expected %h got %h",off,value,got);
        end
    endtask
    task automatic wait_done;
        reg [31:0] status;
        integer left;
        begin
            left=BINS*8+16; // One divider pass per bin for a manual table.
            do begin
                fetch('h98,status);
                left--;
            end while (status[9] && left!=0);
            if (status!=='h400) $fatal(1,"calibration %h", status);
        end
    endtask
    task automatic ack;
        begin int_ack=1; @(negedge clk); int_ack=0; end
    endtask
`ifdef DIRECT
    task automatic stress;
        reg [31:0] value;
        int missed, received;
        if (AUTO) begin
            // Feed each bin exactly 320 rising edges. Leave channel 1 live.
            wr('h18,2);
            wr('h98,'h100);
            expect_word('h98,'h200);
            if (!cal_run) $fatal(1,"missing burst");
            repeat (50) @(negedge clk);
            pulse=1; @(negedge clk); pulse=0;
            for (int k=0;k<BINS;k++) begin
                cal_bin=k[$clog2(BINS)-1:0];
                repeat (320) begin
                    cal_in=1; repeat (2) @(negedge clk);
                    cal_in=0; repeat (2) @(negedge clk);
                end
            end
            fetch('h28,value);
            if (value[31:16] !== 16'h8001) $fatal(1,"capture during calibration");
            expect_word('h28,0);
            repeat (51000) @(negedge clk);
            wait_done();
            if (cal_run) $fatal(1,"burst still active");
            for (int k=0;k<BINS;k++) begin
                wr('h9c,k);
                expect_word('ha0,320);
            end
        end

        // Simultaneous edges per channel exceed the FIFO and the
        // individual holding slots. Allow time for every handshake.
        wr('h18,(1<<N)-1); wr('h3c,(1<<N)-1);
        expect_word('h3c,(1<<N)-1);
        repeat (EDGES) begin
            repeat (48) @(negedge clk);
            pulse=!pulse;
        end
        repeat (48) @(negedge clk);
        expect_word(12,(64<<16)+'h101);
        missed=0;
        for (int k=0;k<(N+3)/4;k++) begin
            fetch(20'('h40+4*k),value);
            for (int j=0;j<4;j++) missed+=int'(value[8*j+:8]);
        end
        received=0;
        do begin
            fetch('h28,value);
            if (value[31]) received++;
        end while (value[31] && received<=EDGES*N);
        if (received!=64+N || received+missed!=EDGES*N)
            $fatal(1,"delivered %d missed %d",received,missed);
        wr('h18,0); wr('h3c,0); wr('h14,1);
        expect_word(12,'h101);
        $display("PASS saturation, %0d received, %0d missed",received,missed);
    endtask
`endif
    task automatic wait_idle(input [31:0] mask);
        reg [31:0] status;
        integer left;
        begin
            left=16;
            do begin
                fetch('h84,status);
                left--;
            end while (status!==mask && left!=0);
            if (status!==mask) $fatal(1,"IDLE timeout %h",status);
        end
    endtask
    // Real bridge, reduced periods. A missing source does not advance
    // its divider. A disable, unlike a gap, restarts its phase.
    task automatic measure;
        reg [31:0] hdr, t, first_tick;
        integer seen_mask;
        if (N == 11) begin
            wr('h8c,8); wr('h94,9999999); expect_word('h94,9999999);
            wr('h8c,9); wr('h94,9999); expect_word('h94,9999);
            wr('h8c,8); expect_word('h94,9999999);
            wr('h94,2); wr('h8c,9); wr('h94,4);
            wr('h18,'h301); expect_word('h18,'h301);
            wr('h94,0); expect_word('h94,4);
            @(negedge clk_f);
            for (int k=0;k<12;k++) begin
                stimulus=N'('h200 | (k==1 || k==2 ? 0 : 'h100) | (k==0 || k==5 ? 1 : 0));
                repeat (5) @(negedge clk_f);
                stimulus=0;
                repeat (5) @(negedge clk_f);
            end
            repeat (24) @(negedge clk);
            seen_mask=0;
            repeat (9) begin
                fetch('h28,hdr); fetch('h2c,t); expect_word('h30,0);
                if (seen_mask==0) first_tick=t;
                if (hdr[31:30] !== 2 || (t-first_tick)%10 != 0) $fatal(1,"bad measurement");
                case (hdr[23:16])
                    0: case (t-first_tick)
                        0: seen_mask |= 1;
                        50: seen_mask |= 2;
                        default: $fatal(1,"PPS tick");
                    endcase
                    8: case (t-first_tick)
                        0: seen_mask |= 4;
                        50: seen_mask |= 8;
                        80: seen_mask |= 16;
                        110: seen_mask |= 32;
                        default: $fatal(1,"oscillator A tick");
                    endcase
                    9: case (t-first_tick)
                        0: seen_mask |= 64;
                        50: seen_mask |= 128;
                        100: seen_mask |= 256;
                        default: $fatal(1,"oscillator B tick");
                    endcase
                    default: $fatal(1,"unexpected channel");
                endcase
            end
            if (seen_mask!=511) $fatal(1,"missing measurement");
            expect_word('h28,0); expect_word('h48,0);
            wr('h18,1); wait_idle((1<<N)-2);
            wr('h18,'h301); expect_word('h18,'h301);
            stimulus=N'('h300); repeat(5) @(negedge clk_f); stimulus=0;
            repeat(20) @(negedge clk);
            seen_mask=0;
            repeat(2) begin
                fetch('h28,hdr); seen_mask |= 1<<hdr[23:16];
            end
            if (seen_mask!='h300) $fatal(1,"restart");
            wr('h18,0); wait_idle((1<<N)-1);
            wr('h94,0); wr('h8c,8); wr('h94,0); expect_word('h94,0);
            $display("PASS independent dividers, gap and restart");
        end
    endtask
    initial #2000000 $fatal(1,"timeout after %d replies",replies);
    integer i, ch, seen;
    reg [31:0] v, target;
    time start;
    initial begin
        repeat (12) @(negedge clk); rst=0;
        expect_word(0,32'h4d435431);
        expect_word(4,(AUTO ? 32'hf00600 : SKEW ? 32'hb00600 : 32'h300600)+N);
        expect_word(8,100000000);
        expect_word('h60,0); expect_word('h64,0);
        expect_word('h68,N==11 ? 'h300 : 0);
        expect_word('h80,SKEW ? 3 : 2);
        expect_word('h1c,SKEW ? 1<<(N-1) : 0);
        expect_word('h100,32'h4d534931);
        expect_word('h104,1);
        for (i=0;i<4;i++) wr(20'('h110+4*i),32'hffffffff);
        expect_word('h110,32'h12345678);
        expect_word('h114,32'h91abcdef);
        expect_word('h118,32'h789abcde);
        expect_word('h11c,32'h00224466);
        expect_word('h120,0);
        expect_word('h108,0);
        for (i=0; i<=N; i++) begin
            wr('h8c,i);
            expect_word('h90,i==N ? 0 : (AUTO ? 'h10000 : 0)+BINS);
        end
        wr('h8c,0);
        expect_word('h80028,0);
        for (i=9;i<20;i++) begin
            wr((1<<i)|'h18,1);
            expect_word((1<<i)|'h100,0);
        end
        for (i=4;i<=16;i=i*4) begin
            bar=i[5:0]; wr('h18,1); expect_word(0,0);
        end
        bar=1;
        wr('h20218,1);
        wr('h19,1);
        wr('h30c,1);
        packet(1,0,'h108,1,1);
        expect_word('h108,0);
        packet(1,1,'h18,1,5);
        // A malformed write must never enable capture. Follow each
        // group with a real read to flush all preceding posted writes.
        for (i=0;i<32;i++) if ((32'h9f8fcfff & (1<<i)) != 0) begin
            corrupt_header = 1<<i;
            wr('h18,1);
        end
        corrupt_header=0;
        missing_start=1; wr('h18,1); missing_start=0;
        missing_end=1; wr('h18,1); missing_end=0;
        corrupt_lanes=1; wr('h18,1); corrupt_lanes=0;
        rx_err=1; wr('h18,1); rx_err=0;
        expect_word('h18,0);
        wr('h14,1); expect_word(12,'h101);
        // The qualified lock stays down across at least three host edges.
        locked=0; repeat(3) @(negedge clk); locked=1;
        repeat(16) @(negedge clk);
        expect_word(12,'h109);
        wr('h14,1); expect_word(12,'h101);
        wr('hbc,3); expect_word('hbc,SKEW ? 3 : 0);
        if (skew_mode !== (SKEW ? 2'd3 : 2'd0)) $fatal(1,"skew source");
        wr('h98,'h100); expect_word('h98,0);
        wr('hbc,0); expect_word('hbc,0);
        if (!AUTO) begin
            // Reject START alone and in combination with either table operation.
            for (i=0;i<4;i++) begin
                wr('h98,'h100 | (i<<11));
                expect_word('h98,0);
                if (cal_run) $fatal(1,"unexpected burst");
            end
        end
        expect_word('ha0,0);
        wr('h98,'h1000); expect_word('h98,0);
        for (i=0;i<BINS;i++) begin
            wr('h9c,i); wr('ha4,0); wr('ha8,i*10/BINS);
        end
        wr('h98,'h1000);
        wait_done(); expect_word('ha8,(BINS-1)*10/BINS);
        wr('h98,'h800); wait_done(); expect_word('ha8,9);
        stopped=1; start=$time; expect_word('h20,0);
        if ($time-start>10000) $fatal(1,"NOW bound");
        expect_word('h24,0); expect_word(12,'h181);
        stopped=0; repeat(20) @(negedge clk);
        wr('h14,1); expect_word(12,'h101);
        wr('h10c,1); expect_word('h10c,0);
        measure();
`ifdef DIRECT
        stress();
`endif
        wr('h18,(1<<N)-1); wr('h3c,(1<<N)-1);
        wr('h10,1); wr('h108,1);
        fetch('h20,v);
        if (v==0) $fatal(1,"snapshot");
        target=v+300;
        wr('h70,target); wr('h74,0); wr('h78,80); wr('h7c,0);
        wr('h6c,'h23);
        repeat(430) @(negedge clk);
        expect_word('h108,2);
        wr('h108,1); expect_word('h108,3);
        if (interrupts!=1) $fatal(1,"early resend");
        ack(); expect_word('h108,2);
        if (interrupts!=2) $fatal(1,"lost rearm");
        ack();
        wr('h6c,'h40);
        expect_word(12,(N<<17)+'h101);
        expect_word('h228,0);
        for (i=0; i<15; i++) begin
            enables=i[7:0];
            expect_word('h28,0);
        end
        enables=15;
        expect_word(12,(N<<17)+'h101);
        for (i=0;i<2;i++) begin
            seen=0;
            repeat(N) begin
                fetch('h28,v);
                ch=(v>>16)&255;
                if (v[31:30] !== {1'b1,i[0]} || ch>=N || seen[ch]) $fatal(1,"event %h",v);
`ifdef DIRECT
                if (BINS==64 && v[15:0]!==16'hfe00) $fatal(1,"bin 63 fraction %h",v);
`endif
                seen[ch]=1;
                fetch('h20,v);
                fetch('h2c,v);
                if (v!=target+80*i) $fatal(1,"tick %d target %d",v,target+80*i);
                expect_word('h30,0);
            end
        end
        expect_word('h28,0);
        wr('h108,1); expect_word('h108,1);
        // Link reset must cancel a stalled completion and an unacknowledged MSI.
        fetch('h20,v);
        wr('h70,v+200); wr('h6c,'h23);
        wait(int_status);
        tx_wait=1; packet(0,0,0,0,15);
        wait(tx_valid[7]);
        rst=1; repeat(8) @(negedge clk); rst=0; tx_wait=0;
        expect_word('h108,0); expect_word('h10c,0);
        $display("PASS channels=%d reads=%d replies=%d MSI=%d",N,reads,replies,interrupts);
        $finish;
    end
endmodule
