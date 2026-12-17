# Sub-nanosecond timing

The task: timestamps finer than a nanosecond, from the FPGA design through the driver to
user space. The FPGA now samples eight times per 2.5 ns period. Linux PTP still delivers
whole nanoseconds, so the final rounding can cost more than the sampling error.

The driver part needs the PTP core part, and a TDC is of use only once both are done.

This comes after calibration ([calibration.md](calibration.md)). Four-phase capture works
without calibration and only gains from it; a TDC's output means nothing without it,
since nothing in the design sets its step. So the calibration is built and tried on
four-phase capture first.

## Linux's PTP core

Extend the extts interface: the third field of `struct ptp_clock_time` (`reserved`, after
`sec` and `nsec`) carries a 32-bit unsigned binary fraction of a nanosecond, turned on by
an extts request flag. The kernel's internal event, which carries whole nanoseconds, is
extended to carry it too.

Background: the uapi header already says the field "is included for sub-nanosecond
resolution, should the demand for this ever appear". It came with Richard Cochran's first
PHC series (2010), and in 2011 he wrote that people from test and measurement had asked
him for sub-nanosecond time from the kernel. A later discussion of using it for extts is
remembered but not yet found.

## The driver

Pass on the fraction already calculated when the driver applies the calibrated
step centre and clock rate. Keep rounding to the nearest nanosecond for callers
that request whole nanoseconds.

## Sampler clocks at 800 MHz

A step between four-phase capture and a TDC: run the sampler clocks at 800 MHz, for
312.5 ps steps (eight samples per counter period, 3,200,000,000 units per second). The
PLL's VCO already runs at 3200 MHz, so the steps are exact.

The design samples on both edges of two 800 MHz clocks, at 0 and 90 degrees.
A third clock at 135 degrees aligns the streams. Four clocks with rising edges only would
need four LABs for a channel's samplers (a LAB takes two clocks), and four clocks measured
worse than two with both edges at 400 MHz (NOTES.md, variants R and D). Steps of 156.25 ps
(four clocks, both edges) are below what routing skew allows; that is the TDC's ground.

Only the samplers and a first stage that brings each pair of 800 MHz periods together run
at 800 MHz. The counter and everything after stay at 400 MHz.

A trial (`fpga/test-fourphase/place800.sh`: 16 channels on the header pins, each header's
samplers in the design's placement region) shows from the timing model that it can be done
and what it gains:

- The clock network's shortest period is 1.176 ns (850 MHz); 800 MHz has 0.074 ns in hand.
- Hops of 180 degrees of 800 MHz (625 ps), the four-step scheme at twice the rate, fail by
  0.1 to 0.25 ns. With one more stage and no hop shorter than 270 degrees (937.5 ps), the
  hops meet timing in two fitter seeds of three and miss by about 0.02 ns in the third:
  see [the alignment stages](../NOTES.md#eight-samples-per-counter-period) for the solution.
- The counter's side at 400 MHz, taking two 800 MHz periods on each of its clocks, meets
  timing.
- The sampling instants are as uneven as at 400 MHz (up to about 400 ps from their exact
  places), so the steps run from almost nothing to about 700 ps, where the 400 MHz
  design's run from about 280 to 980 ps. Without calibration that is no gain. With the
  instants known exactly, the rms error of a timestamp from the steps alone is 105 to
  120 ps on the median channel and 150 to 170 ps on the worst (90 ps if the steps were
  equal); the 400 MHz design's is about 200 ps and 210 ps (180 ps).

The [eight-step design](../how-it-works.md#timestamp-resolution) uses the same
calibration interface with eight centres per channel. Check the fitted sample order
at every timing corner, then compare repeated histograms with the four-step design.
In particular, check for empty bins and how much the centres move as the chip warms up.
The figures above are estimates for the trial layout.

### Keeping timing stable across builds

The reserved regions in `fpga/assignments.qsf` constrain the input samplers.
The 800 MHz registers that align their outputs can still move when an unrelated
part of the base design changes. The tightest transfers have no combinational
logic between registers. Both the data route and the relative arrival times of
the two clocks matter.

1. Compare clean builds across several fitter seeds, with and without HDLCD in
   the base. Use the same seeds for each comparison. Check setup and hold at
   every corner, including the handoff to 400 MHz.
2. Use the register locations in the timing reports to try
   [specific placement assignments](https://docs.altera.com/r/docs/683641/25.3.1/quartus-prime-pro-edition-user-guide/location-assignment-optimization-guidelines)
   for the alignment stages. Start with the transfers from 180° to 135°
   (`d2` to `x2` and `m3` to `x3`) across all channels. Check the paths on
   either side too, since moving a register changes both paths.
3. If the same placements still give variable timing, investigate
   [reusing a fitted partition](https://docs.altera.com/r/docs/683247/25.1.1/quartus-prime-pro-edition-user-guide-block-based-design/design-block-reuse-flows).
   Determine which data routes and clock trees Quartus can preserve and which
   connections cross the partition boundary.

Check calibration reuse separately. Compare `window6.txt` across builds for
changes in sample spacing and in each channel's phase 0 relative to channel 0.
The internal calibration measures only the spacing. Confirm the
[offsets between channels](calibration.md#the-offsets-between-channels) with
external measurements before reusing an offset table across FPGA images.

## A TDC in the FPGA design

A delay line on a few channels, for a step well under 625 ps. It needs its own
calibration, by code density: edges unrelated to the clock land in each step in proportion
to its width, so a few thousand of them give the widths.

Which kind of delay line is to be found by building both and measuring them by code
density:

- A carry chain, the usual choice on older devices. There is no primitive for it as there
  is on Xilinx devices: it is inferred from an adder, or built from the low-level logic
  cell (`tennm_logic_module`), and placed by hand. On Agilex the chain has carry
  lookahead: the carry skips ahead by cells, then half LABs, then whole LABs (said of
  Agilex 5 in
  [one Altera Community thread](https://community.altera.com/discussions/fpga-device/how-to-achieve-independent-control-of-lut-outputs-in-agilex-5-fpgas/311035)).
  Altera's reply in
  [another](https://community.altera.com/discussions/fpga-device/carry-chain-tdc/351924),
  on Agilex 9, says what follows from that: the steps are very uneven, the taps are not
  sure to come in order of delay, each step needs its own calibration, and the steps are
  small enough to be hard to calibrate. It gives about 30 ps as possible, but not
  consistently.
- A chain of LUTs used as wires, each kept from being optimised away, with placement and
  routing fixed by hand. Both threads recommend it as more consistent on Agilex. Its
  step is a LUT and its routing, so coarser than a carry cell's; neither thread gives a
  figure.

The measure of each is its widest step after calibration, not its average step: the
widest step sets the worst error.
