    // Timestamper (src/ts.sv): the 50 MHz clock (CLOCK0_50) of its clock controller, and its
    // inputs and fake grounds on the GPIO headers (JP1 is GPIO 0, JP2 is GPIO 1). Inputs: JP1
    // pins 16, 18, ..., 28 (with the base's pin 14: channels 0-7); JP2 pins 14, 16, ..., 28
    // (channels 8-15). Fake grounds (driven low, a return beside each input): pins 13, 15, ...,
    // 27 of each header, and pin 5 of each (beside the PPS output on 6). JP2 pin 6: the
    // timestamper's periodic output (JP1 pin 6 is the base's). The 10 MHz inputs on pins
    // 1 and 3 of each header (jp1_1_10m and so on) and their returns on 2 and 4 are the base's
    // top-level ports, read directly in logic.svh.
    input  wire         ts_clk50,
    input  wire [6:0]   jp1_ts,           // JP1 pins 16, 18, ..., 28
    input  wire [7:0]   jp2_ts,           // JP2 pins 14, 16, ..., 28
    output wire [8:0]   jp1_gnd,           // JP1 pins 5, 13, 15, ..., 27
    output wire [8:0]   jp2_gnd,           // JP2 pins 5, 13, 15, ..., 27
    output wire         jp2_40_skew,       // JP2 pin 40, divided calibration ring
    output wire         jp2_6_pps,         // JP2 pin 6
    //
    // Soft UARTs for the GNSS receiver blocks (16550, in fabric_subsys): uart1 on JP1's 3.3 V
    // block, uart2 on JP2's 5 V block, uart3 on JP2's 3.3 V block. TX to the receiver's RX.
    output wire         jp1_32_uart1_tx,
    input  wire         jp1_34_uart1_rx,
    output wire         jp2_8_uart2_tx,
    input  wire         jp2_10_uart2_rx,
    output wire         jp2_32_uart3_tx,
    input  wire         jp2_34_uart3_rx,
