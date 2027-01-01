// Ring-clocked divider. Both destinations see the same register. Never
// retime the output on a clock related to the timestamp counter.
module ts_skew_div (
    input logic ring_clk, run, fixed_div, burst, ethernet,
    output logic power, level, sample
);
    assign power = burst || run;
    assign sample = run ? level : ethernet;

    // Asynchronous assertion also clears the pin if the ring stops high.
    // Release only after two ring edges. No initial phase is assumed.
    /* verilator lint_off SYNCASYNCNET */ // synchronous count reset, asynchronous pin clear
    (* preserve *) logic [1:0] release_n = 0;
    /* verilator lint_on SYNCASYNCNET */
    (* preserve *) logic [1:0] fixed_sync;
    always_ff @(posedge ring_clk or negedge run)
        if (!run) release_n <= 0;
        else release_n <= {release_n[0], 1'b1};
    always_ff @(posedge ring_clk)
        fixed_sync <= {fixed_sync[0], fixed_div};

    // 65281..65536 turns per half period. Vary the preload with an
    // eight-bit maximal length sequence, or use exactly 65536 for comparison.
    logic [15:0] count;
    logic [7:0] lfsr;
    always_ff @(posedge ring_clk) begin
        if (!release_n[1]) begin
            count <= 0;
            lfsr <= 1;
        end else if (&count) begin
            count <= fixed_sync[1] ? 0 : {8'd0, lfsr};
            lfsr <= {lfsr[6:0], lfsr[7] ^ lfsr[5] ^ lfsr[4] ^ lfsr[3]};
        end else count <= count + 1'b1;
    end

    initial level = 0;
    always_ff @(posedge ring_clk or negedge release_n[1])
        if (!release_n[1]) level <= 0;
        else if (&count) level <= !level;
endmodule
