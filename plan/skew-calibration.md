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
The [calibration file](../calibrate/README.md#calibration-file) identifies the
FPGA image. Keep separate files for different input paths on the same board.

The internal delay to channel 20 cancels in the single-cable method if
it stays constant. The [timestamp hub delay](../TODO.md#timestamp-inputs-and-delays)
affects comparisons with the system clock and needs a separate measurement.

## Internal calibration signal

The aim is to calibrate all 16 PPS inputs on a bare DE25-Nano with one
female-to-female jumper. With no 10 MHz source connected, the Ethernet PHC
and the MCTC counter both run from the board's crystal. Their relative
phase can stay fixed, so averaging does little to reduce the bin error.

Use the [bin calibration](../how-it-works.md#bin-calibration) ring oscillator
to generate rising edges at a few hundred hertz. Send the divided signal
to **JP2 pin 40** (FPGA pin `BV16`) and to channel 20. The jumper takes
the signal back through the entire input path. Leave one end on pin 40
and move the other along the outer row of each header, even pins 14 to 28.
Leave the MCTC periodic output on JP2 pin 6 with its own output register.
The existing extension hooks suffice. The base design and the HPS image
in flash stay unchanged.

Keep the Ethernet method on JP1 pin 6 for comparison and for use when
an add-on board covers JP2. It requires independent clocks, for example
the MCTC on a 10 MHz reference and the Ethernet PHC on the board crystal.
If only JP1 is covered, the jumper from JP2 pin 40 can reach accessible
PPS inputs on the add-on board. Disconnect other drivers from the input
and leave any 50 Ω termination off. A correction measured there includes
the add-on board and ribbon cable. Check agreement with measurements at
the SMA connectors before using it for those inputs.

## Hardware and software

Model the controls, ring sharing and driver operations in Lean first.
Check the RTL and C against those models.

- **Divider.** Keep it with the FPGA-specific ring source. Launch the
  output and the internal copy from the same divided edge. Retiming that
  edge on the system or counter clock would defeat the measurement.
  The ring currently feeds only asynchronous data inputs. Constrain the
  new clock domain and check pulse widths, reset release and crossings.
- **Selection.** Advertise the feature in INFO and raise the interface
  version. One control bit enables the output and selects the divided
  signal in place of the Ethernet PHC on channel 20. Change source only
  with channel 20 idle. Allow the sampler to settle before enabling capture.
  Leave the periodic output independent.
- **Ring sharing.** For the first implementation, exclude bin calibration
  and skew generation from each other. Reject conflicting requests in
  either order. Preserve the time limit on bin calibration even if the
  counter stops. Check both modes and the actual wiring to channel 20
  and pin 40 in the formal, simulation and post-fit checks.
- **Driver.** Provide a sysfs control with readback. Disable capture on
  channel 20 before restoring its normal source. Bring pin 40 low and
  release the ring on reset, clock failure, shutdown and driver removal.
  Provide a way to recover after the calibration program exits abnormally.
- **Program.** Select the source before enabling channel 20 and release
  the channel before turning the source off, including on retry and exit.
  Show the correct fixed end of the jumper for each method. For the ring,
  estimate the rate from channel 20 for contact detection and detect a
  stopped source. Keep period selection and the steady phase step check
  for the Ethernet method only.

## Accuracy checks

Dividing the ring selects a subset of its edges. Even if the full ring
samples the tick uniformly, a fixed divisor can favour a few phases.
Uneven coverage alone does not establish that the ring has locked to a
clock. Even perfect bin counts can hide bias within bins. With twelve
equal bins and edges always at their centres, an extra 80 ps of delay
would leave every edge in the same bin.

- Check the distribution of the paired rising edges against the calibrated
  bin widths on both channel 20 and the input under test. Extend the
  simulated board tests with irregular periods, sparse phase coverage,
  missed edges and a stopped ring.
- Compare a fixed divisor with small pseudorandom changes in the number
  of ring cycles between edges. Repeat with different sequences to see
  whether the measured skew depends on the division pattern.
- On the same board and FPGA image, measure all 16 inputs with each source
  using the same jumper and reference input. First compare the ring and
  Ethernet methods with the counter on an independent 10 MHz reference.
  Then repeat the ring measurements on the onboard clock.
- Repeat each run and reconnect the reference input at the end. Compare
  the difference between methods for each channel with the scatter between
  runs and the drift of the reference. Apply the ring corrections and
  measure the residual with the Ethernet method. Use these results to
  decide whether the ring gives comparable accuracy without a 10 MHz source.
