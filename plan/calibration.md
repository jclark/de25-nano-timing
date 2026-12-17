# Calibration

| What is being calibrated? | What is measured? | Status |
|---|---|---|
| [Bins within one channel](#bin-calibration) | Four bin centres in picoseconds within a 2500 ps counter period | Implemented |
| [Skew between inputs](#skew-calibration) | The relative delay of each input in picoseconds against a reference input | Planned |

## Bin calibration

The driver [calibrates all channels](../install.md#bin-calibration) once at load.
An idle channel can be recalibrated before a sensitive measurement.
The FPGA switches a ring oscillator onto the channel and counts rising edges
in each bin. The driver derives the centres from the measured widths and
stores the same four values it exposes in `bin_centers/channelN`.
See [how it works](../how-it-works.md#bin-calibration) and the
[reason for calibrating once](../NOTES.md#temperature-sensitivity-of-bin-centres).

An independent check of the bin widths could use a PPS source whose phase
drifts relative to the counter. Collect a few thousand edges per input and
compare the distribution across bins with the oscillator's distribution.
A PPS locked to the counter may always land in the same bin. This check needs
access to the bin numbers before rounding to nanoseconds.

## Skew calibration

The goal is for two inputs receiving the same edge to report the same time
on average. Choose one input as the reference. A positive skew means that an
input reports the edge later than the reference. This measures relative delay.
The absolute delay shared by the inputs cancels.

Bin calibration cannot measure skew. The oscillator bypasses the path from
the pin to the input switch. Keep skew separate from the bin centres so that
recalibrating the bins leaves the skew correction intact.

### Applying the correction

Use the calibrated bin centre to timestamp each edge. Subtract the input's
skew in the driver while the timestamp still has fractional precision, then
round once to whole nanoseconds for Linux PTP. The existing PTP interface
can deliver the corrected timestamp. Measuring skew also needs the fractional
values, since rounding two timestamps before subtracting loses information.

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

In either case, check that the edges cover the sampling phases. Include the
timing board in the signal path if the correction is to include its traces.
Check whether the measured skew can be reused across boards or FPGA builds.
The choice of measurement method and the interface for collecting differences
and supplying corrections to the driver remain open. The method should work
with an unmodified Linux PTP core.

## Other delays

- The driver subtracts 17 timestamp units to locate the start of the bin.
  The [register interface](register-interface.md) should either specify the
  correction or provide timestamps with the pipeline delay already removed.
- The delay between the timestamp hub's two captures affects cross-timestamps
  against the system clock. It needs a separate measurement.
- The internal path from the Ethernet PHC to channel 20 affects comparison
  of the two PHCs. Its delay cancels in the single-cable method if stable.
