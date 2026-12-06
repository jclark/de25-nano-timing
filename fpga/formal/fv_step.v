// A 16-bit register updated on every step of the formal global clock, for multiclock
// harnesses. Read with Yosys's own reader (read_verilog -formal), which knows $global_clock;
// read_slang does not, and imports this module as a black box it may instantiate (without
// parameters: hence one fixed width; pad what is narrower).
module fv_step (input [15:0] d, output reg [15:0] q);
    initial q = 16'd0;
    always @($global_clock) q <= d;
endmodule
