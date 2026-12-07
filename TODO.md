# To do

Jobs that only need doing. Work that needs designing is in [PLAN.md](PLAN.md).

## Without the timing board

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
  - eth0's PHC on the TCXO by the base's setting (`de25-fpga set eth0-clock jp1-3`) while
    the MCTC's counter is on it too: both PHCs at the same rate (channel 16 against the
    counter);
  - `dmesg` names the reference the counter is on; many power cycles;
  - channels 17-20 give events at `ref_rate`, for rates that divide 10 MHz and ones that
    do not (refused); REFOK over minutes with nothing on the SMA, and what pin 1 reads then;
  - the board's 10 MHz signals near 50% duty, as the PLLs need;
  - pulling the SMA source, and a timing board, while each is in use: the lost lock is
    logged, the FPGA PHC gives no time, nothing hangs;
  - the driver loaded again with each `clock` value, including an absent and a pulled
    reference; a reboot (a cold reset of the SoC on this board);
  - the MCTC driver probing before and after eth0, and `PTP_SYS_OFFSET_PRECISE` with the
    counter on a TCXO (the select bit is shared with EMAC1, whose hub it uses);
  - with Signal Tap once: the counter PLL's lock output against its reset, the lock time
    against the 10 ms limit, the 400 MHz while relocking.
- **Testing the existing PPS inputs**: only channel 0 has been tried.
- **Testing the serial ports**, together with the timing board's UART interface.
