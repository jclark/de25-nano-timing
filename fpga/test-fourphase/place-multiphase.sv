// Timing trial, not a working design (place-multiphase.sh): NPH samples per 400 MHz period, both edges of
// NPH/2 dedicated sampler clocks. No 800 MHz clocks; no register hop shorter than 180 degrees.
module tic4p (input logic tic_clk50, input logic [15:0] tin, output logic sout, locked_led);
  localparam int N = `NPH;
  logic c0, locked;
  logic [N/2-1:0] s;
  pll u_pll (.refclk(tic_clk50), .rst(1'b0), .outclk_0(c0),
    `include "sampler_clocks.svh"
    .locked(locked));
  assign locked_led = locked;
  logic [63:0] cnt = '0;
  always_ff @(posedge c0) cnt <= cnt + 64'd1;
  logic [7:0] qa [N], qb [N];
  ts_capn #(.N(8), .PHASES(N)) u_cap_a (.clk_s(s), .d(tin[7:0]),  .q(qa));
  ts_capn #(.N(8), .PHASES(N)) u_cap_b (.clk_s(s), .d(tin[15:8]), .q(qb));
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
