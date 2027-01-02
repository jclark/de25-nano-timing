// Gowin DW0 is in the highest lane. Normalize a single-word memory
// request to a three-DWORD header for the LitePCIe completer.
module ts_pcie_rx (
    input logic clk, reset, ready, sop, eop,
    input logic [7:0] lanes, err,
    input logic [5:0] bar,
    // Upper address bits were decoded by the 1 MiB BAR comparator.
    // A one-word transfer ends at or before lane 4.
    /* verilator lint_off UNUSEDSIGNAL */
    input logic [255:0] rx,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic blocked, valid,
    output logic [127:0] packet
);
    wire [31:0] header = rx[255:224];
    wire wide = header[29];
    wire wr = header[30];
    wire [7:0] expected = wide ? (wr ? 8'hf8 : 8'hf0) : (wr ? 8'hf0 : 8'he0);
    // Allow TC and the two ordinary attribute bits. Reject poison,
    // digest, processing hints, address translation and tags wider than eight bits.
    wire accept = sop && eop && err == 0 && lanes == expected &&
                  (header & 32'h9f8f_cfff) == 1;
    wire [19:0] addr = wide ? rx[147:128] : rx[179:160];
    wire supported = bar == 1 && addr[19:9] == 0 && addr[1:0] == 0 &&
                     rx[199:192] == 8'h0f;

    logic full, store;
    logic [31:0] data, requester;
    logic [7:0] word_index;
    logic [2:0] tc;
    logic [1:0] attr;
    assign blocked = reset || full;
    assign valid = !reset && full;
    assign packet = {data, 22'b0, word_index, 2'b0, requester,
                     1'b0, store, 7'b0, tc, 6'b0, attr, 12'd1};
    always_ff @(posedge clk) begin
        if (reset) full <= 0;
        else if (full) full <= !ready;
        else if (accept) begin
            full <= 1;
            data <= wide ? rx[127:96] : rx[159:128];
            // Route unsupported accesses to an inert page with the same
            // completion lower address. Preserve bit 9 through AXI.
            word_index <= supported ? addr[9:2] : {3'b100,addr[6:2]};
            requester <= rx[223:192];
            store <= wr;
            tc <= header[22:20];
            attr <= header[13:12];
        end
    end
endmodule
