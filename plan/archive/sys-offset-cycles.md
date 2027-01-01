# Reading the counter as PTP cycles

Give the Linux PTP core the MCTC counter as the clock's free-running
cycle counter. The driver adds two callbacks, `getcyclesx64` and
`getcrosscycles`. The FPGA already starts the counter at zero. Document this in the
[register interface](../../doc/interface.md).

## Cycles in Linux PTP

A PHC driver can report a second counter beside the clock's time: one
that no `settime`, `adjtime` or `adjfine` call changes. Linux calls its
value cycles. From `include/linux/ptp_clock_kernel.h`,
`drivers/ptp/ptp_clock.c`, `ptp_chardev.c` and `ptp_vclock.c`:

- The callbacks arrived in v5.19 (`42704b26b0f1`, "ptp: Add cycles
  support for virtual clocks"). `getcyclesx64` mirrors `gettimex64` and
  takes the same pair of system clock readings around the read.
  `getcrosscycles` mirrors `getcrosststamp`.
- Cycles are nanoseconds, not raw counts. A virtual clock starts with a
  multiplier of exactly one.
- **Virtual clocks** are built on cycles. Each has its own time and
  rate, kept in software. A user creates them by writing `n_vclocks` in
  the clock's sysfs directory, on any PHC.
- **Two ioctls** read cycles directly since v6.18 (`faf23f54d366`):
  `PTP_SYS_OFFSET_EXTENDED_CYCLES` and `PTP_SYS_OFFSET_PRECISE_CYCLES`.
  They return the same structures as `PTP_SYS_OFFSET_EXTENDED` and
  `PTP_SYS_OFFSET_PRECISE`, with cycles in place of the clock's time.
  Both return `EOPNOTSUPP` on a driver that supplies no cycle callback.

A driver without the callbacks gets a fallback. The core uses the
clock's own time as cycles. While any virtual clock exists it then
refuses every change to the physical clock with `EBUSY`, because a
change would move all the virtual clocks.

Only `igc`, `mlx5` and `tsnep` supply `getcyclesx64` in v7.4. Each has
a second hardware counter.

## Benefits for the MCTC

The [MCTC counter](../../doc/how-it-works.md#overview) is never written. The
clock's time is a software anchor and rate on top of it. That is the
arrangement the cycle callbacks describe, yet the driver gets the
fallback meant for hardware with one adjustable counter:

- Creating a virtual clock stops `settime`, `adjtime` and `adjfine` on
  the MCTC clock.
- The virtual clocks follow the software time mapping, not the counter.
- The two cycle ioctls fail.

With the callbacks the MCTC clock stays adjustable beside virtual
clocks, and a program can read the counter against the system clock
whatever is steering the MCTC clock. On a 10 MHz reference that
compares the reference itself with the system clock.

## Proposed change

All of it is in `kernel/driver/mctc_main.c`.

- **Nominal time.** Cycles are the tick converted at the nominal rate
  from `FREQ`: `tick × base_mult`, shifted down from Q32 and truncated
  to whole nanoseconds. No anchor, no adjusted rate, no bin correction.
  At 400 MHz the multiplier is exact (2.5 ns). For a rate that does not
  divide 2³² × 10⁹ it carries the rounding the clock's nominal rate
  already has.
- **`getcyclesx64`** takes a `NOW` snapshot with `mctc_now()` under the
  lock, as `gettimex64` does, and converts it this way. The system
  clock readings stay around the `NOW_LO` read. It returns `-EIO` once
  the clock is [invalid](../../doc/how-it-works.md#linux-driver).
- **`getcrosscycles`** uses the same
  [timestamp hub capture](../../doc/how-it-works.md#cross-timestamping) as
  `getcrosststamp` and converts the captured tick the same nominal way.
  It needs no generation check or retry, since the mapping can change
  during capture without affecting cycles. The driver sets it only when it sets
  `getcrosststamp`. The core does not fill it in for a driver that
  supplies `getcyclesx64`.
- **Documents.** Add both callbacks and the two ioctls to the driver
  list in [how it works](../../doc/how-it-works.md#linux-driver).

The driver needs no version check. It already needs v7.2 for
`ktime_get_snapshot_id()`, and that kernel has the callbacks and the
ioctls.

## Unaffected functions

- **External timestamps** stay in the clock's time. Linux has no cycle
  form of an `extts` event, and a virtual clock has no `extts` channels.
- **The periodic output** is requested in the clock's time for the same
  reason.
- **The counter's epoch.** The counter starts at zero when the core
  image loads, so cycles count from then.

## Checks

- Extend the [driver model and proofs](../driver-verification.md) to the
  two callbacks: the tag, delay and value of a successful read, and the
  result once the clock is invalid.
- Add the nominal conversion to the
  [host tests](../../doc/build.md#comparing-implementations).
- On a board:
  - Read both ioctls. Step the clock and change its rate. Check that
    cycles keep the nominal rate and do not step.
  - Compare `PTP_SYS_OFFSET_PRECISE_CYCLES` with
    `PTP_SYS_OFFSET_PRECISE` on an unadjusted clock. The two differ by
    a constant.
  - Create a virtual clock. Check that the MCTC clock still accepts
    `settime` and `adjfine`, and that the virtual clock keeps its own
    time through both.

## Open questions

- **A failed read under a virtual clock.** The core's virtual clock
  ignores the error from the cycle read and uses zero. This already
  happens with the fallback. Decide whether an invalid clock should
  return its last good value instead.
- **Rounding.** Truncation keeps cycles monotonic. Decide whether the
  nearest nanosecond is worth the extra step.
- **Loss of continuity.** A reset or a clock switch breaks the
  counter's continuity. Virtual clocks built on it are then wrong until
  they are set again. Settle this with
  [suspend and resume](../../PLAN.md#open-work).
