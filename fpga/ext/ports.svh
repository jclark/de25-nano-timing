    // Timestamper (src/ts.sv): the 50 MHz clock (CLOCK0_50) of its clock controller, and its
    // inputs and fake grounds on the GPIO headers (JP1 is GPIO 0, JP2 is GPIO 1). Inputs: JP1
    // pins 16, 18, ..., 28 (with the base's pin 14: channels 0-7); JP2 pins 14, 16, ..., 28
    // (channels 8-15). Fake grounds (driven low, a return beside each input): pins 13, 15, ...,
    // 27 of each header, JP1 pin 5 (beside the PPS output on 6), and pins 2 and 4 of each
    // header (beside pins 1 and 3, the 10 MHz inputs of the breakout board).
    input  wire         ts_clk50,
    // The timing boards' 10 MHz inputs (src/tsclk.sv): pin 1 of each header, the SMA input
    // through the board's comparator; pin 3, the board's TCXO. Inputs only: never drive them.
    input  wire         jp1_1_10m,
    input  wire         jp1_3_10m,
    input  wire         jp2_1_10m,
    input  wire         jp2_3_10m,
    input  wire [6:0]   jp1_ts,           // JP1 pins 16, 18, ..., 28
    input  wire [7:0]   jp2_ts,           // JP2 pins 14, 16, ..., 28
    output wire [10:0]  jp1_gnd,           // JP1 pins 5, 13, 15, ..., 27, then 2, 4
    output wire [9:0]   jp2_gnd,           // JP2 pins 13, 15, ..., 27, then 2, 4
    //
    // Soft UARTs for the GNSS receiver blocks (16550, in fabric_subsys): uart1 on JP1's 3.3 V
    // block, uart2 on JP2's 5 V block, uart3 on JP2's 3.3 V block. TX to the receiver's RX.
    output wire         jp1_32_uart1_tx,
    input  wire         jp1_34_uart1_rx,
    output wire         jp2_8_uart2_tx,
    input  wire         jp2_10_uart2_rx,
    output wire         jp2_32_uart3_tx,
    input  wire         jp2_34_uart3_rx,
