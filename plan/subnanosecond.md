# Sub-nanosecond timing

Four-phase capture has a nominal resolution of 625 ps. The driver already
stores [calibrated bin centres](calibration.md#bin-calibration) in units of 2⁻³² ns.
It rounds each external timestamp to whole nanoseconds for Linux PTP.
For a time interval counter, we would like to subtract two timestamps before
rounding. Measuring [input skew](calibration.md#skew-calibration) needs the
same precision. Applying a known skew correction can work on a stock kernel.

## Fractional external timestamps

The [Linux PTP core patch](https://github.com/jclark/linux/commit/23169f571cbec129255518d07ab93bf2ffd55608)
on `ptp-extts-frac/v7.4` implements `PTP_TIMESTAMP_FRAC` for
`PTP_EXTTS_REQUEST2`. If the request succeeds, `ptp_extts_event.t.nsec_frac`
is a signed correction in units of 2⁻³² ns to add to the rounded timestamp.
For example, an event at 100.625 ns is reported as 101 ns with a correction
of −375 ps.

The same MCTC driver source must build against kernels with and without
the patch. Use `#ifdef PTP_TIMESTAMP_FRAC` to detect support in the target
kernel headers.

- With the flag defined, advertise it in `supported_extts_flags` and set
  `ptp_clock_event.timestamp_frac` on every external timestamp.
- Without it, keep reporting whole nanoseconds and omit all references to
  the new event field.

Share the timestamp calculation between both builds. Apply bin calibration,
any future skew correction and the PHC rate adjustment before rounding.
Build against both kernels and check that the same inputs give identical
whole nanoseconds. On the patched kernel, also check that adding the signed
fraction recovers the value before rounding.

## Sampling experiments

The board uses a 400 MHz counter and four samples per period. The driver discovers the bin count on each channel.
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
