// Timing trial, not a working design (place-multiphase.sh): NPH samples per 400 MHz period, both edges of
// NPH/2 dedicated sampler clocks. No 800 MHz clocks; no register hop shorter than 180 degrees.
module tic4p (input logic tic_clk50, input logic [15:0] tin, output logic sout, locked_led);
  localparam int N = `NPH;
  logic c0, locked; logic [5:0] s;
  pll u_pll (.refclk(tic_clk50), .rst(1'b0), .outclk_0(c0), .outclk_1(s[0]), .outclk_2(s[1])
`ifdef GE6
    , .outclk_3(s[2])
`endif
`ifdef GE8
    , .outclk_4(s[3])
`endif
`ifdef GE10
    , .outclk_5(s[4])
`endif
`ifdef GE12
    , .outclk_6(s[5])
`endif
    , .locked(locked));
  assign locked_led = locked;
  logic [63:0] cnt = '0;
  always_ff @(posedge c0) cnt <= cnt + 64'd1;
  logic [N-1:0][7:0] qa, qb;
  capv #(.N(N)) u_cap_a (.s(s[N/2-1:0]), .d(tin[7:0]),  .q(qa));
  capv #(.N(N)) u_cap_b (.s(s[N/2-1:0]), .d(tin[15:8]), .q(qb));
  // Samples in the first half period go straight to c0 (hop >= 180 degrees); later ones that
  // are too close to c0's rising edge go by c0's falling edge first.
  (* preserve, dont_retime *) logic [N-1:0][15:0] m, b, bd;
  for (genvar k = 0; k < N; k++) begin : g_k
    wire [15:0] a = {qb[k], qa[k]};
    if (2*k < N) begin : early
      always_ff @(posedge c0) begin b[k] <= a; bd[k] <= b[k]; end
      assign m[k] = '0;
    end else begin : late
      always_ff @(negedge c0) m[k] <= a;
      always_ff @(posedge c0) begin b[k] <= m[k]; bd[k] <= b[k]; end
    end
  end
  logic [N-1:0] v [16], v1 [16], v2 [16];
  always_comb for (int i = 0; i < 16; i++) for (int k = 0; k < N; k++)
    v[i][k] = (2*k < N) ? bd[k][i] : b[k][i];
  logic [15:0] prev, hit; logic [63:0] ts [16];
  function automatic logic [3:0] zeros(input logic [N-1:0] x);
    zeros = '0; for (int k = 0; k < N; k++) zeros += {3'b0, ~x[k]};
  endfunction
  always_ff @(posedge c0) for (int i = 0; i < 16; i++) begin
    v1[i] <= v[i]; v2[i] <= v1[i]; prev[i] <= v2[i][N-1];
    hit[i] <= ~prev[i] & |v2[i];
    if (~prev[i] & |v2[i]) ts[i] <= {cnt[59:0], zeros(v2[i])};
  end
  logic [63:0] x, sh;
  always_comb begin x = '0; for (int i = 0; i < 16; i++) x ^= ts[i]; end
  always_ff @(posedge c0) begin sh <= |hit ? x : {sh[62:0], 1'b0}; sout <= sh[63]; end
endmodule
module capv #(parameter int N = 6) (input logic [N/2-1:0] s, input logic [7:0] d, output logic [N-1:0][7:0] q);

  (* preserve *) logic [7:0] r0; assign q[0] = r0;
  if (0 < N/2) begin : p0 always_ff @(posedge s[0%(N/2)]) r0 <= d; end
  else           begin : n0 always_ff @(negedge s[0%(N/2)]) r0 <= d; end

  (* preserve *) logic [7:0] r1; assign q[1] = r1;
  if (1 < N/2) begin : p1 always_ff @(posedge s[1%(N/2)]) r1 <= d; end
  else           begin : n1 always_ff @(negedge s[1%(N/2)]) r1 <= d; end

  (* preserve *) logic [7:0] r2; assign q[2] = r2;
  if (2 < N/2) begin : p2 always_ff @(posedge s[2%(N/2)]) r2 <= d; end
  else           begin : n2 always_ff @(negedge s[2%(N/2)]) r2 <= d; end

  (* preserve *) logic [7:0] r3; assign q[3] = r3;
  if (3 < N/2) begin : p3 always_ff @(posedge s[3%(N/2)]) r3 <= d; end
  else           begin : n3 always_ff @(negedge s[3%(N/2)]) r3 <= d; end
`ifdef GE6
  (* preserve *) logic [7:0] r4; assign q[4] = r4;
  if (4 < N/2) begin : p4 always_ff @(posedge s[4%(N/2)]) r4 <= d; end
  else           begin : n4 always_ff @(negedge s[4%(N/2)]) r4 <= d; end

  (* preserve *) logic [7:0] r5; assign q[5] = r5;
  if (5 < N/2) begin : p5 always_ff @(posedge s[5%(N/2)]) r5 <= d; end
  else           begin : n5 always_ff @(negedge s[5%(N/2)]) r5 <= d; end
`endif
`ifdef GE8
  (* preserve *) logic [7:0] r6; assign q[6] = r6;
  if (6 < N/2) begin : p6 always_ff @(posedge s[6%(N/2)]) r6 <= d; end
  else           begin : n6 always_ff @(negedge s[6%(N/2)]) r6 <= d; end

  (* preserve *) logic [7:0] r7; assign q[7] = r7;
  if (7 < N/2) begin : p7 always_ff @(posedge s[7%(N/2)]) r7 <= d; end
  else           begin : n7 always_ff @(negedge s[7%(N/2)]) r7 <= d; end
`endif
`ifdef GE10
  (* preserve *) logic [7:0] r8; assign q[8] = r8;
  if (8 < N/2) begin : p8 always_ff @(posedge s[8%(N/2)]) r8 <= d; end
  else           begin : n8 always_ff @(negedge s[8%(N/2)]) r8 <= d; end


  (* preserve *) logic [7:0] r9; assign q[9] = r9;
  if (9 < N/2) begin : p9 always_ff @(posedge s[9%(N/2)]) r9 <= d; end
  else           begin : n9 always_ff @(negedge s[9%(N/2)]) r9 <= d; end
`endif
`ifdef GE12
  (* preserve *) logic [7:0] r10; assign q[10] = r10;
  if (10 < N/2) begin : p10 always_ff @(posedge s[10%(N/2)]) r10 <= d; end
  else           begin : n10 always_ff @(negedge s[10%(N/2)]) r10 <= d; end


  (* preserve *) logic [7:0] r11; assign q[11] = r11;
  if (11 < N/2) begin : p11 always_ff @(posedge s[11%(N/2)]) r11 <= d; end
  else           begin : n11 always_ff @(negedge s[11%(N/2)]) r11 <= d; end
`endif
endmodule
