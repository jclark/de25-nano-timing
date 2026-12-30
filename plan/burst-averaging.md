# Burst averaging

Aim to halve the error in the time difference between two PPS inputs.
Keep the [twelve-phase sampler](../sampler.md) and get several observations
of the same input edge. The main question is whether the reduction in
quantisation error outweighs the jitter added by the burst.

The [calibration oscillator](../how-it-works.md#bin-calibration) is shared
among channels. It supplies unrelated edges to measure bin widths while
the selected input is idle. For burst averaging, each participating input
would have its own gated oscillator. The input edge would start it, and
the timing of the burst would tell us when that edge arrived. Two inputs
must be able to start bursts at the same time.

## Estimate of the arrival time

Suppose the first rising edge of the burst arrives at the sampler after
a delay D from the input edge. If the oscillator period is T, the next
rising edge arrives after D + T, the next after D + 2T, and so on.
Subtract kT from the timestamp of rising edge k, starting at k = 0.
Average those estimates of the first edge. The difference in D between
channels becomes part of the [input skew](skew-calibration.md).

Choose T so that successive edges visit different parts of the bins.
For example, a period of 6.25 ns visits just two positions in a 2.5 ns
tick. Try periods around 6.4 ns and allow a choice of lengths after fitting.
Both the high and low intervals must be long enough for the sampler to
resolve every transition, including at the fastest operating corner.

Estimate each oscillator's period over many bursts. Check for a different
first turn and for drift with temperature. An error of δ in T shifts the
mean of N estimates by (N − 1)δ/2 in magnitude. Fitting a separate period
to each short burst sacrifices precision. Compare both methods and check
whether the period needs tracking between input pulses.

## Precision and jitter

Use the difference of two timestamps for the comparison. Measure its
mean offset and the RMS scatter about that mean separately. Averaging
cannot remove a fixed difference in input delays. With a common source,
sweep the launch phase through a whole tick and vary the relative delay
between inputs. A fixed phase can give very little scatter even when
the offset is wrong.

For independent quantisation errors, averaging N observations would
divide their RMS error by √N. Two effects limit the gain. Samples from a
single burst can revisit the same bins, and jitter from an early turn
affects all later observations. In a first model let the variance of
the added jitter over t nanoseconds be S²t, with S in ps/√ns.
Use measured bin widths in the model and vary the starting phase and
the delay between channels.

As a design target, take about 90 ps RMS from the bins of a pair and
aim for 45 ps. For eight rising edges at periods near 6.4 ns, the model
suggests about 38 ps at S = 4 and 48 ps at S = 6. Measure S on the
Agilex 5 before committing to a full implementation. Try both polarities
only after measuring the high and low intervals separately and comparing
rising and falling bin widths. A longer burst helps only while the gain
from covering more bins exceeds the additional jitter.

## Test core

1. Model the capture and readout in Lean. Derive the RTL and check it
   against the model. Keep this experiment separate from the production
   driver and register interface.
2. Feed four sampler channels from four gated oscillators in place of
   their pins. Start with two matched pairs of about 20 and 23 cells.
   Start all four from one 100 MHz register. Use an independent external
   10 MHz reference for the counter and verify that the start phase drifts.
3. Record 64 transitions per channel in local RAM at 400 MHz. Save the
   tick, bin and direction. With a truncated tick, allow for wrap when
   reconstructing intervals. Read the buffer after the burst stops.
   Check that a missing transition cannot pass as a longer period.
4. Collect about 100,000 bursts. For each channel plot the variance of
   the interval from edge 0 to edge k against elapsed time. Account for
   the quantisation of both endpoints using the measured bins. Estimate
   S from the slope. Also compute the difference between paired channels
   directly for each choice of burst length.
5. Repeat the model with the measured periods and jitter. Compare the
   best estimate with single-edge capture under the same conditions.
   Check temperature sensitivity, simultaneous starts and the effect of
   neighbouring oscillators. A common internal start leaves out the input
   pins and their wiring, so repeat with an external split pulse before
   claiming an improvement at the connectors.

## Integration

If the measurements justify it, try placing oscillators for all 16 PPS
inputs. The two reserved sampler regions are full. Check the added input
delay and its variation between channels. Compare several fitter seeds
and unrelated logic changes. Verify timing, sample ordering and bin
widths at every corner. Consider a subset of inputs if space is tight.
Keep ordinary capture for the 10 MHz references and internal channel.

The existing holding slot takes one event at a time. Buffer the raw
observations near the sampler and try a shared averaging unit at 100 MHz.
Stop each burst after a bounded number of transitions, even if the input
stays high. Define rearming, falling-edge operation, minimum input spacing
and the accounting for an edge arriving while busy. Exercise disable,
reset and clock loss mid-burst. No partial burst should become an event.

Keep one event per resolved input edge at the [sampler boundary](../sampler.md#signals-at-the-boundary).
Check the corrected tick and bin across tick boundaries and counter wrap.
Compare averaging with measured bin centres and with nominal centres.
If nominal centres suffice, the result could use a fine uniform subdivision
of the tick with calibration disabled on that channel. For example, 4096
output bins would encode the estimate without implying that level of
physical precision. The core currently shares one bin count and the driver
limits tables to 128 entries. Evaluate per-channel counts and calculating
uniform centres directly before choosing the encoding.

The starting point for the burst technique is
[Wu and Shi's wave union launcher B](https://lss.fnal.gov/archive/2008/conf/fermilab-conf-08-498-e.pdf).
The [short delay line](delay-line.md) is an alternative if oscillator
jitter or routing costs outweigh the gain.
