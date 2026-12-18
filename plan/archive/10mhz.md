# The 10 MHz inputs

> Archived. The [clock controller and driver](../../how-it-works.md#clocking-and-10-mhz-references) implement reference selection. Remaining [board checks](../../TODO.md#10-mhz-inputs) are tracked separately.

The task: support in the FPGA design and the driver for 10 MHz inputs on the headers. The
first case to cover is inputs on one header, either one.

Each header has two 10 MHz inputs, the same pins on both:

- **The oscillator input**, pin 3: for an oscillator that runs whenever it is fitted, a
  TCXO for instance.
- **The external input**, pin 1: for a reference that may come and go. Whatever drives the
  pin may drive it whether or not a reference is connected, so the pin can carry a steady
  level or noise.

Pins 1 and 3 are inputs only: what is connected there drives them. They are the only
header pins that can feed a PLL in the FPGA. Nothing need be connected to them: every clock
can be made from the board's 50 MHz.

## The clocks, the inputs and their functions

Clocks:

- **EMAC0's PHC**, the Ethernet MAC's PHC. Its source: its own internal clock, or a clock
  from the FPGA.
- **The FPGA PHC** (the timestamper). Its source: a clock made from the board's
  50 MHz, as now, or a 10 MHz input.

10 MHz inputs, on each header: the oscillator input (pin 3) and the external input
(pin 1). Four in all.

What a 10 MHz input can do:

1. **Drive EMAC0's PHC.** One input at a time.
2. **Drive the FPGA PHC.** One input at a time.
3. **Be measured**: divided down and timestamped on a channel of the FPGA PHC. Any
   number of inputs at once.

One input can drive both PHCs; they then run at the same rate. Measuring the input that
drives the FPGA PHC shows nothing, since it always comes out exact. EMAC0's PHC is measured
already: its PPS is on an internal channel.

## Decided

- **One FPGA PHC**, for all 16 channels of both headers, not one per header. The
  hubs' counter input from the FPGA is one bus shared by all three hubs, so only one FPGA
  counter can have the hardware cross-timestamp. One PHC also keeps every input on one
  timescale.
- **Which input drives which clock is chosen at boot**, not at build time and not while
  running: one core has every path, a setting read at boot chooses, and a clock whose
  chosen input is missing falls back to one made from the 50 MHz. So one core serves
  whatever is or is not connected, and nothing switches under a running Linux.
- **Measuring**: a measured input is divided down to a rate set by a module parameter of
  the driver, applied when it loads; the default is 1 Hz. chrony takes pulses faster
  than 1 Hz (the refclock option `rate`, with `local` for a stable unsynchronised clock
  such as a TCXO's); its filter combines up to 64 samples a poll by default, so up to about
  16 Hz suits it. At such rates the driver's event rate is no concern.

## EMAC0's PHC driven by a 10 MHz input

- **Why**: a better PTP grandmaster. EMAC0's PHC's holdover is then that of the oscillator on
  the input, which can be much better than that of its own clock. Useful with or without any timestamping.
- **Moved to the base** (de25-nano-debian, 2026-12-07): EMAC0's PHC is the base's, not part
  of the MCTC. The base's own PLL and setting (`de25-fpga set emac0-clock`, naming a header
  pin or the board clock; off by default; a pin is checked once at boot) do it, and this
  design has no part in it.

## Testing

With a 10 MHz oscillator on pin 3 of one header and a GNSS receiver's PPS on an input:

- **The FPGA PHC from the oscillator input**: the GNSS PPS measures the oscillator against
  GNSS; compare with the FPGA PHC from the 50 MHz.
- **EMAC0's PHC from the oscillator input**: its PPS on its internal channel shows it running
  at the FPGA PHC's rate when both are from the same input.
- **Measured inputs**: each appears on its channel at the rate set; the external input with
  a 10 MHz reference connected to pin 1.
- **Nothing connected**: the core runs with every clock from the 50 MHz.

## How it is done (2026-12-06)

Implemented in `fpga/src/tsclk.sv`, `fpga/src/ts.sv` and the driver; checked by
`fpga/sim/run-clk.sh` and the proofs in `fpga/formal/`. What the open questions became:

- **The choice is made in front of the PLL**, but not by a PLL's own reference switch: no
  header pin reaches the timestamper's PLL (pin 3 reaches no PLL at all; JP1 pin 1's only
  PLL is the base's system PLL), so each PLL takes its 10 MHz through a clock mux in the
  fabric, changed only while the PLL is held in reset. The timestamper's PLL moved to a
  PLL that can take a fabric reference; the samplers' clocks and placement stay.
- **The FPGA PHC's input** is chosen by the driver when it loads, before it registers the
  clock (module parameter `clock`, default the first oscillator input present). An input that is
  absent or does not lock gives reference 0, the board's 50 MHz.
- **EMAC0's PHC's input** is the base's (since 2026-12-07): off by default; a setting read at
  boot names a header pin or the board clock; a pin is checked once (about 10 MHz there, its
  PLL locked), and if it fails the base makes the clock from the board clock instead, so the
  clock Linux is told about is always there. The first version of this design chose EMAC0's
  input itself by a fixed rule (JP1 pin 3, else JP2 pin 3, else reference 0), which was
  never decided and is gone.
- **Measured inputs** are pin channels 16-19, not internal ones, each timestamping every
  Nth edge (`ref_rate`: 1 to 1000 a second, dividing 10 MHz exactly).
- **A reference lost after it was chosen** is reported, not replaced: the driver stops
  giving the FPGA PHC's time until it is loaded again; a counter read never holds the bus
  for long.
- **Reloading the driver** may switch the FPGA PHC's input under a running Linux; nothing
  else does.
