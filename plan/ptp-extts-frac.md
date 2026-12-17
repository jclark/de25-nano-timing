# Fractional external timestamps for Linux PTP

The proposed change adds one request flag to `PTP_EXTTS_REQUEST2`.
It lets an application use the fraction of a nanosecond that the driver
would otherwise discard. Existing drivers need no changes.

## Userspace contract

If a request to enable external timestamps with `PTP_EXTTS_FRAC` succeeds,
the caller may interpret `ptp_extts_event.t.reserved` for the requested
channel as a signed 32-bit two's complement integer in units of 2⁻³² ns.
Add this correction to the time given by `t.sec` and `t.nsec`.

Without the flag the existing contract is unchanged.

The driver rounds to the nearest nanosecond, with ties rounded up.
The correction therefore lies in [−0.5, +0.5) ns. Rounding can carry
into the next second.

| Time of edge (ns) | `sec` | `nsec` | `reserved` (hex) | Correction (ns) |
|---:|---:|---:|---:|---:|
| 100.000 | 0 | 100 | `00000000` | 0 |
| 100.125 | 0 | 100 | `20000000` | +0.125 |
| 100.500 | 0 | 101 | `80000000` | −0.5 |
| 100.625 | 0 | 101 | `a0000000` | −0.375 |
| 999999999.750 | 1 | 0 | `c0000000` | −0.25 |

The flag asks for a guarantee about the events. A supporting driver
always supplies the fraction, even if another application enabled the
channel first or enables it again without the flag. This also covers
events already queued when the request succeeds. All readers can receive
the same bytes. No per-reader mode or output flag is needed.

## Compatibility

For an otherwise valid enable request on a supported edge and channel,
the existing checks in `ptp_extts_request()` give these results.

| Kernel and driver | Result with `PTP_EXTTS_FRAC` |
|---|---|
| Kernel predates the flag but supports `PTP_EXTTS_REQUEST2` | `EINVAL` for an unknown request bit |
| Updated kernel, existing driver | `EOPNOTSUPP` before the driver's `enable()` is called |
| Updated kernel, driver advertises the flag | The core passes the request to the driver. Success guarantees the fraction |

An application that can use whole nanoseconds may retry without the flag.
The original `PTP_EXTTS_REQUEST` masks out unknown bits, so its success
cannot give this guarantee.

## Kernel changes

1. In [the UAPI header](https://github.com/torvalds/linux/blob/master/include/uapi/linux/ptp_clock.h),
   define `PTP_EXTTS_FRAC` (proposed bit 5) and include it in
   `PTP_EXTTS_VALID_FLAGS` only. Leave `PTP_EXTTS_V1_VALID_FLAGS` and the
   layout of `struct ptp_clock_time` unchanged. Document the interpretation
   of `reserved` for external timestamps.
2. In [the kernel header](https://github.com/torvalds/linux/blob/master/include/linux/ptp_clock_kernel.h),
   put `u64 timestamp` and `s32 frac` together in an anonymous struct in
   the existing `ptp_clock_event` union. Keep the name `event.timestamp`.
   A driver setting `PTP_EXTTS_FRAC` in `ptp_clock_info.supported_extts_flags`
   must initialise `event.frac` for every `PTP_CLOCK_EXTTS` event.
3. In [the PTP core](https://github.com/torvalds/linux/blob/master/drivers/ptp/ptp_clock.c),
   pass the correction to `enqueue_external_timestamp()` and write it to
   `dst->t.reserved` on every enqueue. Use zero for other events, including
   `PTP_CLOCK_EXTOFF`.

The same capability bit that [the ioctl handler](https://github.com/torvalds/linux/blob/master/drivers/ptp/ptp_chardev.c)
checks must guard the read of `event->frac`. Existing drivers can leave
parts of a stack-allocated event uninitialised. For example, in
`ptp_clock_event()`, before distributing the event to the queues,

```c
s32 frac = 0;

if (event->type == PTP_CLOCK_EXTTS &&
    (ptp->info->supported_extts_flags & PTP_EXTTS_FRAC))
        frac = event->frac;
```

## Drivers and applications

The MCTC driver can keep the fractional part it already computes in
`mctc_event_ns()` after bin calibration, any future skew correction and
clock rate adjustment. Both parts of the timestamp must refer to the
same PHC, including when chrony is steering it.

An in-tree candidate is [ClockMatrix](https://github.com/torvalds/linux/blob/master/drivers/ptp/ptp_clockmatrix.c).
Its triggered read gets the fractional byte in `buf[0]` and discards it.
Check what that byte measures on hardware before proposing a driver patch.

SatPulseLab can subtract two timestamps by first subtracting the integer
nanoseconds, then adding the difference of the signed fractions scaled by
2⁻³². Widen before subtracting the fractions to avoid signed overflow.
Write timestamps as decimal seconds in JSONL. For
[PHC-referenced chrony samples](https://github.com/jclark/satpulse/issues/257),
SatPulse can subtract the fractional part of the measured edge from the
true-time-minus-PHC offset alongside the receiver's pulse correction.

## Checks for a patch series

- Extend `testptp` to request and display the fraction. Check rejection
  on an unchanged driver and successful retry without the flag.
- Exercise the values in the table, including the half-nanosecond tie
  and second rollover. Check that reusing a queue slot clears an old
  fraction for an event without one.
- Open the same PHC twice. Enable one channel with and without the flag
  in both orders. Check that both readers see the same whole nanoseconds
  and the requesting reader always gets the correction.
