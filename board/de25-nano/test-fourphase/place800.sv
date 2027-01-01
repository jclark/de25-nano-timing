// Sampler clocks at 800 MHz, a timing trial (not a working design): place17.sv with the
// samplers on two 800 MHz clocks, both edges of each (312.5 ps steps), the counter and the rest
// still at 400 MHz. The questions are whether the hops out of the samplers close timing and how
// evenly the sampling instants are spaced.
// Two variants of those hops: the default, as the 400 MHz design at twice the rate (no hop
// shorter than 180 degrees of 800 MHz, 625 ps); with HOP3 defined, one more stage and no hop
// shorter than 270 degrees (937.5 ps).
module tic4p (
  input  logic       tic_clk50,     // CLOCK0_50, PIN_DJ35
  input  logic [15:0] tin,
  output logic       sout,
  output logic       locked_led
);
  // c0: 400 MHz, the counter and the decoding. s0, s90: 800 MHz, the samplers only, both edges
  // (0/180 and 90/270 degrees of 800 MHz). r0, r90: 800 MHz, the stages that bring the samples
  // of one 800 MHz period together.
  logic c0, s0, s90, r0, r90, locked;
  pll u_pll (.refclk(tic_clk50), .rst(1'b0), .outclk_0(c0), .outclk_1(s0), .outclk_2(s90),
             .outclk_3(r0), .outclk_4(r90), .locked(locked));
  assign locked_led = locked;

  logic [63:0] cnt = '0;
  always_ff @(posedge c0) cnt <= cnt + 64'd1;

  // Stage a: one sample per phase, a group of samplers per header as in ts.sv (placed by the
  // .qsf: u_cap_a JP1's channels, 0 to 7, u_cap_b JP2's, 8 to 15).
  logic [15:0] a0, a1, a2, a3;
  capv u_cap_a (.s0, .s90, .d(tin[7:0]),  .q0(a0[7:0]),  .q1(a1[7:0]),  .q2(a2[7:0]),  .q3(a3[7:0]));
  capv u_cap_b (.s0, .s90, .d(tin[15:8]), .q0(a0[15:8]), .q1(a1[15:8]), .q2(a2[15:8]), .q3(a3[15:8]));

  // Into r0's domain: w = the four samples of one 800 MHz period, bit 0 the first.
  // Times in ps after the s0 edge that took a0; a1 is taken at 312.5, a2 at 625, a3 at 937.5.
  (* preserve, dont_retime *) logic [15:0] b0, b1, b2, b3, b0d, b1d, b2d;
  logic [3:0] w [16];
`ifdef HOP3
  (* preserve, dont_retime *) logic [15:0] m2, m3, n3, b0dd, b1dd;
  always_ff @(posedge r90) m2 <= a2;           //  625   -> 1562.5: 937.5
  always_ff @(negedge r0)  m3 <= a3;           //  937.5 -> 1875:   937.5
  always_ff @(posedge r90) n3 <= m3;           // 1875   -> 2812.5: 937.5
  always_ff @(posedge r0) begin
    b0 <= a0; b0d <= b0; b0dd <= b0d;          //    0   -> 1250:   1250
    b1 <= a1; b1d <= b1; b1dd <= b1d;          //  312.5 -> 1250:   937.5
    b2 <= m2; b2d <= b2;                       // 1562.5 -> 2500:   937.5
    b3 <= n3;                                  // 2812.5 -> 3750:   937.5
  end
  always_comb for (int i = 0; i < 16; i++) w[i] = {b3[i], b2d[i], b1dd[i], b0dd[i]};
`else
  (* preserve, dont_retime *) logic [15:0] m3;
  always_ff @(posedge r90) m3 <= a3;           //  937.5 -> 1562.5: 625
  always_ff @(posedge r0) begin
    b0 <= a0; b0d <= b0;                       //    0   -> 1250:   1250
    b1 <= a1; b1d <= b1;                       //  312.5 -> 1250:   937.5
    b2 <= a2; b2d <= b2;                       //  625   -> 1250:   625
    b3 <= m3;                                  // 1562.5 -> 2500:   937.5
  end
  always_comb for (int i = 0; i < 16; i++) w[i] = {b3[i], b2d[i], b1d[i], b0d[i]};
`endif
  (* preserve, dont_retime *) logic [3:0] wd [16];
  always_ff @(posedge r0) for (int i = 0; i < 16; i++) wd[i] <= w[i];

  // Into c0's domain: two 800 MHz periods (wd the earlier) on each c0 edge, one 800 MHz period
  // after the r0 edge that loaded them. v = the eight samples of one 400 MHz period in time order.
  logic [7:0] v [16], v1 [16], v2 [16];
  logic [15:0] prev;
  logic [63:0] ts [16];
  logic [15:0] hit;
  function automatic logic [2:0] zeros(input logic [7:0] x);  // 8 - popcount, edge cases aside
    return 3'(8 - (x[0] + x[1] + x[2] + x[3] + x[4] + x[5] + x[6] + x[7]));
  endfunction
  always_ff @(posedge c0) begin
    for (int i = 0; i < 16; i++) begin
      v[i] <= {w[i], wd[i]};
      v1[i] <= v[i]; v2[i] <= v1[i];
      prev[i] <= v2[i][7];
      hit[i] <= ~prev[i] & |v2[i];
      if (~prev[i] & |v2[i]) ts[i] <= {cnt[60:0], zeros(v2[i])};
    end
  end

  logic [63:0] x, sh;
  always_comb begin x = '0; for (int i = 0; i < 16; i++) x ^= ts[i]; end
  always_ff @(posedge c0) begin
    if (|hit) sh <= x;
    else      sh <= {sh[62:0], 1'b0};
    sout <= sh[63];
  end
endmodule

module capv (input logic s0, s90, input logic [7:0] d, output logic [7:0] q0, q1, q2, q3);
  (* preserve *) logic [7:0] r0, r1, r2, r3;
  always_ff @(posedge s0)  r0 <= d;   //   0 deg of 800 MHz
  always_ff @(posedge s90) r1 <= d;   //  90 deg
  always_ff @(negedge s0)  r2 <= d;   // 180 deg
  always_ff @(negedge s90) r3 <= d;   // 270 deg
  assign q0 = r0, q1 = r1, q2 = r2, q3 = r3;
endmodule
