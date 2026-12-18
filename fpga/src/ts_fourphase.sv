// One implementation of the sampler contract in sampler.md. All phase
// clocks, placement groups and pipeline compensation are local to it.
module ts_fourphase #(
    parameter int NCH = 1,
    parameter logic [31:0] CAP_B = 0
) (
    input logic clk_f, clk_f90, clk_a0, clk_a90,
    input logic [63:0] cnt_f,
    input logic [NCH-1:0] sample_in,
    output logic [NCH-1:0] hit, falling,
    output logic [63:0] tick [NCH],
    output logic [1:0] bin [NCH]
);
    // Four-phase sampling. a*: one sample per phase, on the sampler clocks.
    localparam logic [NCH-1:0] IN_B = NCH'(CAP_B);
    localparam int NB = $countones(IN_B);
    localparam int NA = NCH - NB;
    initial assert (NA > 0) else $fatal(1, "Group A must contain a channel");
    // Position of channel ch within its group.
    function automatic int gpos(input int ch);
        int n = 0;
        for (int j = 0; j < ch; j++) if (IN_B[j] == IN_B[ch]) n++;
        return n;
    endfunction
    logic [NCH-1:0] a0, a1, a2, a3;
    logic [NA-1:0] da, qa0, qa1, qa2, qa3;
    for (genvar i = 0; i < NCH; i++) begin : g_a_map
        if (!IN_B[i]) begin : mapped
            localparam int J = gpos(i);
            assign da[J] = sample_in[i];
            assign {a0[i], a1[i], a2[i], a3[i]} = {qa0[J], qa1[J], qa2[J], qa3[J]};
        end
    end
    ts_capv #(.N(NA)) u_cap_a (.s0(clk_a0), .s90(clk_a90), .d(da),
                                .q0(qa0), .q1(qa1), .q2(qa2), .q3(qa3));
    if (NB > 0) begin : g_b
        logic [NB-1:0] db, qb0, qb1, qb2, qb3;
        for (genvar i = 0; i < NCH; i++) begin : g_b_map
            if (IN_B[i]) begin : mapped
                localparam int J = gpos(i);
                assign db[J] = sample_in[i];
                assign {a0[i], a1[i], a2[i], a3[i]} = {qb0[J], qb1[J], qb2[J], qb3[J]};
            end
        end
        ts_capv #(.N(NB)) u_cap_b (.s0(clk_a0), .s90(clk_a90), .d(db),
                                    .q0(qb0), .q1(qb1), .q2(qb2), .q3(qb3));
    end

    ts_decode #(.NCH(NCH)) u_decode (
        .clk_f, .clk_f90, .a0, .a1, .a2, .a3, .hit, .falling, .cnt_f, .tick, .bin);
endmodule

// N inputs' four samplers each: 0 and 180 degrees on s0's two edges, 90 and 270 on s90's. A module
// of its own so that the .qsf can place a group of channels next to their pins (a LAB takes two
// clock signals at most, so the group needs two LABs at least: s0's registers and s90's).
/* verilator lint_off DECLFILENAME */
module ts_capv #(parameter int N = 1) (
    input  logic         s0,
    input  logic         s90,
    input  logic [N-1:0] d,
    output logic [N-1:0] q0,
    output logic [N-1:0] q1,
    output logic [N-1:0] q2,
    output logic [N-1:0] q3
);
    (* preserve *) logic [N-1:0] r0 = '0, r1 = '0, r2 = '0, r3 = '0;
    always_ff @(posedge s0)  r0 <= d;     //   0 degrees
    always_ff @(posedge s90) r1 <= d;     //  90 degrees
    always_ff @(negedge s0)  r2 <= d;     // 180 degrees
    always_ff @(negedge s90) r3 <= d;     // 270 degrees
    assign q0 = r0, q1 = r1, q2 = r2, q3 = r3;
endmodule
/* verilator lint_on DECLFILENAME */
