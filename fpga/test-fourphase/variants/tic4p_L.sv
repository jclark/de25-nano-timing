// Four-phase capture test (not a working design): 4 channels sampled on 0/90/180/270 degree
// copies of a 400 MHz clock, moved into the 0-degree domain, decoded to quarter-period steps.
module tic4p (
  input  logic       tic_clk50,     // CLOCK0_50, PIN_DJ35
  input  logic [3:0] tin,
  output logic       sout,
  output logic       locked_led
);
  logic c0, c90, c180, c270, locked;
  pll u_pll (.refclk(tic_clk50), .rst(1'b0), .outclk_0(c0), .outclk_1(c90),
             .outclk_2(c180), .outclk_3(c270), .locked(locked));
  assign locked_led = locked;

  logic [63:0] cnt = '0;
  always_ff @(posedge c0) cnt <= cnt + 64'd1;

  // Stage a: one sample per phase, one cap4 per channel (placed as a unit by the .qsf).
  logic [3:0] a0, a1, a2, a3;
  for (genvar i = 0; i < 4; i++) begin : g_ch
    cap4 u_cap (.c0, .c90, .c180, .c270, .d(tin[i]), .a0(a0[i]), .a1(a1[i]), .a2(a2[i]), .a3(a3[i]));
  end

  // Into the 0-degree domain; no hop shorter than 180 degrees.
  logic [3:0] b1, b2, b3, c3, a0d, a0dd, b1d, b2d;
  always_ff @(posedge c90) b3 <= a3;           // 270 -> 90 (next): 180 deg
  always_ff @(posedge c0) begin
    b1 <= a1;                                  // 90 -> 0: 270 deg
    b2 <= a2;                                  // 180 -> 0: 180 deg
    c3 <= b3;                                  // 90 -> 0: 270 deg
    a0d <= a0; a0dd <= a0d;
    b1d <= b1; b2d <= b2;
  end

  // v[i] = samples of one period, time order 0,90,180,270 deg in bits 0..3; then two more stages.
  logic [3:0] v [4], v1 [4], v2 [4];
  logic [3:0] prev;
  logic [63:0] ts [4];
  logic [3:0] hit;
  always_comb for (int i = 0; i < 4; i++) v[i] = {c3[i], b2d[i], b1d[i], a0dd[i]};
  function automatic logic [1:0] zeros(input logic [3:0] x);  // 4 - popcount, edge cases aside
    return 2'(4 - (x[0] + x[1] + x[2] + x[3]));
  endfunction
  always_ff @(posedge c0) begin
    for (int i = 0; i < 4; i++) begin
      v1[i] <= v[i]; v2[i] <= v1[i];
      prev[i] <= v2[i][3];
      hit[i] <= ~prev[i] & |v2[i];
      if (~prev[i] & |v2[i]) ts[i] <= {cnt[61:0], zeros(v2[i])};
    end
  end

  logic [255:0] sh;
  always_ff @(posedge c0) begin
    if (|hit) sh <= {ts[3], ts[2], ts[1], ts[0]};
    else      sh <= {sh[254:0], 1'b0};
    sout <= sh[255];
  end
endmodule

module cap4 (input logic c0, c90, c180, c270, d, output logic a0, a1, a2, a3);
  // Each sampler: an explicit LUT buffer on input A feeding the register in the same cell.
  logic [3:0] l;
  wire clk [4] = '{c0, c90, c180, c270};
  logic [3:0] q;
  for (genvar k = 0; k < 4; k++) begin : g
    tennm_lcell_comb #(.lut_mask(64'hAAAAAAAAAAAAAAAA), .dont_touch("on")) lut (
      .dataa(d), .combout(l[k]));
    tennm_ff #(.is_wysiwyg("true"), .dont_touch("true"), .power_up("low")) ff (
      .d(l[k]), .clk(clk[k]), .q(q[k]));
  end
  assign {a3, a2, a1, a0} = q;
endmodule
