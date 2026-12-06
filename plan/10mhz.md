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

- **eth0's PHC**, the Ethernet MAC's PHC. Its source: its own internal clock, or a clock
  from the FPGA.
- **The FPGA PHC** (the timestamper). Its source: a clock made from the board's
  50 MHz, as now, or a 10 MHz input.

10 MHz inputs, on each board: the TCXO (pin 3) and the external input from the SMA
(pin 1). Four with two boards.

What a 10 MHz input can do:

1. **Drive eth0's PHC.** One input at a time.
2. **Drive the FPGA PHC.** One input at a time.
3. **Be measured**: divided down and timestamped on a channel of the FPGA PHC. Any
   number of inputs at once.

One input can drive both PHCs; they then run at the same rate. Measuring the input that
drives the FPGA PHC shows nothing, since it always comes out exact. eth0's PHC is measured
already: its PPS is on internal channel 16.

## Decided

- **One FPGA PHC**, for all 16 channels of both boards, not one per board. The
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

## eth0's PHC driven by the internal TCXO

- **Why**: a better PTP grandmaster. eth0's PHC's holdover is then the TCXO's, much better
  than that of its own clock. Useful with or without any timestamping.
- **What**: the TCXO's 10 MHz (pin 3) through a PLL to 400 MHz, driving the base's
  `emac_ptp_ref_clk` hook; a clock made from the 50 MHz in its place when no board is
  fitted; the overlay setting `altr,f2h_ptp_ref_clk` on `&gmac0`.
- **To find out**: what eth0's PHC does if its clock stops while Linux runs; whether the SPL
  or U-Boot select the FPGA clock before Linux does; that 400 MHz works on a running board.

## Testing

On a board with one timing board fitted, with a GNSS receiver's PPS on an input:

- **The FPGA PHC from the TCXO**: the GNSS PPS measures the TCXO against GNSS; compare with
  the FPGA PHC from the 50 MHz.
- **eth0's PHC from the TCXO**: its PPS on channel 16 shows it running at the FPGA PHC's
  rate when both are from the TCXO.
- **Measured inputs**: each appears on its internal channel at the rate set; the external
  input with a 10 MHz reference connected to the SMA.
- **No board**: the core runs with every clock from the 50 MHz.

## How it is done (2026-12-06)

Implemented in `fpga/src/tsclk.sv`, `fpga/src/ts.sv` and the driver; checked by
`fpga/sim/run-clk.sh` and the proofs in `fpga/formal/`. What the open questions became:

- **The choice is made in front of the PLL**, but not by a PLL's own reference switch: no
  header pin reaches the timestamper's PLL (pin 3 reaches no PLL at all; JP1 pin 1's only
  PLL is the base's system PLL), so each PLL takes its 10 MHz through a clock mux in the
  fabric, changed only while the PLL is held in reset. The timestamper's PLL moved to a
  PLL that can take a fabric reference; the samplers' clocks and placement stay.
- **The FPGA PHC's input** is chosen by the driver when it loads, before it registers the
  clock (module parameter `clock`, default the first TCXO present). An input that is
  absent or does not lock gives reference 0, the board's 50 MHz.
- **eth0's PHC's input** should be chosen by a setting read at boot, like every other choice
  of input (decided): eth0 starts before the driver, so U-Boot's boot script would write it
  into a core register straight after loading the core. As built it is not: the core chooses
  by a fixed rule, once after the reset: JP1's TCXO (waited for up to about 100 ms), else
  JP2's, else reference 0; the next one if a PLL does not lock. That rule, and leaving out
  the SMA inputs, were never decided: a board can be detached, and an absent SMA source is
  detected like any other. The rule should become only the default when nothing is written.
  The core supplies the clock and the overlay asks for it; with the base's dwmac-socfpga and
  TF-A fixes, Linux sets the select bit and eth0's PHC counts it.
- **Measured inputs** are pin channels 17-20, not internal ones, each timestamping every
  Nth edge (`ref_rate`: 1 to 1000 a second, dividing 10 MHz exactly).
- **A reference lost after it was chosen** is reported, not replaced: the driver stops
  giving the FPGA PHC's time until it is loaded again; a counter read never holds the bus
  for long.
- **Reloading the driver** may switch the FPGA PHC's input under a running Linux; nothing
  else does.
