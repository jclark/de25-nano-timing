// Align the four samples and identify the transition once for both
// capture and calibration. falling, tick and bin are meaningful only on hit.
module ts_decode #(parameter int NCH = 1) (
    input logic clk_f, clk_f90,
    input logic [NCH-1:0] a0, a1, a2, a3,
    output logic [NCH-1:0] hit, falling,
    input logic [63:0] cnt_f,
    output logic [63:0] tick [NCH],
    output logic [1:0] bin [NCH]
);
    // Into clk_f's domain, all four samples of one period arriving on the same clock.
    logic [NCH-1:0] b3 = '0;
    always_ff @(posedge clk_f90) b3 <= a3;                    // 270 -> 90: 180 degrees
    logic [NCH-1:0] a0d = '0, a0dd = '0, b1 = '0, b1d = '0, b2 = '0, b2d = '0, c3 = '0;
    always_ff @(posedge clk_f) begin
        a0d <= a0; a0dd <= a0d;                               //   0 -> 0: 360 degrees
        b1 <= a1;  b1d <= b1;                                 //  90 -> 0: 270 degrees
        b2 <= a2;  b2d <= b2;                                 // 180 -> 0: 180 degrees
        c3 <= b3;                                             //  90 -> 0: 270 degrees
    end
    // v1, v2: the samples of one period in time order (bit 0 = 0 degrees), two more stages.
    logic [3:0]     v1 [NCH], v2 [NCH];
    logic [NCH-1:0] last_f = '0;          // the 270 degree sample of the period before v2's
    always_ff @(posedge clk_f)
        for (int i = 0; i < NCH; i++) begin
            v1[i] <= {c3[i], b2d[i], b1d[i], a0dd[i]};
            v2[i] <= v1[i];
            last_f[i] <= v2[i][3];
        end
    function automatic logic [1:0] quarter(input logic [3:0] x);   // x[3] = 1: 4 - popcount
        return 2'(3'd4 - (3'(x[0]) + 3'(x[1]) + 3'(x[2]) + 3'(x[3])));
    endfunction

    // v2 represents the period four ticks before the counter used at
    // capture. The first sample of a period ends the preceding bin.
    logic [63:0] history [5];
    always_ff @(posedge clk_f) begin
        history[0] <= cnt_f;
        for (int j = 1; j < 5; j++) history[j] <= history[j-1];
    end

    // Decode in parallel with v2, leaving only a two-way mux on
    // the path into the held tick.
    always_ff @(posedge clk_f)
        for (int i = 0; i < NCH; i++)
            bin[i] <= quarter(v2[i][3] ? ~v1[i] : v1[i]) - 2'd1;

    always_comb begin
        falling = last_f;
        for (int i = 0; i < NCH; i++) begin
            hit[i] = v2[i][3] != last_f[i];
            tick[i] = bin[i] == 3 ? history[4] : history[3];
        end
    end
endmodule
