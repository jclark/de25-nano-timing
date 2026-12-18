# Input calibration

The driver already [calibrates the bins](../how-it-works.md#bin-calibration)
within each channel. The remaining correction is the relative delay
between channels. The [sampler](../sampler.md) accounts for its pipeline
delay before reporting the tick and bin.

## Skew calibration

The goal is for two inputs receiving the same edge to report the same time
on average. Choose one input as the reference. A positive skew means that an
input reports the edge later than the reference. This measures relative delay.
The absolute delay shared by the inputs cancels.

Bin calibration cannot measure skew. The oscillator bypasses the path from
the pin to the input switch. Keep skew separate from the bin centres so that
recalibrating the bins leaves the skew correction intact.

### Applying the correction

Add a writable `skew/channelN` file for each advertised channel on the same
platform device as `bin_centers/channelN`. Each file holds one signed decimal
number in nanoseconds, with a decimal point, for example `-1.375`. Reuse the
bin centre conversion routines and store the result in units of 2⁻³² ns.
Default to `0.0` at driver load. User space can save and restore the values
for a particular board, FPGA image and signal path.

Subtract the skew from the bin centre before applying the PHC rate adjustment.
For example, a skew of `1.375` moves the timestamp 1.375 ns earlier at the
nominal rate. The corrected offset can fall outside the 2.5 ns period.
Keep the signed offset through the conversion and round only the final timestamp
to whole nanoseconds for Linux PTP. Applying the correction works on a stock
kernel.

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
