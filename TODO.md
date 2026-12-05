# To do

Jobs that only need doing. Work that needs designing is in [PLAN.md](PLAN.md).

- **Testing the existing PPS inputs**: only channel 0 has been tried.
- **Testing the serial ports**, together with the timing board's UART interface.
- **Testing the internal channel 16**: ptp0's PPS, inside the FPGA.
- **The pin map.** Bring `wiring.md`, `fpga/assignments.qsf` and the comments in
  `fpga/ext/ports.svh` up to date with the board: the TCXO on pin 3, the SMA 10 MHz on
  pin 1, the TMP117 on the header's I2C (pins 36, 38), the PPS-out SMA
  on pin 6. Pins 1 and 3 are never outputs. At the same time, where `wiring.md`,
  `install.md` and `how-it-works.md` say "TIC" for the whole design, make it "timing".
- **Checks after each build**: a short machine-readable summary of each build, which warns
  or fails by itself when something is wrong: whether timing was met and the worst slack
  per clock; ignored assignments or unmatched names that belong to this design; whether
  the placement regions applied; the sampling spread per channel
  (`fpga/test-fourphase/window6.sh`), with channels over a limit reported.
