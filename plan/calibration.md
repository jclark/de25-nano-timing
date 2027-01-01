# Calibration

The task: think through all the internal offsets and delays between a signal and the time
it is given; for each, how large it is, whether it matters, and whether and how to
compensate for it (in the FPGA, in the driver, or not at all); then decide which need
work, in what order.

## The delays

| Delay | Size | Varies with | Matters for | Now |
|---|---|---|---|---|
| Skew between inputs due to different pin-to-sampler delays | up to about 0.9 ns, from the timing model | every compile; the chip's speed | comparing inputs on different channels | not corrected |
| Unequal bin widths within a channel | 70 to 210 ps on most channels, about 350 ps on one, from the timing model | every compile; the chip's speed | timestamps on one channel, below a clock period | calibrated at load and on request |
| From an edge at the samplers to its timestamp | 16 to 17 quarters (10.0 to 10.6 ns), the same on every channel | nothing (it is in the logic) | the absolute time of every input | a constant in the driver (17 units) |
| Between the hub's two captures (the system counter and the FPGA's counter) | unknown | unknown | the cross-timestamp between the FPGA PHC and the system clock | not corrected |
| EMAC0's PHC's PPS to channel 20, inside the FPGA | unknown | every compile | comparing EMAC0's PHC with the FPGA PHC | not corrected |

The ones that change with every compile cannot be taken from the timing model: its fast
and slow corners differ by about a factor of two, so a correction from it would still
leave tens of picoseconds. They have to be measured on the board.

With temperature they move little. By the timing model (one compile, its 0 and 100 degree
corners of the same chip speed) the skew between inputs change by 0.4 ps a degree
(median) and up to 1.1 ps, the bin centres within a channel by 0.3 ps a degree
(median) and up to 0.7 ps: the routes from the pins are 3 to 4 ns long and change by about
a tenth over the 100 degrees, and the differences between them change in proportion. Over
the 10 degrees of a room that is a few picoseconds, and over the 30 or so from a cold
start to a warm chip 20 to 30 ps at the worst, against an error from the bin widths of
180 ps rms. So a calibration made once, on a board that has warmed up, is enough; to be
confirmed on a board.

These are separate pieces of work. The first two rows are both per channel, but they are
different things, measured in different ways, and neither needs the other.

## Bin calibration

The four sampling instants divide a counter period into bins of unequal width.
[Bin calibration](../install.md#bin-calibration) runs once on all channels at driver load.
An idle channel can be recalibrated before a sensitive measurement.
The FPGA switches a ring oscillator onto the channel's samplers and measures
bin widths by code density. The driver stores and exposes the same table of bin
centres in picoseconds, with equal bins as a fallback if measurement fails.
See [how it works](../how-it-works.md#bin-calibration).

The timing model above suggests little benefit from periodic bin calibration.
To check that a table measured at boot remains useful, compare it with repeated
measurements as the board warms up. Record the FPGA temperatures and the TMP117
where available. Compare changes in each bin centre with the scatter of repeated
bursts at steady temperature.

A PPS independent of the counter reference can check the ring oscillator's result.
It takes about an hour to collect a few thousand edges on one channel. If the
PPS and the counter reference come from the same source, every edge may land in
the same bin.

The driver reads the number of bins from the hardware. A finer
[measurement](subnanosecond.md) would use more bins.

## Skew calibration

One edge can get different timestamps on two inputs. The relative delay is
their skew. The ring oscillator bypasses part of each input path, so the bin
centres do not tell us the skew.

A possible measurement uses the Ethernet PHC's PPS OUT on JP1. Channel 20
timestamps the same edge inside the FPGA. Connect the output to each input
in turn with the same cable. For each input, average the paired differences
between its timestamps and channel 20's. Subtract the mean for a reference
input. This cancels the common output, cable and internal reference delays
provided they stay stable. Check that the pulses cover the sampling phases
and repeat the reference measurement at the end to check for drift.

Keep the fractional timestamps when measuring skew. Apply the correction in
the driver before rounding an event to whole nanoseconds. How to collect the
measurements and supply the corrections to the driver remains open.

## The delay from an edge to its timestamp

Not a constant in the driver, which conflicts
with the driver depending only on the register interface (PLAN.md, the register
interface). Either the FPGA subtracts it before a timestamp goes into the FIFO, so that a
timestamp is of the edge at the samplers, or the interface reports it and the driver
subtracts it. To be decided with the register interface.
