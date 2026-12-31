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
the correction should cover. Use rising edges. The delay of a falling
edge depends much more on the cable, and bin calibration counts rising edges.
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

## Internal calibration signal

The [calibration program](../calibrate/README.md) now takes its edges from
the Ethernet PHC on JP1 pin 6. They move through the counter's tick only if
that clock and the counter run from different oscillators. With no 10 MHz
source connected both come from the board's crystal, so every edge falls at
the same place in the tick and averaging cannot remove the bin error.

Generate the edges in the FPGA instead, from the ring oscillator that
[bin calibration](../how-it-works.md#bin-calibration) already uses. It is
independent of every clock on the board, so calibration needs only a jumper
and works the same with or without a 10 MHz source. Calibrate with nothing
else attached to the headers.

- **Signal.** Divide the ring down to a few hundred hertz and send it to
  JP2 pin 6 in place of the periodic output. One jumper from there reaches
  every input on both headers. The base needs no change.
- **Internal copy.** Channel 20 timestamps the same signal while it is
  selected, in place of the Ethernet PHC's output. Its own delay cancels
  when the reference input is subtracted.
- **Selection.** One control bit switches both. Refuse it while the periodic
  output or channel 20 is enabled, and refuse the periodic output while it is
  set. Clear it on reset. Advertise it in INFO and raise the interface version.
- **Ring.** Bin calibration and this signal share one ring. Keep it running
  while either needs it. Starting or stopping one must not disturb the other.
- **Output path.** The periodic output comes from a register that drives only
  the pin. Add the selection without a glitch at the pin and without degrading
  the timing of the periodic output.
- **Driver.** Provide a sysfs file to turn the signal on and off, and turn it
  off when the driver unloads.
- **Program.** Use the new signal and move the fixed end of the jumper to
  JP2 pin 6. The edges no longer advance by a steady step, so drop the choice
  of output period and keep the comparison with channel 20's bin widths.

Model the selection, the shared ring and the driver operation in Lean first.
On a board, check that the edges fill channel 20's bins in proportion to
their widths, with the counter on each kind of reference. A shortfall would
mean that the ring is locking to a clock. Compare the skews with those
measured from the Ethernet PHC and an independent oscillator.
