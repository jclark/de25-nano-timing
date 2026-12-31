# Skew calibration

The goal is for two inputs receiving the same edge to report the same time
on average. Choose one input as the reference. A positive skew means that an
input reports the edge later than the reference. This measures relative delay.
The absolute delay shared by the inputs cancels.

Compare the measured skew with the range of delays in the build's `build-info.json`.
Check whether the timing model that best predicts the
measured bin widths also predicts inter-channel delays. The oscillator
used for [bin calibration](../how-it-works.md#bin-calibration) bypasses
the path from the pin to the input switch.

## Measuring skew

Two possible ways to deliver a common edge are worth comparing.

- Split one PPS with an SMA T and equal-length cables to the reference input
  and the input under test. Average the differences of paired timestamps.
  Exchange the two cable branches at the receiving end and repeat the
  measurement to check for unequal branch delays.
- Use the Ethernet PHC's PPS output on JP1 pin 6. Channel 20 captures the
  same edge internally. Move one cable to each input in turn and average its
  paired differences from channel 20. Subtract the corresponding mean for the
  reference input. Repeat the reference measurement at the end to check for
  drift. The MCTC's own periodic output is on JP2 pin 6.

The [calibration program](../calibrate/README.md) carries out the second method.

Use a source that drifts in phase relative to the counter. Check that the
edges cover the whole tick. Include any external circuitry whose delay
the correction should cover. Compare rising and falling edges separately.
Use [fractional external timestamps](../install.md#reading-timestamps).
Keep the signed fractions through subtraction and averaging.

With the reference skew set to zero, add the measured residual to any
[skew correction](../install.md#input-skew) already applied to the input
under test. Repeat the comparison to check the residual. Determine whether
the correction can be reused across temperatures, boards or FPGA builds.
Decide how to save and restore measured corrections for a given signal path.

The internal delay to channel 20 cancels in the single-cable method if
it stays constant. The [timestamp hub delay](../TODO.md#timestamp-inputs-and-delays)
affects comparisons with the system clock and needs a separate measurement.
