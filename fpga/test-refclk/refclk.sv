// Test: can a header PLLREFCLK pin drive an IOPLL? 10 MHz in -> 400 MHz counter.
module refclk (input logic ref_jp2_1, ref_jp1_1, output logic out_a, out_b);
  logic ca, cb, la, lb;
  pll10 u_a (.refclk(ref_jp2_1), .rst(1'b0), .outclk_0(ca), .locked(la));
  pll10 u_b (.refclk(ref_jp1_1), .rst(1'b0), .outclk_0(cb), .locked(lb));
  logic [31:0] na = '0, nb = '0;
  always_ff @(posedge ca) na <= na + 1;
  always_ff @(posedge cb) nb <= nb + 1;
  assign out_a = na[31] & la;
  assign out_b = nb[31] & lb;
endmodule
