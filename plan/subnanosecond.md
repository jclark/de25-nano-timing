# Sub-nanosecond timing

Four-phase capture has a nominal resolution of 625 ps. The driver already
stores [calibrated bin centres](calibration.md#bin-calibration) in units of 2⁻³² ns.
It rounds each external timestamp to whole nanoseconds for Linux PTP.
For a time interval counter, we would like to subtract two timestamps before
rounding. [Skew calibration](calibration.md#skew-calibration) needs the same
precision internally and should work on a stock kernel.

## Linux's PTP core

The [fractional external timestamp proposal](ptp-extts-frac.md) adds
`PTP_EXTTS_FRAC` to `PTP_EXTTS_REQUEST2`. A successful request guarantees
that `reserved` in `struct ptp_clock_time` carries a **signed correction**
in units of 2⁻³² ns relative to `sec` and `nsec` rounded to the nearest nanosecond.
A reader that understands the extension adds the correction to the rounded
timestamp. For example, an event at 100.625 ns would be reported as 101 ns
with a correction of −375 ps.

Enabling external timestamps affects the channel. Other readers may receive
the same events. Truncating to whole nanoseconds would bias those readers
early by about half a nanosecond for uniformly distributed fractions.
Rounding preserves their current timestamps, including a carry into the next
second. A supporting driver supplies the correction on every external
timestamp. Existing drivers need no changes.

Background: the uapi header already says the field "is included for sub-nanosecond
resolution, should the demand for this ever appear". It came with Richard Cochran's first
PHC series (2010), and in 2011 he wrote that people from test and measurement had asked
him for sub-nanosecond time from the kernel. A later discussion of using it for extts is
remembered but not yet found.

## The driver

Keep the fractional part through the bin lookup, any future skew correction
and conversion at the adjusted clock rate. The signed correction is the
difference between that result and the whole nanosecond delivered to PTP.

If an upstream change is impractical, investigate a separate device for
fractional events or paired differences. A second free-running PHC reporting
native ticks would need a way to describe its units and keep applications
from interpreting those ticks as nanoseconds. These are alternatives under
discussion. The normal PHC continues to use standard PTP units.

## Sampling experiments

The four-bin driver targets a 400 MHz counter and four samples per period.
Faster sampling is independent of how user space receives a timestamp.

- **Eight phases** are an experiment on the `eight-phase` branch. Two 800 MHz
  sampler clocks use both edges to give eight samples per 400 MHz counter
  period, nominally 312.5 ps apart. The experiment changes the pipeline delay,
  timestamp units and periodic output grid. The four-bin driver rejects that
  geometry. See also the placement trial in `fpga/test-fourphase/place800.sh`.
- **Four phases at 500 MHz** give 500 ps nominal bins and a 2 ns output grid.
  Splitting the counter and retiming the transfer between phases can meet
  timing, but the result is sensitive to placement. Check setup, hold, sample
  order and hardware cross-timestamps before considering a change of clock.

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
