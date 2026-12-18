// NOW_LO waits for a fresh counter sample. A timed-out request may
// still complete, but cannot supply the next read.
module ts_snapshot #(parameter int NOW_TO = 256) (
    input logic clk_s, clk_f, rst_s_n, clk_busy, clear, rd_now,
    input logic [63:0] tick,
    output logic avs_waitrequest, now_bad,
    output logic [31:0] now_lo, now_hi
);
    logic           snap_req_s = 1'b0;    // never reset: the fast side follows its level
    logic           snap_m1 = 1'b0, snap_f = 1'b0;
    logic [63:0]    now_f = '0;
    logic           snap_ack_f = 1'b0;
    always_ff @(posedge clk_f) begin
        snap_m1 <= snap_req_s; snap_f <= snap_m1;
        // The snapshot: the acknowledgement follows the request's level, so the two can be
        // out of step only while a snapshot is in flight.
        if (snap_f != snap_ack_f) begin
            now_f      <= tick;
            snap_ack_f <= snap_f;
        end
    end
    logic           snap_ack_m1 = 1'b0, snap_ack_s = 1'b0;
    logic [31:0] now_s;
    initial now_bad = 1'b0;
    logic        snap_busy;
    localparam int NTW = $clog2(NOW_TO + 1);
    logic [NTW-1:0] now_w = '0;           // clocks the NOW_LO read under way has waited
    wire now_ok = snap_busy && snap_ack_s == snap_req_s;   // the snapshot is in
    wire now_to = 32'(now_w) >= NOW_TO;                     // given up
    assign avs_waitrequest = rd_now && !now_ok && !now_to;
    assign now_lo = now_to ? '0 : now_f[31:0];
    assign now_hi = now_s;

    always_ff @(posedge clk_s) begin
        snap_ack_m1 <= snap_ack_f; snap_ack_s <= snap_ack_m1;
        // The counter snapshot for NOW_LO: started only when the last one is in (after a
        // timeout one may still be on its way) and no switch is under way; given up after
        // NOW_TO clocks.
        now_w <= (rd_now && !now_ok && !now_to) ? now_w + 1'b1 : '0;
        if (rd_now && now_to) begin
            now_s     <= '0;
            now_bad   <= 1'b1;
            snap_busy <= 1'b0;
        end else if (rd_now && now_ok) begin
            now_s     <= now_f[63:32];
            snap_busy <= 1'b0;
        end else if (rd_now && rst_s_n && !snap_busy && !clk_busy && snap_ack_s == snap_req_s) begin
            snap_req_s <= ~snap_req_s;
            snap_busy  <= 1'b1;
        end
        if (clear || !rst_s_n) now_bad <= 1'b0;
        if (!rst_s_n) begin
            now_s <= '0;
            snap_busy <= 1'b0;
            now_w <= '0;
        end
    end
endmodule
