# Sub-nanosecond timing

The [four-phase sampler](../sampler.md) has a nominal resolution of 625 ps.
We can preserve this resolution in userspace by keeping the fraction
when subtracting timestamps. Narrower bins are a separate experiment.

## Fractional external timestamps

The MCTC driver already supports the [Linux PTP core patch](https://github.com/jclark/linux/commit/23169f571cbec129255518d07ab93bf2ffd55608)
on `ptp-extts-frac/v7.4`. With patched headers it advertises
`PTP_TIMESTAMP_FRAC` and supplies `ptp_clock_event.timestamp_frac`.
Both builds use the same [timestamp calculation](../how-it-works.md#bin-calibration).
The [host tests](../build.md#comparing-implementations) check both event layouts.

The remaining work is to use the fraction in an application and check
the full path on a board.

1. Build the [module](../build.md#kernel-module) against the patched
   kernel and request [fractional timestamps](../install.md#reading-timestamps)
   on two inputs receiving the same PPS.
2. Keep the signed fraction through subtraction. For example, 100.625 ns
   arrives as 101 ns with a correction of −0.375 ns. Check both signs and
   a timestamp that rounds into the next second.
3. Compare paired differences with those computed from whole nanoseconds.
   Use the fractional differences for [skew calibration](calibration.md#measuring-skew).

## Sampling experiments

Keep the [sampler interface](../sampler.md) and use the same driver for
each experiment. Compare the widest calibrated bin and the distribution
of timestamp errors with the four-phase 400 MHz design. Check the fitted
sample order and timing at every corner.

- **Eight phases at 400 MHz** give nominal 312.5 ps bins. The
  `eight-phase` branch combines both edges of two 800 MHz sampler clocks.
  Port its sampler to interface 0.1. The prototype used a
  [different timestamp encoding](archive/external-timestamps.md#tick-and-bin-field-separation).
  With the current interface the counter, snapshots, timestamp hub and
  output grid all keep their 2.5 ns tick. See the placement trial in
  [place800.sh](../fpga/test-fourphase/place800.sh).
- **Four phases at 500 MHz** give nominal 500 ps bins and a 2 ns tick.
  The higher frequency affects the whole counter domain. Review the
  counter and divider paths, retime sample alignment if necessary,
  tighten the Gray counter timing constraint and check the matching
  post-fit test. Verify hardware cross-timestamps at the higher rate.

## A TDC in the FPGA design

A further option is a tapped delay line on a few channels. Use LUTs as
buffers, prevent synthesis from removing them and control their placement
and routing. Measure the resulting bin widths by [code density](../how-it-works.md#bin-calibration).
The widest bin sets the worst quantisation error.

We have ruled out a carry-chain experiment because carry lookahead can
make the tap delays uneven and complicate their ordering. See the
[Agilex 5 discussion of carry lookahead](https://community.altera.com/discussions/fpga-device/how-to-achieve-independent-control-of-lut-outputs-in-agilex-5-fpgas/311035) and the
[Agilex 9 discussion of tap delays](https://community.altera.com/discussions/fpga-device/carry-chain-tdc/351924).

If an experiment combines a delay line with four-phase channels, revisit
the core's shared `BINS` parameter. The [register interface](../interface.md#access-and-discovery)
and driver already allow different bin counts on different channels.
