module tb_axi;
    bit clk, clk_f, reset_n, hit, stopped;
    bit [63:0] stamp;
    wire irq, pout;
    bit [7:0] s_axi_awaddr, s_axi_araddr;
    bit [31:0] s_axi_wdata;
    bit [3:0] s_axi_wstrb;
    bit s_axi_awvalid, s_axi_wvalid, s_axi_arvalid, s_axi_bready, s_axi_rready;
    wire s_axi_awready, s_axi_wready, s_axi_arready, s_axi_bvalid, s_axi_rvalid;
    wire [1:0] s_axi_bresp, s_axi_rresp;
    wire [31:0] s_axi_rdata;
    axi_target dut (.*);
    always #4 clk = !clk;
    always #1 if (!stopped) clk_f = !clk_f;
    initial #2000000 $fatal(1, "AXI watchdog");

    // Scoreboard at the two boundaries. No second accept while the
    // corresponding response is still waiting. Compare all four lanes.
    bit aw, w, ar, b, r, locked;
    bit [7:0] wa, ra;
    bit [31:0] data, result;
    bit [3:0] lanes;
    int reads, writes, waits, pops;
    always @(posedge clk) begin
        if (!reset_n) begin
            aw = 0; w = 0; ar = 0; b = 0; r = 0; locked = 0;
        end else begin
            if (s_axi_bvalid != b || s_axi_rvalid != r || s_axi_rresp != 0 ||
                s_axi_bresp != 0 || (r && result != s_axi_rdata))
                $fatal(1, "bad AXI response");
            if (s_axi_bready) b = 0;
            if (s_axi_rready) r = 0;
            if (dut.readdatavalid) begin
                if (r) $fatal(1, "overwrote R");
                r = 1; result = dut.readdata;
            end
            if (locked && !dut.read) $fatal(1, "displaced stalled read");
            if (dut.write) begin
                if (!aw || !w || b || dut.read || dut.address != wa ||
                    dut.writedata != data || dut.byteenable != lanes || dut.waitrequest)
                    $fatal(1, "wrong register write");
                aw = 0; w = 0; b = 1; writes++;
            end
            locked = dut.read && dut.waitrequest;
            if (dut.read) begin
                if (!ar || r || dut.address != ra) $fatal(1, "wrong register read");
                if (locked) waits++;
                else begin
                    ar = 0; reads++;
                    if (ra == 'h28) pops++;
                end
            end
            if (s_axi_awvalid && s_axi_awready) begin
                if (aw || b) $fatal(1, "overwrote AW");
                wa = s_axi_awaddr; aw = 1;
            end
            if (s_axi_wvalid && s_axi_wready) begin
                if (w || b) $fatal(1, "overwrote W");
                data = s_axi_wdata; lanes = s_axi_wstrb; w = 1;
            end
            if (s_axi_arvalid && s_axi_arready) begin
                if (ar || r) $fatal(1, "overwrote AR");
                ra = s_axi_araddr; ar = 1;
            end
        end
    end

    task automatic send_aw(input bit [7:0] addr);
        s_axi_awaddr = addr; s_axi_awvalid = 1;
        do @(posedge clk); while (!s_axi_awready);
        @(negedge clk); s_axi_awvalid = 0; s_axi_awaddr = ~addr;
    endtask
    task automatic send_w(input bit [31:0] value, input bit [3:0] mask);
        s_axi_wdata = value; s_axi_wstrb = mask; s_axi_wvalid = 1;
        do @(posedge clk); while (!s_axi_wready);
        @(negedge clk); s_axi_wvalid = 0; s_axi_wdata = ~value; s_axi_wstrb = ~mask;
    endtask
    task automatic send_ar(input bit [7:0] addr);
        s_axi_araddr = addr; s_axi_arvalid = 1;
        do @(posedge clk); while (!s_axi_arready);
        @(negedge clk); s_axi_arvalid = 0; s_axi_araddr = ~addr;
    endtask
    task automatic put(input bit [7:0] addr, input bit [31:0] value,
                       input bit [3:0] mask = 15);
        fork
            begin repeat ($urandom_range(4)) @(negedge clk); send_aw(addr); end
            begin repeat ($urandom_range(4)) @(negedge clk); send_w(value,mask); end
        join
        repeat ($urandom_range(8)) @(negedge clk);
        s_axi_bready = 1;
        do @(posedge clk); while (!s_axi_bvalid);
        @(negedge clk); s_axi_bready = 0;
    endtask
    task automatic response(output bit [31:0] value);
        repeat ($urandom_range(9)) @(negedge clk);
        s_axi_rready = 1;
        do @(posedge clk); while (!s_axi_rvalid);
        value = s_axi_rdata;
        @(negedge clk); s_axi_rready = 0;
    endtask
    task automatic check(input bit [7:0] addr, input bit [31:0] expected,
                         input bit [31:0] mask = '1);
        bit [31:0] value;
        send_ar(addr); response(value);
        if ((value & mask) !== expected)
            $fatal(1, "read %h got %h mask %h expected %h", addr, value, mask, expected);
    endtask
    task automatic emit_hit(input bit [63:0] t);
        @(negedge clk_f); hit = 1; stamp = t;
        @(negedge clk_f); hit = 0;
        repeat (8) @(negedge clk);
    endtask
    task automatic reset;
        reset_n = 0;
        repeat (3) @(negedge clk);
        reset_n = 1;
        repeat (12) @(negedge clk);
        check('h0c, 'h201, 'h281);
    endtask

    initial begin
        bit [31:0] value, expected, target;
        bit [3:0] mask;
        reset();
        check(0, 'h4d435431);
        send_aw('h14); check('h80, 2); reset();
        send_w(1, 15); check('h80, 2); reset();
        // Write while R is stalled, then discard both replies on reset.
        send_ar(0); send_aw('h10); send_w(1,15);
        repeat (5) @(negedge clk);
        if (!s_axi_rvalid || !s_axi_bvalid) $fatal(1, "responses missing");
        reset();
        stopped = 1;
        send_ar('h20); repeat (10) @(negedge clk);
        reset();
        // CLEAR completes behind NOW_LO even when neither response is taken.
        waits = 0;
        send_ar('h20); send_w(1,15); send_aw('h14);
        repeat (260) @(negedge clk);
        if (waits != 256 || !s_axi_bvalid || !s_axi_rvalid || s_axi_rdata != 0)
            $fatal(1, "timeout/priority failure");
        s_axi_bready = 1; @(negedge clk); s_axi_bready = 0;
        response(value);
        check('h0c, 1, 'h281);
        check('h20, 0); check('h24, 0); check('h0c, 'h81, 'h281);
        stopped = 0;
        put('h14, 1); check('h0c, 1, 'h281);
        target = dut.core.cnt_f[31:0];
        send_ar('h20); response(value);
        if (value < target || value > dut.core.cnt_f[31:0]) $fatal(1, "stale NOW");
        check('h24, 0);

        // Random channel skew, partial writes and simultaneous reads.
        expected = 0;
        repeat (500) begin
            mask = 4'($urandom); value = $urandom;
            fork
                begin put('h70, value, mask); end
                begin repeat ($urandom_range(6)) @(negedge clk); check('h80, 2); end
            join
            for (int j = 0; j < 4; j++)
                if (mask[j]) expected[j*8+:8] = value[j*8+:8];
            check('h70, expected);
        end
        put('h10, 1); put('h18, 1); check('h18, 1);
        emit_hit(64'h12345678_00000031);
        emit_hit(64'h3456789a_00000032);
        check('h0c, 'h20000, 'h1fff0000);
        send_ar('h28); repeat (25) @(negedge clk);
        if (!irq || pops != 1) $fatal(1, "EVT did not hold second record");
        response(value);
        if (value != 'h80006000) $fatal(1, "wrong first header");
        check('h2c, 'h31); check('h30, 'h12345678);
        check('h28, 'h8000a000); check('h2c, 'h32); check('h30, 'h3456789a);
        check('h0c, 1, 'h1fff0281);
        if (irq || pops != 2) $fatal(1, "wrong pop count");
        put('h18, 0); repeat (16) @(negedge clk);
        put('h98, 'h100); check('h98, 'h200);
        repeat (40) @(negedge clk); emit_hit(2);
        repeat (65536) @(negedge clk);
        check('h98, 0); put('h9c, 2); check('ha0, 0); // one edge is too few
        target = dut.core.cnt_f[31:0] + 800;
        put('h70, target); put('h74, 0); put('h78, 32); put('h7c, 0); put('h6c, 'h23);
        @(posedge pout);
        if (dut.core.cnt_f[31:0] != target) $fatal(1, "wrong pulse start");
        @(negedge pout);
        if (!irq || dut.core.cnt_f[31:0] != target + 32) $fatal(1, "wrong pulse end");
        check('h6c, 'h68, 'h68); put('h6c, 'h40); check('h6c, 0, 'h40);
        if (irq) $fatal(1, "interrupt remained asserted");
        // The switch cannot replace a held read, even with AW first.
        // Leave its external completion pending as the clock is stopped.
        put('h6c, 0);
        stopped = 1;
        waits = 0;
        send_ar('h20); send_aw('h34); send_w(1,15);
        response(value);
        if (value != 0 || waits != 256) $fatal(1, "CLKSEL displaced NOW");
        s_axi_bready = 1;
        do @(posedge clk); while (!s_axi_bvalid);
        @(negedge clk); s_axi_bready = 0;
        check('h34, 1);
        check('h0c, 'h82, 'h82);
        $display("AXI PASS: %0d reads, %0d writes", reads, writes);
        $finish;
    end
endmodule
