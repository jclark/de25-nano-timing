// A sampler (sampler.md) with PHASES samples per period of clk_f, evenly spaced: both edges of
// PHASES/2 clocks that drive nothing but the samplers. PHASES is a multiple of 4; one bin per phase.
module ts_multiphase #(
    parameter int NCH = 1,
    parameter int PHASES = 6,
    parameter logic [31:0] CAP_B = 0,       // channels of the second placement group
    parameter logic [31:0] CAP_C = 0,       // channels that need no placement (internal signals)
    localparam int BIN_W = $clog2(PHASES)
) (
    input  logic clk_f, clk_f90,            // clk_f90: a quarter of a period after clk_f
    input  logic [PHASES/2-1:0] clk_s,      // clk_s[k]: k/PHASES of a period after clk_f
    input  logic [63:0] cnt_f,
    input  logic [NCH-1:0] sample_in,
    output logic [NCH-1:0] hit, falling,
    output logic [63:0] tick [NCH],
    output logic [BIN_W-1:0] bin [NCH]
);
    localparam logic [NCH-1:0] IN_C = NCH'(CAP_C);
    localparam logic [NCH-1:0] IN_B = NCH'(CAP_B) & ~IN_C;
    localparam logic [NCH-1:0] IN_A = ~IN_B & ~IN_C;
    initial assert (PHASES >= 4 && PHASES % 4 == 0) else $fatal(1, "PHASES must be a multiple of 4");
    function automatic int gpos(input logic [NCH-1:0] mask, input int ch);
        int n = 0;
        for (int j = 0; j < ch; j++) if (mask[j]) n++;
        return n;
    endfunction

    // a[k][ch]: the sample taken k/PHASES of a period after clk_f's edge
    logic [NCH-1:0] a [PHASES];
    if (|IN_A) begin : g_a
        localparam int N = $countones(IN_A);
        logic [N-1:0] d, q [PHASES];
        for (genvar i = 0; i < NCH; i++) if (IN_A[i]) begin : g_map
            assign d[gpos(IN_A, i)] = sample_in[i];
            for (genvar k = 0; k < PHASES; k++) begin : g_q assign a[k][i] = q[k][gpos(IN_A, i)]; end
        end
        ts_capn #(.N(N), .PHASES(PHASES)) u_cap_a (.clk_s, .d, .q);
    end
    if (|IN_B) begin : g_b
        localparam int N = $countones(IN_B);
        logic [N-1:0] d, q [PHASES];
        for (genvar i = 0; i < NCH; i++) if (IN_B[i]) begin : g_map
            assign d[gpos(IN_B, i)] = sample_in[i];
            for (genvar k = 0; k < PHASES; k++) begin : g_q assign a[k][i] = q[k][gpos(IN_B, i)]; end
        end
        ts_capn #(.N(N), .PHASES(PHASES)) u_cap_b (.clk_s, .d, .q);
    end
    if (|IN_C) begin : g_c
        localparam int N = $countones(IN_C);
        logic [N-1:0] d, q [PHASES];
        for (genvar i = 0; i < NCH; i++) if (IN_C[i]) begin : g_map
            assign d[gpos(IN_C, i)] = sample_in[i];
            for (genvar k = 0; k < PHASES; k++) begin : g_q assign a[k][i] = q[k][gpos(IN_C, i)]; end
        end
        ts_capn #(.N(N), .PHASES(PHASES)) u_cap_c (.clk_s, .d, .q);
    end

    // All samples of one period onto one edge of clk_f, four periods after the first was taken.
    // Clocks from different PLL outputs cost most of a nanosecond in the timing analysis, so no
    // hop is shorter than three quarters of a period: from the sampler to the last quarter-period
    // edge within a period of it, then back a quarter at a time until the edge is clk_f's rising
    // one. Edges: 0 clk_f rising, 1 clk_f90 rising, 2 clk_f falling, 3 clk_f90 falling.
    localparam int Q = PHASES / 4;
    logic [NCH-1:0] w [PHASES];
    for (genvar k = 0; k < PHASES; k++) begin : g_align
        // where the first hop ends, in quarters of a period after the period's start
        localparam int FIRST = k == 0 ? 4 : k % Q == 0 ? k / Q + 3 : k / Q + 4;
        localparam int HOPS = 1 + FIRST % 4;
        localparam int PAD = 4 - (FIRST + 3 * (HOPS - 1)) / 4;   // whole periods still to wait
        logic [NCH-1:0] s [HOPS];
        for (genvar h = 0; h < HOPS; h++) begin : g_hop
            localparam int EDGE = HOPS - 1 - h;
            wire [NCH-1:0] from;
            if (h == 0) assign from = a[k]; else assign from = s[h-1];
            logic [NCH-1:0] r = '0;
            if (EDGE == 0)      begin : e0 always_ff @(posedge clk_f)   r <= from; end
            else if (EDGE == 1) begin : e1 always_ff @(posedge clk_f90) r <= from; end
            else if (EDGE == 2) begin : e2 always_ff @(negedge clk_f)   r <= from; end
            else                begin : e3 always_ff @(negedge clk_f90) r <= from; end
            assign s[h] = r;
        end
        logic [NCH-1:0] wait_f [PAD+1];
        assign wait_f[0] = s[HOPS-1];
        for (genvar j = 0; j < PAD; j++) begin : g_pad
            logic [NCH-1:0] r = '0;
            always_ff @(posedge clk_f) r <= wait_f[j];
            assign wait_f[j+1] = r;
        end
        assign w[k] = wait_f[PAD];
    end

    // v1, v2: the samples of one period in time order; prev: the last sample of the one before v2.
    logic [PHASES-1:0] v1 [NCH], v2 [NCH];
    logic [NCH-1:0] prev = '0;
    always_ff @(posedge clk_f)
        for (int i = 0; i < NCH; i++) begin
            for (int k = 0; k < PHASES; k++) v1[i][k] <= w[k][i];
            v2[i] <= v1[i];
            prev[i] <= v2[i][PHASES-1];
        end

    // v2 is the period six ticks before the counter's value.
    logic [63:0] history [7];
    always_ff @(posedge clk_f) begin
        history[0] <= cnt_f;
        for (int j = 1; j < 7; j++) history[j] <= history[j-1];
    end

    // The number of samples at the old level is the first sample at the new one, q; the edge is
    // in the bin that ends there, q - 1, or for q = 0 the last bin of the tick before.
    function automatic logic [BIN_W-1:0] bin_of(input logic [PHASES-1:0] x);   // x: 1 = new level
        logic [BIN_W-1:0] q = '0;
        for (int k = 0; k < PHASES-1; k++) if (!x[k]) q += 1'b1;
        return q == 0 ? BIN_W'(PHASES-1) : q - 1'b1;
    endfunction
    always_ff @(posedge clk_f)
        for (int i = 0; i < NCH; i++) bin[i] <= bin_of(v2[i][PHASES-1] ? ~v1[i] : v1[i]);

    always_comb begin
        falling = prev;
        for (int i = 0; i < NCH; i++) begin
            hit[i] = v2[i][PHASES-1] != prev[i];
            tick[i] = bin[i] == BIN_W'(PHASES-1) ? history[6] : history[5];
        end
    end
endmodule

// A group's samplers: r[k] on clk_s[k]'s rising edge, r[k + PHASES/2] on its falling edge. A
// module of its own for the placement regions and timing constraints.
/* verilator lint_off DECLFILENAME */
module ts_capn #(parameter int N = 1, PHASES = 6) (
    input  logic [PHASES/2-1:0] clk_s,
    input  logic [N-1:0] d,
    output logic [N-1:0] q [PHASES]
);
    (* preserve *) logic [N-1:0] r [PHASES] = '{default: '0};
    for (genvar k = 0; k < PHASES/2; k++) begin : p
        always_ff @(posedge clk_s[k]) r[k] <= d;
        always_ff @(negedge clk_s[k]) r[k + PHASES/2] <= d;
    end
    assign q = r;
endmodule
/* verilator lint_on DECLFILENAME */
