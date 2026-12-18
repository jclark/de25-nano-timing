// One formal step per ideal sampling instant. The resolved input at
// each instant is arbitrary. Compare the actual four samplers and
// decoder with an independent serial history, once the pipeline fills.
// The tick origin is arbitrary, including at 64-bit wrap.
module decode_fv (input logic sample);
    logic [1:0] phase;
    logic [13:0] pad;
    fv_step u_phase (.d({14'd0, phase + 2'd1}), .q({pad, phase}));
    wire clk_f = ^phase;       // 00 -> 01
    wire clk_f90 = phase[1];   // 01 -> 10
    logic [31:0] past;
    fv_step u_new (.d({past[14:0], sample}), .q(past[15:0]));
    fv_step u_old (.d(past[30:15]), .q(past[31:16]));

    logic a0, a1, a2, a3, hit, falling;
    logic [63:0] cnt, tick [1];
    logic [1:0] bin [1];
    logic [5:0] ready = 0;
    ts_capv #(.N(1)) capture (
        .s0(clk_f), .s90(clk_f90), .d(sample),
        .q0(a0), .q1(a1), .q2(a2), .q3(a3));
    ts_decode #(.NCH(1)) dut (
        .clk_f, .clk_f90, .a0, .a1, .a2, .a3, .cnt_f(cnt),
        .hit, .falling, .tick, .bin);

    // The last sample of the previous period followed by the four
    // samples of this one. A transition at phase 0 ends the prior tick.
    wire [3:0] changes = past[20:17] ^ past[19:16];
    always_ff @(posedge clk_f) begin
        ready <= {ready[4:0], 1'b1};
        cnt <= cnt + 1;
        if (&ready) begin
            Alignment: assert ({dut.last_f, dut.v2[0][0], dut.v2[0][1],
                                dut.v2[0][2], dut.v2[0][3]} == past[20:16]);
            if ($onehot0(changes)) begin
                Detect: assert (hit == (|changes));
                if (hit) begin
                    Direction: assert (falling == past[20]);
                    Interval: assert (tick[0] == cnt - (changes[3] ? 64'd5 : 64'd4));
                    Bin: assert (changes == (4'b1000 >> (bin[0] + 2'd1)));
                    C_borrow: cover (falling && bin[0] == 3 && tick[0] == '1);
                    C_rise: cover (!falling && bin[0] == 1);
                end
            end
        end
    end
endmodule
