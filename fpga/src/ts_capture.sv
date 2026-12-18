// Select edges and hold each record unchanged until its request has
// been acknowledged. The two sides of a toggle must survive bus reset.
module ts_capture #(
    parameter int NCH = 1, DIV_W = 24,
    parameter logic [NCH-1:0] PRE = '0
) (
    input logic clk_f, clk_s,
    input logic [NCH-1:0] en_s, fall_s, ack_s, hit, falling,
    input logic [DIV_W-1:0] div_s [NCH],
    input logic [61:0] tick,
    input logic [1:0] phase [NCH],
    output logic [63:0] ts_f [NCH],
    output logic [NCH-1:0] edg_f, req_s, miss
);
    initial begin edg_f = '0; req_s = '0; end
    // Signals from the system side, synchronised.
    logic [NCH-1:0] en_m1 = '0, en_f = '0;
    logic [NCH-1:0] fall_m1 = '0, fall_f = '0;
    logic [NCH-1:0] ack_m1 = '0, ack_f = '0;
    // Per channel: edge detect, held timestamp.
    logic [NCH-1:0] req_f = '0;           // toggles when a timestamp is captured
    logic [NCH-1:0] miss_f = '0;          // toggles when an edge is missed
    logic [DIV_W-1:0] pre_f [NCH];        // edges still to pass before the next timestamp
    initial for (int i = 0; i < NCH; i++) pre_f[i] = '0;

    always_ff @(posedge clk_f) begin
        en_m1  <= en_s;   en_f  <= en_m1;
        fall_m1 <= fall_s; fall_f <= fall_m1;
        ack_m1 <= ack_s;  ack_f <= ack_m1;
        for (int i = 0; i < NCH; i++) begin
            if (hit[i] && (falling[i] ? fall_f[i] : en_f[i])) begin
                if (!PRE[i] || pre_f[i] == '0) begin
                    if (req_f[i] == ack_f[i]) begin
                        ts_f[i]  <= {tick, phase[i]};
                        edg_f[i] <= falling[i];
                        req_f[i] <= ~req_f[i];
                    end else begin
                        miss_f[i] <= ~miss_f[i];
                    end
                    if (PRE[i]) pre_f[i] <= div_s[i];    // held still while the channel is enabled
                end else
                    pre_f[i] <= pre_f[i] - 1'b1;
            end else if (!en_f[i] && !fall_f[i])
                pre_f[i] <= '0;
        end
    end

    logic [NCH-1:0] req_m1 = '0;
    logic [NCH-1:0] miss_m1 = '0, miss_m2 = '0, miss_s = '0;
    always_ff @(posedge clk_s) begin
        req_m1 <= req_f;  req_s <= req_m1;
        miss_m1 <= miss_f; miss_m2 <= miss_m1; miss_s <= miss_m2;
    end
    assign miss = miss_s ^ miss_m2;
endmodule
