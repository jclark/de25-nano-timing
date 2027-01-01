// Agilex 5 calibration source. The output feeds the input switches as
// asynchronous data and clocks the skew divider. The loop constraint and synthesis check name its cells.
module ts_ring_agilex5 (
    input  wire run,
    output wire out
);
    // A gated inverter and 62 delay cells. Explicit LUTs so that synthesis
    // cannot collapse the delay line or remove the inversion in the feedback.
    wire [62:0] ring_node;
    tennm_lcell_comb #(.lut_mask(64'h4444444444444444), .dont_touch("on")) ring_gate (
        .dataa(ring_node[62]), .datab(run), .combout(ring_node[0]));
    for (genvar j = 1; j <= 62; j++) begin : g_delay
        tennm_lcell_comb #(.lut_mask(64'hAAAAAAAAAAAAAAAA), .dont_touch("on")) delay_cell (
            .dataa(ring_node[j-1]), .combout(ring_node[j]));
    end
    assign out = ring_node[62];
endmodule
