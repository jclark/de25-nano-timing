// One global step per sampling instant. Independent resolved inputs,
// arbitrary tick origin and one serial reference history per channel.
module decode_fv #(parameter int N = 12) (input logic [3:0] sample);
    localparam int W = $clog2(N), WORDS = (7*N + 16)/16;
    // Return to phase zero even from an arbitrary induction state.
    logic [15:0] phase;
    fv_step u_phase (.d(phase >= N-1 ? 16'd0 : phase + 16'd1), .q(phase));
    wire [N/2-1:0] clocks;
    for (genvar k = 0; k < N/2; k++) begin : clock_gen
        assign clocks[k] = phase > k && phase <= k + N/2;
    end
    wire clk_f = clocks[0];

    logic [3:0] hit, falling;
    logic [63:0] cnt, tick [4];
    logic [W-1:0] bin [4];
    logic [7:0] ready = 0;
    ts_multiphase #(.NCH(4), .PHASES(N), .CAP_B(32'h5), .CAP_C(32'h2)) dut (
        .clk_f, .clk_f90(clocks[N/4]), .clk_s(clocks),
        .sample_in(sample), .cnt_f(cnt), .hit, .falling, .tick, .bin);
    always_ff @(posedge clk_f) begin
        ready <= {ready[6:0], 1'b1};
        cnt <= cnt + 1;
    end

    for (genvar i = 0; i < 4; i++) begin : channel
        wire [16*WORDS-1:0] past;
        wire [16*WORDS:0] shifted = {past, sample[i]};
        for (genvar j = 0; j < WORDS; j++) begin : word
            fv_step u_shift (.d(shifted[16*j+:16]), .q(past[16*j+:16]));
        end
        // Newest sample at bit 0. The window ends six periods ago.
        wire [N-1:0] changes = past[7*N:6*N+1] ^ past[7*N-1:6*N];
        for (genvar k = 0; k < N; k++) begin : lane
            always_ff @(posedge clk_f) if (&ready)
                Alignment: assert (dut.v2[i][k] == past[7*N-1-k]);
        end
        always_ff @(posedge clk_f) if (&ready) begin
            Previous: assert (falling[i] == past[7*N]);
            if ($onehot0(changes)) begin
                Detect: assert (hit[i] == (|changes));
                if (hit[i]) begin
                    Interval: assert (tick[i] == cnt - (changes[N-1] ? 64'd7 : 64'd6));
                    Bin: assert (bin[i] < N && (bin[i] == N-1 ? changes[N-1] : changes[N-2-bin[i]]));
                    C_borrow: cover (falling[i] && bin[i] == N-1 && tick[i] == '1);
                    C_rise: cover (!falling[i] && bin[i] == 0);
                end
            end
        end
    end
endmodule
