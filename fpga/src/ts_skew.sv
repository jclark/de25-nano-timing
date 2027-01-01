// Exclusive use of the calibration source. Only faults and reset may
// override the idle guard. Readback samples the pre-edge state.
module ts_skew (
    input logic clk_s, rst_s_n, healthy, idle, busy, wr,
    input logic [1:0] data,
    output logic [1:0] mode, readback
);
    initial mode = 0;
    always_ff @(posedge clk_s) begin
        readback <= mode;
        if (!rst_s_n || !healthy) mode <= 0;
        else if (wr && idle && !busy) mode <= data[0] ? data : 0;
    end
endmodule
