# Calibration

The task: think through all the internal offsets and delays between a signal and the time
it is given; for each, how large it is, whether it matters, and whether and how to
compensate for it (in the FPGA, in the driver, or not at all); then decide which need
work, in what order.

## The delays

| Delay | Size | Varies with | Matters for | Now |
|---|---|---|---|---|
| Offsets between channels: the routes from the pins to the samplers | up to about 0.9 ns, from the timing model | every compile; the chip's speed | comparing inputs on different channels | not corrected |
| Unequal quarter steps within a channel: the four sampling instants not a quarter period apart | 70 to 210 ps on most channels, about 350 ps on one, from the timing model | every compile; the chip's speed | timestamps on one channel, below a clock period | not corrected |
| From an edge at the samplers to its timestamp | 16 to 17 quarters (10.0 to 10.6 ns), the same on every channel | nothing (it is in the logic) | the absolute time of every input | a constant in the driver (17 units) |
| Between the hub's two captures (the system counter and the FPGA's counter) | unknown | unknown | the cross-timestamp between the FPGA PHC and the system clock | not corrected |
| EMAC0's PHC's PPS to channel 20, inside the FPGA | unknown | every compile | comparing EMAC0's PHC with the FPGA PHC | not corrected |

The ones that change with every compile cannot be taken from the timing model: its fast
and slow corners differ by about a factor of two, so a correction from it would still
leave tens of picoseconds. They have to be measured on the board.

With temperature they move little. By the timing model (one compile, its 0 and 100 degree
corners of the same chip speed) the offsets between channels change by 0.4 ps a degree
(median) and up to 1.1 ps, the places of the steps within a channel by 0.3 ps a degree
(median) and up to 0.7 ps: the routes from the pins are 3 to 4 ns long and change by about
a tenth over the 100 degrees, and the differences between them change in proportion. Over
the 10 degrees of a room that is a few picoseconds, and over the 30 or so from a cold
start to a warm chip 20 to 30 ps at the worst, against an error from the steps' size of
180 ps rms. So a calibration made once, on a board that has warmed up, is enough; to be
confirmed on a board.

These are separate pieces of work. The first two rows are both per channel, but they are
different things, measured in different ways, and neither needs the other.

## The steps within a channel

The four sampling instants of a channel are not a quarter period apart. This is what
"calibration" means below; it says nothing about how one channel stands against another.

- The data: for each channel, a table of four values, the place of each step in the
  period. A timestamp is 4 × count + table[channel][quarter].
- Measured on the board, not compiled in, since the steps change with every compile and
  from board to board.
- By code density: edges unrelated to the 400 MHz clock land in each step in proportion
  to its width, so a few thousand edges give the widths.

The edges for code density come from a ring oscillator in the FPGA: a loop of logic that
toggles at a rate set by its own delays, so its edges are unrelated to the clock whatever
the reference is. Switched onto a channel's samplers in place of the input, it gives the
edges for a calibration in under a millisecond, with nothing connected to the board, on
every channel. While it is switched in, the channel does not see its input; on a PPS
channel there is time for that just after each edge.

What is built first is calibration on request:

- In the FPGA: the oscillator and its switch, a count for each step of each channel, a
  bit to start a burst and one that says it is done. Worked out when it is built.
- In the driver: one sysfs file for each channel, which holds the channel's table.
  Reading it gives the table in use. Writing values to it sets the table, so one made
  earlier, or elsewhere, can be put back. Writing the word `calibrate` to it starts a
  calibration of that channel, which runs a burst, reads the counts, works out the table
  and keeps it in memory. Anything else written, an empty line included, is refused. The
  values are whole picoseconds from the start of the clock period, one for each step.
  The counts are not shown: they are only how a burst arrives at the table. Nothing is
  stored on the board.
- Until a channel has been calibrated or its table written, the table is the nominal one
  (equal steps): four-phase capture works without calibration, which only refines it.

The driver is not expected to need to calibrate again as the temperature changes (above).
To confirm it: calibrate again and again while the board's temperature changes, read from
its TMP117, and see how far the widths move. Whether the driver should calibrate by itself
at load is decided after that.

A PPS on the input is not a way to calibrate: a few thousand edges take about an hour, in
which the widths move with temperature; only a channel with a PPS on it is calibrated; and
it does not work at all when the PPS and the counter's reference come from one source (a
GPSDO's PPS and 10 MHz), since every edge then lands in the same quarter. It serves once,
as a check of the ring oscillator's result: a PPS unrelated to the counter's reference, on
one channel for an hour, should give the same widths.

The table should not be fixed at four steps a channel: a finer
measurement ([subnanosecond.md](subnanosecond.md)) would be calibrated the same way with
more steps.

This waits on nothing: it uses no pin.

## The offsets between channels

The routes from the pins to the samplers differ, so one edge on two channels gets two
times. Nothing of the above measures this (the ring oscillator enters after the pin's
route), and its result is not part of the table above: it is one value for each channel.

- It needs one signal on several channels at once.
- How it is measured, and how the values reach the driver, are to be decided.

This waits on the PPS inputs being tested (TODO.md).

## The delay from an edge to its timestamp

Not a constant in the driver, which conflicts
with the driver depending only on the register interface (PLAN.md, the register
interface). Either the FPGA subtracts it before a timestamp goes into the FIFO, so that a
timestamp is of the edge at the samplers, or the interface reports it and the driver
subtracts it. To be decided with the register interface.
