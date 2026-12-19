# Input calibration

The driver supports [bin calibration](../how-it-works.md#bin-calibration)
and [input skew correction](../install.md#input-skew). The remaining work
is to check the estimates against measurements.

## Skew calibration

The goal is for two inputs receiving the same edge to report the same time
on average. Choose one input as the reference. A positive skew means that an
input reports the edge later than the reference. This measures relative delay.
The absolute delay shared by the inputs cancels.

Compare the residual skew with zero correction, with the build's
[default table](../how-it-works.md#skew-calibration) and with measured
corrections. Check whether the timing corner that best predicts the
measured bin widths also predicts inter-channel delays. The calibration
oscillator bypasses the path from the pin to the input switch, so the
bin widths alone cannot validate the delay through that path.

### Measuring skew

Two possible ways to deliver a common edge are worth comparing.

- Split one PPS with an SMA T and equal-length cables to the reference input
  and the input under test. Average the differences of paired timestamps.
  Swapping the cables can reveal a mismatch.
- Use the Ethernet PHC's PPS output on JP1 pin 6. Channel 20 captures the
  same edge internally. Move one cable to each input in turn and average its
  paired differences from channel 20. Subtract the corresponding mean for the
  reference input. Repeat the reference measurement at the end to check for
  drift. The MCTC's own periodic output is on JP2 pin 6.

In either case, check that the edges cover the sampling phases. Include any
external circuitry whose delay the correction should cover.
Check whether the measured skew can be reused across boards or FPGA builds.
Compute paired differences before rounding to whole nanoseconds. SatPulseLab
could use [fractional external timestamps](subnanosecond.md#fractional-external-timestamps) and record
timestamps in JSONL as decimal seconds. Convert the mean difference to
nanoseconds for sysfs. With the reference skew set to zero, add the measured
residual to any skew already applied to the input under test.
How to collect fractional differences on a stock kernel remains open.

The internal delay to channel 20 cancels in the single-cable method if
it stays constant. The [timestamp hub delay](../TODO.md#timestamp-inputs-and-delays)
affects comparisons with the system clock and needs a separate measurement.

## Checking bin widths

An independent check of the bin widths could use a PPS source whose phase
drifts relative to the counter. Collect a few thousand edges per input and
compare the distribution across bins with the oscillator's distribution.
A PPS locked to the counter may always land in the same bin. This check needs
access to the bin numbers before rounding to nanoseconds.
