// Align consecutive IDES14 words to CLKDIV/7 ticks (CALIB held low).
module ts_ides_align (
    input logic clk_f, locked,
    input logic [13:0] q,
    input logic [63:0] cnt_f,
    input logic decoded_hit, decoded_ambiguous,
    output logic valid, hit, ambiguous,
    output logic [13:0] samples,
    output logic [63:0] tag
);
    logic [3:0] tail_bits;
    logic [4:0] filled = 0;
    always_ff @(posedge clk_f or negedge locked)
        if (!locked) filled <= 0;
        else filled <= {filled[3:0], 1'b1};
    always_ff @(posedge clk_f) tail_bits <= q[13:10];

    assign samples = {q[9:0], tail_bits};
    assign tag = cnt_f - 64'd2;
    assign valid = filled[4];
    // The decoder may hold an event while clk_f is stopped. Suppress
    // that event at the first edge after restarting the divider.
    assign hit = valid && decoded_hit;
    assign ambiguous = valid && decoded_ambiguous;
endmodule
