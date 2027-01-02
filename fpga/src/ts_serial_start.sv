// Release the divider and all lane resets before starting the fast clock.
// Stretch even a brief PLL unlock for the system clock monitor.
module ts_serial_start (
    input logic clk, raw_lock,
    output logic locked, run
);
    logic [7:0] settle = 0;
    always_ff @(posedge clk or negedge raw_lock)
        if (!raw_lock) settle <= 0;
        else settle <= {settle[6:0], 1'b1};
    assign locked = settle[3];
    assign run = settle[7];
endmodule
