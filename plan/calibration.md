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
| eth0's PHC's PPS to channel 16, inside the FPGA | unknown | every compile | comparing eth0's PHC with the FPGA PHC | not corrected |
| The timing board's input path: a bus switch on each input; tracks the same length on every channel | the switch about 0.1 to 0.4 ns (an estimate), the same chip for all eight channels of a board | the board | absolute time; comparing the two boards | not corrected |

The ones that change with every compile cannot be taken from the timing model: its fast
and slow corners differ by about a factor of two, so a correction from it would still
leave tens of picoseconds. They have to be measured on the board. All of them also move
with the chip's temperature and voltage.

## Ideas so far

For the two per-channel delays:

- Four values per channel (the three quarter positions and the channel's offset), used as
  a table: corrected time = 4 × count + table[channel][quarter].
- Measured on the board and given to the driver at boot, not compiled in, since they
  change with every compile and from board to board. How they reach the driver is to be
  decided.
- The quarter widths by code density: edges unrelated to the 400 MHz clock (a PPS will
  do) land in each quarter in proportion to its width, so a few thousand edges give the
  widths.
- The channel offsets need one signal on several channels at once.

These wait on the PPS inputs being tested (TODO.md).

For the delay from an edge to its timestamp: not a constant in the driver, which conflicts
with the driver depending only on the register interface (PLAN.md, the register
interface). Either the FPGA subtracts it before a timestamp goes into the FIFO, so that a
timestamp is of the edge at the samplers, or the interface reports it and the driver
subtracts it. To be decided with the register interface.
