// One formal step per ideal sampling instant. The resolved input at
// each instant is arbitrary. Compare the actual four samplers and
// decoder with an independent serial history, once the pipeline fills.
// The tick origin is arbitrary, including at 64-bit wrap.
module decode_fv (input logic [3:0] sample);
    logic [1:0] phase;
    logic [13:0] pad;
    fv_step u_phase (.d({14'd0, phase + 2'd1}), .q({pad, phase}));
    wire clk_f = ^phase;       // 00 -> 01
    wire clk_f90 = phase[1];   // 01 -> 10
    // Two interleaved groups, with independent inputs and a shared counter.
    logic [3:0] hit, falling;
    logic [63:0] cnt, tick [4];
    logic [1:0] bin [4];
    logic [5:0] ready = 0;
    ts_fourphase #(.NCH(4), .CAP_B(32'hA)) dut (
        .clk_f, .clk_f90, .clk_a0(clk_f), .clk_a90(clk_f90),
        .sample_in(sample), .cnt_f(cnt), .hit, .falling, .tick, .bin);
    always_ff @(posedge clk_f) begin
        ready <= {ready[4:0], 1'b1};
        cnt <= cnt + 1;
    end

    for (genvar i = 0; i < 4; i++) begin : channel
        logic [31:0] past;
        fv_step u_new (.d({past[14:0], sample[i]}), .q(past[15:0]));
        fv_step u_old (.d(past[30:15]), .q(past[31:16]));
        // A transition at phase 0 ends the prior tick.
        wire [3:0] changes = past[20:17] ^ past[19:16];
        always_ff @(posedge clk_f) if (&ready) begin
            Alignment: assert ({dut.u_decode.last_f[i], dut.u_decode.v2[i][0],
                                dut.u_decode.v2[i][1], dut.u_decode.v2[i][2],
                                dut.u_decode.v2[i][3]} == past[20:16]);
            if ($onehot0(changes)) begin
                Detect: assert (hit[i] == (|changes));
                if (hit[i]) begin
                    Direction: assert (falling[i] == past[20]);
                    Interval: assert (tick[i] == cnt - (changes[3] ? 64'd5 : 64'd4));
                    Bin: assert (changes == (4'b1000 >> (bin[i] + 2'd1)));
                    C_borrow: cover (falling[i] && bin[i] == 3 && tick[i] == '1);
                    C_rise: cover (!falling[i] && bin[i] == 1);
                end
            end
        end
    end
endmodule
