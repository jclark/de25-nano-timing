# Skew calibration

The goal is for two inputs receiving the same edge to report the same time
on average. Choose one input as the reference. A positive skew means that an
input reports the edge later than the reference. This measures relative delay.
The absolute delay shared by the inputs cancels.

Compare the measured skew with the range of delays in the build's `build-info.json`.
Check whether the timing model that best predicts the
measured bin widths also predicts inter-channel delays. The oscillator
used for [bin calibration](../doc/how-it-works.md#bin-calibration) bypasses
the path from the pin to the input switch.

## Measuring skew

Compare two ways of delivering a common edge.

- Split one PPS with an SMA T and equal-length cables to the reference input
  and the input under test. Average the differences of paired timestamps.
  Exchange the two cable branches at the receiving end and repeat the
  measurement to check for unequal branch delays.
- Use the divided ring on JP2 pin 40 or the Ethernet PHC on JP1 pin 6. Channel 20 captures the
  same edge internally. Move one cable to each input in turn and average its
  paired differences from channel 20. Subtract the corresponding mean for the
  reference input. Repeat the reference measurement at the end to check for
  drift. The MCTC's own periodic output is on JP2 pin 6.

The [calibration program](../calibrate/README.md) carries out the second method.

Use a source that drifts in phase relative to the counter. Check that the
edges cover the whole tick. Include any external circuitry whose delay
the correction should cover. Use rising edges. The delay of a falling
edge depends much more on the cable, and bin calibration counts rising edges.
Use [fractional external timestamps](../doc/install.md#reading-timestamps).
Keep the signed fractions through subtraction and averaging.

With the reference skew set to zero, add the measured residual to any
[skew correction](../doc/install.md#input-skew) already applied to the input
under test. Repeat the comparison to check the residual. Determine whether
the correction can be reused across temperatures, boards or FPGA builds.
The [calibration file](../calibrate/README.md#calibration-file) identifies the
FPGA image. Keep separate files for different input paths on the same board.

The internal delay to channel 20 cancels in the single-cable method if
it stays constant. The [timestamp hub delay](../TODO.md#timestamp-inputs-and-delays)
affects comparisons with the system clock and needs a separate measurement.

## Internal calibration signal

The program uses one 10–20 cm female-to-female jumper for all 16 PPS
inputs on a bare DE25-Nano. With no 10 MHz source connected, the Ethernet PHC
and the MCTC counter both run from the board's crystal. Their relative
phase can stay fixed, so averaging does little to reduce the bin error.

The [bin calibration](../doc/how-it-works.md#bin-calibration) ring oscillator
supplies a divider that sends the same edge to **JP2 pin 40** (FPGA pin `BV16`) and to channel 20. The jumper takes
the signal back through the entire input path. Leave one end on pin 40
and move the other along the outer row of each header, even pins 14 to 28.
Leave the MCTC periodic output on JP2 pin 6 with its own output register.
The existing extension hooks suffice. The base design and the HPS image
in flash stay unchanged.

Use `--source ethernet` on JP1 pin 6 for comparison and for use when
an add-on board covers JP2. It requires independent clocks, for example
the MCTC on a 10 MHz reference and the Ethernet PHC on the board crystal.
If only JP1 is covered, the jumper from JP2 pin 40 can reach accessible
PPS inputs on the add-on board. Disconnect other drivers from the input
and leave any 50 Ω termination off. A correction measured there includes
the add-on board and ribbon cable. Check agreement with measurements at
the SMA connectors before using it for those inputs.

## Accuracy checks

Dividing the ring selects a subset of its edges. Even if the full ring
samples the tick uniformly, a fixed divisor can favour a few phases.
Uneven coverage alone does not establish that the ring has locked to a
clock. Even perfect bin counts can hide bias within bins. With twelve
equal bins and edges always at their centres, an extra 80 ps of delay
would leave every edge in the same bin.

- Check the distribution of the paired rising edges against the calibrated
  bin widths on both channel 20 and the input under test. Measure the
  output rate and check the ring period against the 5 ns timing budget.
  Check pin 40 returns low after a stop and channel 20 again sees JP1 pin 6.
- Compare `--source fixed` with the default `--source ring`, which varies
  the number of ring cycles between edges. If the results differ, try other
  sequences to test for dependence on the division pattern.
- On the same board and FPGA image, measure all 16 inputs with each source
  using the same jumper and reference input. First compare the ring and
  Ethernet methods with the counter on an independent 10 MHz reference.
  Then repeat the ring measurements on the onboard clock.
- Repeat each run and reconnect the reference input at the end. Compare
  the difference between methods for each channel with the scatter between
  runs and the drift of the reference. Apply the ring corrections and
  measure the residual with the Ethernet method. Use these results to
  decide whether the ring gives comparable accuracy without a 10 MHz source.
