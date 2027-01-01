# The PPS outputs

> Archived. The [periodic output](../../doc/how-it-works.md#periodic-output) is implemented. Interface 0.1 uses whole ticks for targets and widths. See the [remaining measurements](../../TODO.md#periodic-output).

Pin 6 of each header is a PPS output.

- **JP1 pin 6** carries EMAC0's PHC's periodic output: EMAC0's PPS, controlled through
  EMAC0's PHC's standard periodic-output (perout) interface. The pin is the base design's, not
  this design's, so changing what it carries is a change to the base. The same signal is
  timestamped inside the FPGA on an internal channel.
- **JP2 pin 6** carries the MCTC's periodic output, described here.

## The MCTC's periodic output

One output, on JP2 pin 6, with a fake ground beside it on pin 5, controlled through the MCTC's
PHC's standard periodic-output interface: period (1 ms or longer), start time or phase, and
pulse width (`PTP_PEROUT_DUTY_CYCLE`; half the period when not given).

### Principle

Every rising edge is computed from the PHC's time, never from the edge before it. The PHC's
time is kept in the driver (an anchor and a rate over a free-running counter), so for each
edge the driver works out the counter value at which the PHC will read the wanted time, and
the hardware raises the pin when the counter reaches that value. An error in one edge cannot
carry into the next, and the output cannot drift from the PHC.

(The other way is a generator that free-runs from a start time and a period in clock cycles,
corrected in step with the clock's frequency adjustments: am65-cpts works so, and its output
drifts from its PHC. igb and igc compare each edge against the PHC, and mlx5, whose time is in
software as here, programs each edge's counter value as it comes.)

### Hardware (`ts.sv`)

- A target (64 bits, in timestamp units) and a width (64 bits), written by the driver while
  the output is not armed; an arm bit; an enable bit.
- On the counter clock: when armed and the counter equals the target, the output rises, once
  per arming; it falls when the counter equals target + width. The comparisons are
  pipelined, and the counter they use runs ahead by the pipeline's depth, so the output
  register changes on the clock edge that loads the target value into the counter.
- The output register changes only on the counter clock: the edge is on a 2.5 ns grid (the
  low two bits of the target are ignored). Finer placement (a double-rate output cell) is
  left until a measurement asks for it.
- The fall uses a copy of target + width taken when the output rises, so the driver can
  program the next target while the pulse is still high.
- When it fires the hardware disarms itself and counts the pulse. Disarming by the driver
  cancels a pulse that has not started and leaves one that has.
- Clearing the enable bit, a counter clock switch, or the counter's PLL losing its lock puts
  the output low at once.
- The output has an interrupt of its own: a pulse's beginning sets `PEND` in `PEROUT`, which
  raises the interrupt while `IE` is set, and at it the driver programs the next edge. The
  output is not a timestamp channel and uses no FIFO entry (it was channel 21 at first, used
  only for its event's interrupt: `NOTES.md`, "Periodic output").

### Driver

- For each edge: target = the counter value at which the PHC reads the edge's time, to the
  nearest counter clock. The edge's time is start + n x period (or phase + n x period),
  whatever happened to earlier edges.
- A target is written only if it is 100 us or more ahead; otherwise the edge is skipped
  (and logged) and the next one taken.
- `adjfine`, `adjtime` and `settime` program the pending edge again from the new rate or
  time, if it is far enough ahead to be cancelled safely.
- Re-arming goes by the hardware's state (not armed, while the output is on), looked at on
  the output's interrupt and once a second, so the once-a-second look alone keeps the
  output going.

### Channel numbers

With the output the channels are renumbered, so that the two headers are alike and the
internal channel comes last:

| Channel | |
|---|---|
| 0 to 7 | JP1 inputs |
| 8 to 15 | JP2 inputs |
| 16, 17 | JP1's 10 MHz inputs (references 1, 2) |
| 18, 19 | JP2's 10 MHz inputs (references 3, 4) |
| 20 | EMAC0's PHC's periodic output (internal) |

### Checks

- Lean: the driver's conversion of a time to a target (within one grid step, monotonic).
- SymbiYosys, on `ts.sv`: one pulse per arming, at the target, of the width written; low
  when disabled; the arm handshake across the two clocks; `PEND` set by each pulse's
  beginning and only by that, and the interrupt.
- Simulation (`run-ts.sh`): pulses through the registers as the driver makes them, the
  clock on which each rises and falls, and each one's interrupt with no channel enabled.

## Open questions

- What JP1 pin 6 carries is the base's to decide: EMAC0's PHC's output, as now, or a choice.
- The delay from the output register to the pin (measured with a jumper from JP2 pin 6 to an
  input, the input's timestamps against the times asked for: that is the whole delay
  through the pin, the jumper and the input pin).
