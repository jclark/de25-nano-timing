# To do

Jobs that only need doing. Work that needs designing is in [PLAN.md](PLAN.md).

## Without the timing board

- **The pin map.** Bring `wiring.md`, `fpga/assignments.qsf` and the comments in
  `fpga/ext/ports.svh` up to date with the board: the TMP117 on the header's I2C (pins 36,
  38), the PPS-out SMA on pin 6 (pins 1 and 3, the 10 MHz inputs, are done). At the same
  time, where `wiring.md`, `install.md` and `how-it-works.md` say "TIC" for the whole
  design, make it "timing".
- **Checks after each build**: a short machine-readable summary of each build, which warns
  or fails by itself when something is wrong: whether timing was met and the worst slack
  per clock; ignored assignments or unmatched names that belong to this design; whether
  the placement regions applied; the sampling spread per channel
  (`fpga/test-fourphase/window6.sh`), with channels over a limit reported.
- **Lean for the timestamper's algorithmic parts.** Split `fpga/src/ts.sv` so that its
  single-clock logic is in submodules of its own, leaving the clocks, the crossings and
  the bus in `ts.sv` (for SymbiYosys): samples to edge and quarter, the divider, the FIFO,
  the lowest-channel-first choice and the missed counts. Specify and prove each in Lean,
  for every size: a sample that resolves the wrong way near an edge moves the timestamp
  by a quarter at most and never makes two edges or none; what a timestamp means, with
  its fixed delay; the divider timestamps edges 1, 1+N, 1+2N, ...; the FIFO for every
  depth, with CLEAR; the missed counts wrapping. Tie the SystemVerilog to the Lean by
  generating it (Sparkle) or by a Yosys equivalence proof. Also the arithmetic of
  `tsclk`'s detection window. (The register map and the driver's arithmetic are in
  [plan/register-interface.md](plan/register-interface.md).)

## With the timing board

- **Testing the 10 MHz inputs**, as in [plan/10mhz.md](plan/10mhz.md), "Testing", and:
  - eth0 runs at all with its PHC on the FPGA's clock; the System Manager's `TSN_GLOBAL`
    (0x10d12040) and `TSN_0` (0x10d12044) with the overlay applied (the select bit is not
    set by Linux yet: a dwmac-socfpga and TF-A fix, with the base);
  - `dmesg` names the references both clocks are on; many power cycles, reading eth0's
    choice each time;
  - channels 17-20 give events at `ref_rate`, for rates that divide 10 MHz and ones that
    do not (refused); REFOK over minutes with nothing on the SMA, and what pin 1 reads then;
  - the board's 10 MHz signals near 50% duty, as the PLLs need;
  - pulling the SMA source, and a timing board, while each is in use: the lost lock is
    logged, the FPGA PHC gives no time, nothing hangs;
  - the driver loaded again with each `clock` value, including an absent and a pulled
    reference; a warm reboot;
  - the TIC driver probing before and after eth0, and `PTP_SYS_OFFSET_PRECISE` with the
    counter on a TCXO (the select bit is shared with EMAC1, whose hub it uses);
  - with Signal Tap once: each PLL's lock output against its reset, the lock time against
    the 10 ms limit, the 400 MHz while relocking.
- **Testing the existing PPS inputs**: only channel 0 has been tried.
- **Testing the serial ports**, together with the timing board's UART interface.
