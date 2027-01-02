module pcie_fv(input logic clk, reset, ready, sop, eop,
               input logic [7:0] lanes, err,
               input logic [5:0] bar, input logic [255:0] rx);
    wire blocked, valid;
    wire [127:0] packet;
    ts_pcie_rx dut (.*);

    // Decode format, type, reserved fields and length independently.
    wire [31:0] h = rx[255:224];
    wire [19:0] addr = h[29] ? rx[147:128] : rx[179:160];
    wire [31:0] data = h[29] ? rx[127:96] : rx[159:128];
    wire [3:0] words = 4'd3 + h[29] + h[30];
    wire memory = !h[31] && h[28:24] == 0 && !h[23] && h[19:14] == 0 &&
                  h[11:10] == 0 && h[9:0] == 1;
    wire framed = sop && eop && !err && lanes == (8'hff << (8-words));
    wire live = bar == 1 && addr < 512 && !addr[1:0] && rx[199:192] == 15;
    logic past_valid = 0;
    always @(posedge clk) begin
        past_valid <= 1;
        assert(blocked == (valid || reset));
        if (reset) assert(!valid);
        if (past_valid && !reset) begin
            if ($past(blocked)) begin
                assert(valid == $past(valid && !ready));
                if (valid) assert(packet == $past(packet));
            end else begin
                assert(valid == $past(memory && framed));
                if (valid) begin
                    assert(packet[31:0] == $past({h[31:30],1'b0,h[28:0]}));
                    assert(packet[63:32] == $past(rx[223:192]));
                    assert(packet[127:96] == $past(data));
                    assert(packet[95:74] == 0 && packet[65:64] == 0);
                    assert(packet[70:66] == $past(addr[6:2]));
                    assert(packet[73] == !$past(live));
                    if (!packet[73]) assert(packet[95:64] == $past(addr));
                    cover(packet[73] && $past(addr == 20'h80028));
                    cover(!packet[73] && $past(h[29] && h[30] && addr == 20'h108));
                end
            end
            cover(valid && $past(valid && !ready) && ready);
        end
    end
endmodule
