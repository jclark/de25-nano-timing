// Bench trial only. Input edges start PLL pulses, the third system clock
// sample ends them. Both external half periods must meet PLL period jitter.
module dock_double (
    input logic clk, pin,
    output logic doubled
);
    logic [2:0] delay = 0;
    always_ff @(posedge clk)
        delay <= {delay[1:0], pin};
    assign doubled = pin ^ delay[2];
endmodule
