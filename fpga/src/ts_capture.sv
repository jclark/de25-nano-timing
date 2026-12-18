// Select edges and hold each record unchanged until its request has
// been acknowledged. The two sides of a toggle must survive bus reset.
module ts_capture #(
    parameter int NCH = 1, DIV_W = 24, BIN_W = 2,
    parameter logic [NCH-1:0] PRE = '0
) (
    input logic clk_f, clk_s, rst_s_n,
    input logic [NCH-1:0] en_s, fall_s, ack_s, hit, falling,
    input logic [DIV_W-1:0] div_s [NCH],
    input logic [63:0] tick [NCH],
    input logic [BIN_W-1:0] bin [NCH],
    output logic [64+BIN_W-1:0] ts_f [NCH],
    output logic [NCH-1:0] edg_f, req_s, idle,
    output logic [3:0] miss [NCH]
);
    initial begin edg_f = '0; req_s = '0; end
    // Signals from the system side, synchronised.
    logic [NCH-1:0] en_m1 = '0, en_f = '0;
    logic [NCH-1:0] fall_m1 = '0, fall_f = '0;
    logic [NCH-1:0] ack_m1 = '0, ack_f = '0;
    // Per channel: edge detect, held timestamp.
    logic [NCH-1:0] req_f = '0;           // toggles when a timestamp is captured
    // At most one miss per fast clock. The 100 MHz side samples a
    // 400 MHz producer. Four bits allow ample headroom for synchroniser
    // latency and skew. ts.sdc bounds skew below one fast period.
    logic [3:0] miss_f [NCH], gray_f [NCH];
    initial for (int i = 0; i < NCH; i++) begin
        miss_f[i] = '0;
        gray_f[i] = '0;
    end
    logic [DIV_W-1:0] pre_f [NCH];        // edges still to pass before the next timestamp
    initial for (int i = 0; i < NCH; i++) pre_f[i] = '0;

    always_ff @(posedge clk_f) begin
        en_m1  <= en_s;   en_f  <= en_m1;
        fall_m1 <= fall_s; fall_f <= fall_m1;
        ack_m1 <= ack_s;  ack_f <= ack_m1;
        for (int i = 0; i < NCH; i++) begin
            gray_f[i] <= miss_f[i] ^ (miss_f[i] >> 1);
            if (hit[i] && (falling[i] ? fall_f[i] : en_f[i])) begin
                if (!PRE[i] || pre_f[i] == '0) begin
                    if (req_f[i] == ack_f[i]) begin
                        ts_f[i]  <= {bin[i], tick[i]};
                        edg_f[i] <= falling[i];
                        req_f[i] <= ~req_f[i];
                    end else begin
                        miss_f[i] <= miss_f[i] + 4'd1;
                    end
                    if (PRE[i]) pre_f[i] <= div_s[i];    // held still while the channel is enabled
                end else
                    pre_f[i] <= pre_f[i] - 1'b1;
            end else if (!en_f[i] && !fall_f[i])
                pre_f[i] <= '0;
        end
    end

    logic [NCH-1:0] req_m1 = '0;
    logic [3:0] miss_m1 [NCH], miss_m2 [NCH], prev_s [NCH];
    for (genvar i = 0; i < NCH; i++) begin : g_miss
        wire [3:0] g = miss_m2[i];
        wire [3:0] value = {g[3], ^g[3:2], ^g[3:1], ^g};
        always_ff @(posedge clk_s) begin
            miss_m1[i] <= gray_f[i];
            miss_m2[i] <= miss_m1[i];
            prev_s[i] <= value;
        end
        assign miss[i] = value - prev_s[i];
    end

    // A shared round trip qualifies disable. Require a complete trip
    // starting after both mask bits were cleared, even for an enable
    // shorter than a round trip. Sample the fast masks after an extra
    // synchroniser stage so the divider has returned to its initial phase.
    logic ping_s = 0, ping_m1 = 0, ping_f = 0, pong_f = 0;
    logic pong_m1 = 0, pong_s = 0;
    logic [NCH-1:0] disabled_f = '0, seen_s = '0, idle_s = '0;
    always_ff @(posedge clk_f) begin
        ping_m1 <= ping_s;
        ping_f <= ping_m1;
        pong_f <= ping_f;
        if (ping_f != pong_f) disabled_f <= ~(en_f | fall_f);
    end

    wire [NCH-1:0] off_s = ~(en_s | fall_s);
    always_ff @(posedge clk_s) begin
        req_m1 <= req_f; req_s <= req_m1;
        pong_m1 <= pong_f;
        pong_s <= pong_m1;
        if (pong_s == ping_s) ping_s <= ~ping_s;
        if (!rst_s_n) begin
            seen_s <= '0;
            idle_s <= '0;
        end else if (pong_s == ping_s) begin
            seen_s <= off_s;
            idle_s <= off_s & seen_s & disabled_f;
        end else begin
            seen_s <= seen_s & off_s;
            idle_s <= idle_s & off_s;
        end
    end
    assign idle = idle_s & off_s;
endmodule
