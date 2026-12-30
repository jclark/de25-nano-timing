// Single-beat CPU transactions. B may be posted by the upstream fabric.
// Count cycles to the host reply independently of register acceptance.
localparam bit [23:0] TS = 'h11000, LCD = 'h10400;
always #4 clk = !clk;
always #1 if (!stopped) clk_f = !clk_f;
int cycles, addresses, payloads, writes, pops, elapsed;
always @(posedge clk) begin
    cycles++;
    if (cycles > 30000) $fatal(1, "peripheral bus timeout");
    if (ts_csr_awvalid && ts_csr_awready) addresses++;
    if (ts_csr_wvalid && ts_csr_wready) payloads++;
    if (dut.write && !dut.waitrequest) writes++;
    if (dut.read && !dut.waitrequest && dut.address == 'h28) pops++;
end

task automatic put(input bit [23:0] addr, input bit [31:0] val,
                   input bit [3:0] mask = 15);
    cpu_awaddr = addr; cpu_awid = 8'($urandom);
    cpu_wdata = val; cpu_wstrb = mask;
    fork
        begin
            repeat ($urandom_range(2)) @(negedge clk);
            cpu_awvalid = 1;
            do @(posedge clk); while (!cpu_awready);
            @(negedge clk); cpu_awvalid = 0;
        end
        begin
            repeat ($urandom_range(2)) @(negedge clk);
            cpu_wvalid = 1;
            do @(posedge clk); while (!cpu_wready);
            @(negedge clk); cpu_wvalid = 0;
        end
    join
    cpu_bready = 1;
    do @(posedge clk); while (!cpu_bvalid);
    if (cpu_bid != cpu_awid || cpu_bresp) $fatal(1, "bad B at %x", addr);
    @(negedge clk); cpu_bready = 0;
endtask

task automatic request(input bit [23:0] addr, input bit [7:0] id);
    cpu_arid = id; cpu_araddr = addr; cpu_arvalid = 1;
    do @(posedge clk); while (!cpu_arready);
    @(negedge clk); cpu_arvalid = 0;
endtask

task automatic reply(input bit [7:0] id, input bit [31:0] expected, mask);
    cpu_rready = 1;
    do @(posedge clk); while (!cpu_rvalid);
    if (cpu_rid != id || !cpu_rlast || cpu_rresp || (cpu_rdata & mask) !== expected)
        $fatal(1, "R id %x expected %x, reply %x expected %x mask %x",
               cpu_rid, id, cpu_rdata, expected, mask);
    @(negedge clk); cpu_rready = 0;
endtask

task automatic check(input bit [23:0] addr, input bit [31:0] value,
                     input bit [31:0] mask = '1);
    bit [7:0] id;
    int start;
    id = 8'($urandom);
    start = cycles;
    request(addr, id);
    reply(id, value, mask);
    elapsed = cycles - start;
endtask

initial begin
    int stores, start, posted;
    bit [31:0] word;
    posted = 0;
    cpu_awlen = 0; cpu_awsize = 2; cpu_awburst = 1; cpu_awlock = 0;
    cpu_awcache = 0; cpu_awprot = 0; cpu_wlast = 1;
    cpu_arlen = 0; cpu_arsize = 2; cpu_arburst = 1; cpu_arlock = 0;
    cpu_arcache = 0; cpu_arprot = 0;
    cpu_awvalid = 0; cpu_wvalid = 0; cpu_bready = 0;
    cpu_arvalid = 0; cpu_rready = 0;
    repeat (8) @(negedge clk);
    reset_n = 1;
    repeat (24) @(negedge clk);
    check(TS, 'h4d435431);
    $display("ID read %0d system clocks", elapsed);
    check(TS+'h80, 2);
    check(TS+'hfc, 0);
    check(TS+'h0c, 'h201, 'h201);
    put(TS+'h14, 1);
    check(TS+'h0c, 1, 'h281);
`ifdef HDLCD
    // MCTC works before the memory controller releases the video reset.
    video_reset_n = 1;
    repeat (4) @(negedge clk);
`endif
    put(TS+'h70, 'h11223344);
    put(TS+'h70, 'hffeeddcc, 5);
    check(TS+'h70, 'h11ee33cc);
    // Issue STATUS immediately after B. Check the premise of Axi.readback
    // at the adapter and Memory.Load's order at the register port.
    repeat (64) begin
        word = $urandom;
        stores = writes + 1;
        put(TS+'h70, word);
        if (writes < stores) posted++;
        fork
            begin
                do @(posedge clk); while (!(ts_csr_arvalid && ts_csr_arready));
                @(negedge clk);
                if (addresses != stores || payloads != stores)
                    $fatal(1, "STATUS arrived before both write halves");
            end
            begin
                do @(posedge clk); while (!dut.read);
                if (dut.address != 'h0c || writes != stores)
                    $fatal(1, "STATUS overtook posted write");
            end
            begin check(TS+'h0c, 1, 'h281); end
        join
`ifdef HDLCD
        put(LCD+'h100, ~word);
        check(LCD+'h100, ~word);
`endif
        check(TS+'h70, word);
    end
    $display("%0d of 64 B responses preceded register acceptance", posted);
    put(TS+'h10, 1); put(TS+'h18, 1); check(TS+'h18, 1);
    stamp = 64'h12345678_87654321;
    @(negedge clk_f); hit = 1;
    @(negedge clk_f); hit = 0;
    repeat (12) @(negedge clk);
    if (!irq) $fatal(1, "missing MCTC IRQ");
`ifdef HDLCD
    check(LCD, 'h1cdc0100);
    if (video_irq) $fatal(1, "MCTC raised video IRQ");
    put(LCD+'h18, 1); check(LCD+'h18, 1);
    events = 1; @(negedge clk); events = 0;
    if (!video_irq || !irq) $fatal(1, "IRQs not independent");
`endif
    request(TS+'h28, 8'hbe);
    repeat (24) @(negedge clk);
    reply(8'hbe, 'h80006000, '1);
    if (irq || pops != 1) $fatal(1, "bad EVT side effect");
    check(TS+'h2c, stamp[31:0]); check(TS+'h30, stamp[63:32]);
    check(TS+'h0c, 1, 'h1fff0281);
`ifdef HDLCD
    if (!video_irq) $fatal(1, "EVT cleared HDLCD IRQ");
    put(LCD+'h14, 1); check(LCD+'h1c, 0);
    if (video_irq) $fatal(1, "HDLCD IRQ still set");
`endif
    stopped = 1;
    start = cycles;
    request(TS+'h20, 8'h42);
    fork
        begin
            reply(8'h42, 0, '1);
            elapsed = cycles - start;
            if (elapsed < 256 || elapsed > 1000) $fatal(1, "bad NOW timeout");
            $display("stopped NOW read %0d system clocks", elapsed);
        end
        begin
`ifdef HDLCD
            request(LCD, 8'h71);
`else
            request(TS, 8'h71);
`endif
        end
    join
`ifdef HDLCD
    reply(8'h71, 'h1cdc0100, '1);
`else
    reply(8'h71, 'h4d435431, '1);
`endif
    check(TS+'h0c, 'h81, 'h281);
    put(TS+'h14, 1); check(TS+'h0c, 1, 'h281);
    // Queue writes behind an already stalled NOW. The next read must
    // see the second value, including when both writes were posted.
    request(TS+'h20, 8'h4f);
    while (!dut.waitrequest) @(negedge clk);
    stores = writes + 2;
    fork
        begin reply(8'h4f, 0, '1); end
        begin
            put(TS+'h70, 'hdeadc0de);
            put(TS+'h70, 'h23456789);
        end
    join
    check(TS+'h70, 'h23456789);
    if (writes != stores) $fatal(1, "lost or duplicated posted write");
    check(TS+'h0c, 'h81, 'h281);
    put(TS+'h14, 1); check(TS+'h0c, 1, 'h281);
    stopped = 0;
    check(TS+'h20, 0, 0);
    $display("running NOW read %0d system clocks", elapsed);
    check(TS+'h0c, 1, 'h281);
    $display("Generated peripheral bus PASS");
    $finish;
end
