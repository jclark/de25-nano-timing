// Arbitrate held records on clk_s. Return the old head on pop even
// when accepting another record. CLEAR also discards that insertion.
module ts_fifo #(
    parameter int NCH = 1, FIFO_AW = 6, BIN_W = 2
) (
    input logic clk_s, rst_s_n, clear, clk_busy, resync, rd_evt,
    input logic [NCH-1:0] req_s, edg_f,
    input logic [3:0] miss [NCH],
    input logic [64+BIN_W-1:0] ts_f [NCH],
    output logic [NCH-1:0] ack_s,
    output logic [7:0] missed [NCH],
    output logic [FIFO_AW:0] level,
    output logic empty,
    output logic [31:0] evt,
    output logic [63:0] evt_ts
);
    initial ack_s = '0;
    localparam int CW = (NCH > 1) ? $clog2(NCH) : 1;
    localparam int TW = 64 + BIN_W;
    // FIFO of {channel, edge, timestamp}.
    localparam int DEPTH = 1 << FIFO_AW;
    logic [CW+TW:0]    fifo_mem [DEPTH];
    logic [FIFO_AW:0]  wp, rp;
    assign level = wp - rp;
    wire               full  = level[FIFO_AW];
    assign empty = (level == '0);

    // Start just after the last grant. Wrap to the low channels only
    // when no request remains in the suffix starting at first.
    logic [CW-1:0] first = '0;
    wire [NCH-1:0] pending = req_s ^ ack_s;
    wire [NCH-1:0] suffix = pending & ({NCH{1'b1}} << first);
    wire [NCH-1:0] eligible = |suffix ? suffix : pending;
    logic [CW-1:0] take_ch;
    always_comb begin
        take_ch = '0;
        for (int i = NCH - 1; i >= 0; i--)
            if (eligible[i]) take_ch = CW'(i);
    end

    wire [CW+TW:0] head = fifo_mem[rp[FIFO_AW-1:0]];
    wire         take_ok = |pending && !full && !clk_busy;
    // A stall consumes no turn. CLEAR discards a simultaneous grant.
    always_ff @(posedge clk_s) begin
        if (!rst_s_n || clear || resync)
            first <= '0;
        else if (take_ok)
            first <= take_ch == CW'(NCH - 1) ? '0 : take_ch + 1'b1;
    end
    always_ff @(posedge clk_s) begin
        // Take one waiting timestamp per clock (ts_f and edg_f are stable: they are not
        // changed again until this side's ack reaches the fast side).
        if (take_ok) begin
            fifo_mem[wp[FIFO_AW-1:0]] <= {take_ch, edg_f[take_ch], ts_f[take_ch]};
            ack_s[take_ch] <= ~ack_s[take_ch];
        end
        if (resync) begin
            ack_s  <= req_s;                  // dropped: counted as missed below
        end
        if (!rst_s_n) begin
            wp <= '0; rp <= '0;
            evt_ts <= '0;
            for (int i = 0; i < NCH; i++) missed[i] <= '0;
        end else begin
            if (take_ok) wp <= wp + 1'b1;
            if (rd_evt && !empty) begin
                evt_ts <= head[63:0];
                rp <= rp + 1'b1;
            end
            for (int i = 0; i < NCH; i++)             // wraps; a drop at the resync is a miss
                missed[i] <= missed[i] + 8'(miss[i])
                                       + 8'(resync && req_s[i] != ack_s[i]);
            if (clear) begin
                rp <= wp + {{FIFO_AW{1'b0}}, take_ok};
                for (int i = 0; i < NCH; i++) missed[i] <= '0;
            end
        end
    end

    assign evt = empty ? 32'd0 : {1'b1, head[TW], 6'd0, 8'(head[CW+TW:TW+1]),
                                  16'(head[TW-1:64])};
endmodule
