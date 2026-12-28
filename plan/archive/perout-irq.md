# The periodic output's own interrupt, in place of channel 21

> Archived. The output has its own interrupt. The register details below describe the prototype. See [PEROUT](../../interface.md#periodic-output) for the current protocol.

This proposal changed core 0.9 and module 0.6. The text records where core 0.10
and module 0.7 differed from the proposal.

## Drawbacks of channel 21

The MCTC's periodic output (JP2 pin 6) is also the input of channel 21. The driver turns
channel 21 on whenever the output is on, whether or not any program asked for it
(`mctc_write_enable`). Each pulse then puts an event in the FIFO; the event raises the
interrupt; the handler drops the event (when no program asked for channel 21) and calls
`mctc_pout_service`, which looks at `PEROUT`, not at the event, and arms the next edge.

So the driver uses channel 21 only as a doorbell. It never uses the timestamp: it already
knows the edge's time, since it computed the target. Channel 21 is there because the FIFO is
the only source of the MCTC's interrupt, not because anything needs the measurement. The cost:

- every pulse takes a FIFO entry, shared with the real inputs (64 entries; 1000 a second at
  the 1 ms minimum period), and an interrupt;
- a timestamp channel, its samplers and a second output register (`pmon_q`, kept apart from
  `pout_r` so that the pin's register drives nothing else);
- a channel that reaches programs but tells them little: the target they could compute, plus
  a fixed delay from the output register to channel 21's samplers, which is not the delay to
  the pin.

Channel 20 is different and stays: it timestamps EMAC0's PHC's periodic output (JP1 pin 6) on
the MCTC's counter, which ties the two clocks together in hardware.

## Proposed change

Give `PEROUT` an interrupt of its own and remove channel 21.

### Hardware (`fpga/src/ts.sv`)

The system side already sees each pulse begin: `pfr_s != pfr_d` sets `FIRED` and counts
`COUNT`. Add to `PEROUT`:

- `[5]` `IE`, rw: the output's interrupt enabled.
- `[6]` `PEND`, read: a pulse has begun since `PEND` was last cleared. Set where `FIRED` is
  set. Write 1 to clear; writing 0 leaves it. Also clear whenever `EN` is clear (so after a
  counter clock switch, which clears `EN`), and after a reset.
- As built: a write with `[6]` set clears `PEND` and does nothing else (`ARM`, `EN` and `IE`
  in that write are ignored). `ARM` and `EN` are in the same register, and a pulse may begin
  between the handler's read and its write: a write that carried `ARM` 1 could then arm the
  old target again, which the counter has passed.

The interrupt line becomes `irq_en && (!empty || (IE && PEND))`, still registered on `clk_s`
and still gated by `CTRL[0]`. `PEND` is separate from `FIRED` because `FIRED` is cleared only
by arming again: if the driver does not arm again (output being turned off, an edge skipped),
a level interrupt on `FIRED` would stay high.

Remove the output's channel:

- the `tin_i[PEROUT_CH] = pmon_r` input, `pmon_q` and `pmon_r`; `pout_r` stays as it is.
  As built: `PEROUT[4]` (the output's level) was read from `pmon_q`, so one register stays
  beside `pout_r`, as `plv_f`, for that bit alone; `pout_r` still drives only the pin.
- `PEROUT_CH` becomes a plain flag, `HAS_PEROUT` (`PEROUT[31]` says there is an output, as
  now). `PEROUT[12:8]` (the output's channel) reads 0.
- `fpga/ext/logic.svh`: `NCH` 21, `INTERNAL` `0x0010_0000` (channel 20 only), `CAP_B`
  `0x000c_ff00` (bit 21 removed). `PRESCALE` and `REF_INFO` unchanged.

Channel numbers: 0 to 20 unchanged; 21 is gone. Nothing else moves.

### Driver (`kernel/driver/ptp_jclark_mctc.c`)

- `pout_ch` goes; the output is present when `PEROUT[31]` is set.
- `mctc_write_enable` writes only the channels programs asked for.
- Turning the output on sets `IE`; turning it off clears `EN` and `IE`.
- `mctc_irq` reads `PEROUT` as well as draining the FIFO (before the drain, and again after
  one that took events). If `PEND` is set it writes `PEND`
  to clear it, then calls `mctc_pout_service`. Clear before servicing, so that a pulse
  beginning during the service raises the interrupt again rather than being lost. The return
  is `IRQ_HANDLED` if either source was set.
- The once-a-second check stays, as the backstop it is now.
- `n_ext_ts` comes from `INFO` as now, so it becomes 21 by itself.

### Checks

- Formal (`fpga/formal/pout_fv.sv`, `pout.sby`): drop `E2_equal` (`pout_r == pmon_q`) and
  anything else about `pmon_q` (as built, `E2_equal` stays, for `plv_f`). Add: `PEND` rises with each pulse's beginning and only then;
  a write of 1 clears it and a pulse in the same clock is not lost; the interrupt is high iff
  `CTRL[0]` and (FIFO not empty or `IE` and `PEND`). Covers: a pulse raising the interrupt
  with the FIFO empty; `PEND` set again while the driver clears it.
- Simulation (`fpga/sim/tb_ts.sv`, `run-ts.sh`): the pulses are checked now through their
  timestamps on the internal channel; check them on `pout` itself instead (its rising edge
  against the target, its width). Check that a pulse raises `irq` with no channel enabled,
  and the new `INTERNAL` value.
- On a board: the output on JP2 pin 6 at 1 Hz and at 1 kHz with no channel enabled, on a
  scope or into another board's input; `dmesg` free of "not armed" and skipped edges; the
  inputs' events unaffected at 1 kHz.

### Measuring the delay to the pin

`wiring.md` ("Measuring outputs against inputs") has a jumper from pin 6 to an input, the
input's timestamps taken against the internal channel's, and `plan/archive/pps-outputs.md` leaves the
measurement open. For JP1 pin 6 that stays as it is, with channel 20. For JP2 pin 6, without
channel 21, the input's timestamps are taken against the target the driver armed: that gives
the whole delay from the output register through the pin, the jumper and the input pin, which
is what a user of the output and an input needs. Against channel 21 the result is that less
the delay from the output register to channel 21's own samplers, which no one needs on its
own.

## Versions and documents

Core 0.10 and module 0.7 (0.6 was taken by a change made meanwhile). Module 0.7 with core
0.9 would never get the output's interrupt (no `IE`), and module 0.6 with core 0.10 would
never get channel 21's events; either way the output runs only from the once-a-second check.
So module 0.7 refuses an output whose `PEROUT[12:8]` is not 0 (core 0.9 reads 21 there), and
`install.md` says which goes with which.

Documents to bring in line: `README.md` (the internal channels and untested features),
`how-it-works.md` (the `PEROUT` bits, `INTERNAL`, the "Periodic output" section's step 3 and
the lines about channel 21), `plan/archive/pps-outputs.md` (the channel table and the line "The output
is also an internal timestamp channel"), `install.md` (the probe lines "22 channels (internal
0x300000)" and "periodic output, on channel 21", and reading the pulses back with `-i 21`),
`wiring.md` (JP2 pin 6's row, channel 21's row in the channel table, "Measuring outputs against
inputs"), `TODO.md` (the 1 Hz test reads its edges on channel 21).

Not a change to the base: the SoC settings and the base's hooks are untouched; JP2 pin 6 and
channel 20's signal are this design's.
