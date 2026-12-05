# The 10 MHz inputs

The task: support in the FPGA design and the driver for the timing board's 10 MHz inputs.
The first case to cover is one board, on either header.

Each timing board (r0.3; one per header, the same pins on both) has two 10 MHz inputs:

- **The TCXO**, on pin 3, always running: ±0.1 ppm, with its control voltage fixed, so it
  can be up to about 1 ppm off nominal.
- **The external input**, from an SMA through a comparator to pin 1. The comparator is
  always on, so the board drives pin 1 whether or not anything is connected.

Pins 1 and 3 are inputs only: driving them would fight the board. They are the only
header pins that can feed a PLL in the FPGA.

## The clocks, the inputs and their functions

Clocks:

- **ptp0**, the Ethernet MAC's PHC. Its source: its own internal clock, or a clock from
  the FPGA.
- **ptp1**, the FPGA's PHC (the timestamper). Its source: a clock made from the board's
  50 MHz, as now, or a 10 MHz input.

10 MHz inputs, on each board: the TCXO (pin 3) and the external input from the SMA
(pin 1). Four with two boards.

What a 10 MHz input can do:

1. **Drive ptp0.** One input at a time.
2. **Drive ptp1.** One input at a time.
3. **Be measured**: divided down and timestamped on an internal channel of ptp1. Any
   number of inputs at once.

One input can drive both ptp0 and ptp1; they then run at the same rate. Measuring the
input that drives ptp1 shows nothing, since it always comes out exact. ptp0 is measured
already: its PPS is on internal channel 16.

## Decided

- **One FPGA PHC, ptp1**, for all 16 channels of both boards, not one per board. The
  hubs' counter input from the FPGA is one bus shared by all three hubs, so only one FPGA
  counter can have the hardware cross-timestamp. One PHC also keeps every input on one
  timescale.
- **Which input drives which clock is chosen at boot**, not at build time and not while
  running: one core has every path, a setting read at boot chooses, and a clock whose
  chosen input is missing (no board) falls back to one made from the 50 MHz. So one core
  serves no board, one or two, and nothing switches under a running Linux.
- **Measuring**: a measured input is divided down to a rate set by a module parameter of
  the driver, applied when it loads; the default is 1 Hz. chrony takes pulses faster
  than 1 Hz (the refclock option `rate`, with `local` for a stable unsynchronised clock
  such as a TCXO); its filter combines up to 64 samples a poll by default, so up to about
  16 Hz suits it. At such rates the driver's event rate is no concern.

## ptp0 driven by the internal TCXO

- **Why**: a better PTP grandmaster. ptp0's holdover is then the TCXO's, much better than
  that of its own clock. Useful with or without any timestamping.
- **What**: the TCXO's 10 MHz (pin 3) through a PLL to 400 MHz, driving the base's
  `emac_ptp_ref_clk` hook; a clock made from the 50 MHz in its place when no board is
  fitted; the overlay setting `altr,f2h_ptp_ref_clk` on `&gmac0`.
- **To find out**: what ptp0 does if its clock stops while Linux runs; whether the SPL or
  U-Boot select the FPGA clock before Linux does; that 400 MHz works on a running board.

## Testing

On a board with one timing board fitted, with a GNSS receiver's PPS on an input:

- **ptp1 from the TCXO**: the GNSS PPS measures the TCXO against GNSS; compare with ptp1
  from the 50 MHz.
- **ptp0 from the TCXO**: ptp0's PPS on channel 16 shows it running at ptp1's rate when
  both are from the TCXO.
- **Measured inputs**: each appears on its internal channel at the rate set; the external
  input with a 10 MHz reference connected to the SMA.
- **No board**: the core runs with every clock from the 50 MHz.

## Open

- Whether the choice of input can be made in front of the PLL (its 10 MHz reference),
  which leaves the sampler clocks and their placement as they are, or only after it.
  Pin 1 has been test-compiled as a PLL reference (`fpga/test-refclk/`), pin 3 not yet.
- How ptp1's input is chosen at boot.
- How ptp0's input is chosen: ptp0 starts before the driver loads, so the driver cannot
  choose it without switching it under a running ptp0.
