# Multi-channel timestamping clock register interface, version 0.3

The [DE25-Nano design](how-it-works.md#register-map) implements this
version. Older prototypes used a different ID and different time units.

An MCTC has one free-running counter, timestamp inputs, a FIFO and one
level interrupt. It may also have selectable clock references, channel
dividers, bin calibration and one periodic output. A platform may feed
the counter to a system timestamp hub. Platform wiring and access to
that hub are outside the register interface.

## Time

One tick is one counter clock period. FREQ gives the nominal number of
ticks per second. The unsigned 64-bit counter advances by one on each
clock edge, modulo 2⁶⁴. Tick t begins on the edge that loads t. It is
zero when the design is configured, and nothing else writes it. NOW, the counter supplied to a hub, event
ticks and output targets use this same scale. Widths are in ticks.
Adjusting the software clock leaves the counter alone.

The time of an event is tick + fraction / 65536. The FPGA accounts for
sampling and pipeline latency and applies the sampler calibration for
both directions. Zero is the start of the tick and 65535 is the last
position before the next tick. Even at tick 2⁶⁴ − 1, rounding within a
tick never changes the reported tick.

At 400 MHz, NOW and output targets use a 2.5 ns grid and the event
fraction has a step of about 0.038 ps. The driver scales the timestamp
at the current PHC rate and subtracts the channel's signed input skew
at that rate. Neither correction applies to NOW or output targets.

## Access and discovery

Use one aligned little-endian 32-bit transaction per access in a
256-byte region. Offsets below are hexadecimal bytes. A read takes
effect once when accepted. A posted write must be followed by a read
of a register without read side effects, such as STATUS, before relying
on its completion. Serialise access to each multiword operation and
each index and its data. One owner controls the device.

Write zero to reserved bits. Reserved bits and unused offsets
read zero and ignore writes. Read-only registers ignore writes.
Write-only registers read zero. Absent optional blocks read zero and
ignore writes. A channel mask uses bit n for channel n. Bits for
nonexistent channels read zero and ignore writes.

| Offset | Register | Access | Fields |
|---|---|---|---|
| 00 | ID | R | 0x4D435431 (MCT1) |
| 04 | INFO | R | 7:0 channels, 15:8 log₂ FIFO depth, 19:16 external reference count, 20 falling edges, 21 periodic output, 22 calibration, 23 skew source |
| 08 | FREQ | R | Nominal counter frequency in Hz, 1 to 2³² − 1 |
| 0C | STATUS | R | 0 LOCKED, 1 SWITCHING, 2 SWITCH_FAIL, 3 LOCK_LOST, 6:4 active reference, 7 NOW_FAILED, 8 MEASURED, 9 RESET, 28:16 FIFO level |
| 10 | CTRL | RW | 0 interrupt enable |
| 14 | CLEAR | W | 0 clear queue, accounting and sticky faults |
| 18 | ENABLE | RW | Rising edge mask |
| 1C | INTERNAL | R | Mask of channels internal to the device |
| 20 | NOW_LO | R | Take snapshot, return low word |
| 24 | NOW_HI | R | High word of that snapshot |
| 28 | EVT | R | 31 valid, 30 falling, 23:16 channel, 15:0 unsigned Q16 fraction of tick |
| 2C | EVT_LO | R | Low word of popped tick |
| 30 | EVT_HI | R | High word of popped tick |
| 34 | CLKSEL | RW | 2:0 requested reference |
| 38 | REFOK | R | Bit k − 1 indicates reference k present |
| 3C | FALLING | RW | Falling edge mask |
| 40–5C | MISSED | R | Eight words, four wrapping byte counters per word |
| 60 | REFINFO | R | One byte per external reference |
| 64 | REFFREQ | R | Common nominal external reference frequency in Hz |
| 68 | DIVMASK | R | Mask of channels with a divider |
| 6C | PEROUT | RW | Output control and status |
| 70, 74 | TARGET_LO, TARGET_HI | RW | Output target, low word first |
| 78, 7C | WIDTH_LO, WIDTH_HI | RW | Pulse width, low word first |
| 80 | VERSION | R | 31:16 major, 15:0 minor, 0x00000003 with skew source, otherwise 0x00000002 |
| 84 | IDLE | R | Mask of channels acknowledged disabled |
| 88 | UNCERTAIN | R | Mask of channels whose missed counts may be incomplete |
| 8C | CHSEL | RW | 4:0 channel for CHINFO, DIV and calibration array |
| 90 | CHINFO | R | 15:0 array length, 16 automatic calibration |
| 94 | DIV | RW | 23:0 divisor minus one for CHSEL |
| 98 | CAL | RW | 4:0 channel, 8 START, 9 BUSY, 10 DONE, 11 DEFAULT, 12 REPLACE |
| 9C | CALBIN | RW | 15:0 array index for CAL_LO, CAL_HI and CAL_COUNT |
| A0 | CAL_COUNT | R | Number of calibration edges in the selected bin |
| A4, A8 | CAL_LO, CAL_HI | RW | Active value on read, staging on write, Q32 ns |
| AC–B8 | CAL_NAME0..3 | R | Calibration name, NUL padded, low byte first |
| BC | SKEW | RW | 0 enable skew source on the last channel, 1 fixed divider |

MCT1 identifies the register family. VERSION gives the interface version.
Check the mapping covers 256 bytes, then read ID and VERSION in order.
Reject a short mapping, unknown ID or unsupported version before
writing anything. Ignore unknown read bits.

Before 1.0, require an explicitly supported version. The driver supports
0.2 and 0.3. Only 0.3 can advertise the skew source. From 1.0
onward, a change requiring driver participation needs a new major
version. Minor revisions within a stable major version may add optional
features in reserved space while preserving all defined operations and
zero writes to old reserved bits.

INFO, FREQ, INTERNAL, DIVMASK, REFINFO, REFFREQ and each channel's
CHINFO and calibration name are constant for the lifetime of the device.
Validate them before enabling capture. Require 1–32 channels, FIFO log₂
depth 1–12, 0–4 external references and a nonzero FREQ. The Linux driver
supports 1 MHz through 1 GHz. An invalid CHSEL makes CHINFO, DIV, the
name and the indexed values read zero and DIV writes ineffective.

Each channel advertises at most one sampler array. CHINFO gives its
length in values and whether START is supported. Length zero means
neither an array nor START. INFO bit 22 is set exactly when some channel
supports START. With nonzero length read the four CAL_NAME words in
order, least significant byte first. Use 1–15 ASCII characters followed
by NUL and zero padding. Use printable ASCII bytes 0x21–0x7e. Exclude
`/` and `.` anywhere in the name and reserve the name `skew`. The driver
supplies `skew` itself. The name defines the meaning and order of the
values. The Linux driver accepts up to 128 values for one sysfs page.

## Initialisation and failure

Reset leaves the interrupt disabled and low, both edge masks zero,
the FIFO empty, both read latches zero, MISSED and UNCERTAIN zero,
CHSEL, SKEW, all dividers, CAL and CALBIN zero, calibration idle with default arrays, and the
output low with all its registers zero. It returns to reference 0 (SWITCHING stays set until any outstanding
request and the return complete) and clears switch failure, LOCK_LOST and NOW_FAILED. RESET is set even
on power-up. Live status, including IDLE and LOCKED, reflects actual
hardware readiness. Reset breaks continuity of time, even if the
counter happens to keep running.

1. Disable interrupts, both edge masks and any output. Wait for any
   previous switch and calibration to end. If locked, wait for all
   channels to be idle. If unlocked, a recovery switch must be possible
   even when the stopped counter cannot acknowledge disable.
2. Select the reference if necessary. Require LOCKED with SWITCHING
   clear and wait for all channels to be idle. Set dividers while idle.
   Write CLEAR with bit 0 set and read STATUS back. Require lock and
   no sticky faults. This establishes a new period of service.
3. Calibrate as needed, take a fresh NOW for the software clock and
   install the interrupt handler before enabling interrupts or channels.

CLEAR discards all queued records including an insertion on that cycle.
It zeros MISSED and UNCERTAIN and clears RESET, NOW_FAILED and LOCK_LOST.
A new fault wins over a simultaneous clear. CLEAR leaves the counter,
both read latches, channel settings, calibration and output alone.
Requests and missed counts still crossing clock domains can arrive later.
Only clear during initialisation or explicit recovery with readers excluded.

Loss of a qualified counter clock outside a requested switch sets
LOCK_LOST even if lock returns. Hardware must make failure visible to
a status read following an affected snapshot or event read. Read STATUS
after the last word of each such operation. Discard the result on RESET,
NOW_FAILED, LOCK_LOST, SWITCHING or lack of lock. Stop using the clock
until reinitialised. Never change references under a running clock user.

With no failure, NOW_LO captures the counter once between request and completion.
NOW_HI and repeated reads of it refer to that snapshot until the next
NOW_LO or reset. A failed snapshot returns zero in both words and sets
NOW_FAILED. Every tick value, including all ones, is legal on success.
A late completion cannot satisfy another request.

The register block must work with the counter clock stopped. Allow at
most 10 µs inside the device for NOW_LO, including failure. Other accesses
must complete without waiting for the counter. With a healthy clock,
acknowledging disable and cancelling an arming each take at most 100 µs.
Reference measurement, switching and calibration each finish or report
failure within 100 ms of start, using a clock independent of the counter.
Software must also bound polling and allow time for bus and scheduling
delays. A timeout never authorises using stale data.

## Capturing events

ENABLE and FALLING select either or both directions. If falling edges
are absent, FALLING reads zero and EVT always reports rising. A write
enabling either edge clears IDLE for that channel immediately. After both
bits clear, IDLE can rise only once the capture logic has observed the
disable and reset the divider phase. A rapid enable followed by disable
must still wait for this acknowledgement. IDLE does not drain old records.

A divider counts matching edges of both selected directions together.
With N = DIV + 1 (1 through 2²⁴), select matching edges 1, 1 + N, 1 + 2N and
so on after leaving idle. Advance this sequence even on a miss. Only
accept writes to DIV on an idle channel in DIVMASK. Other channels read
zero for DIV. To change selection, disable both directions, wait for
IDLE, read MISSED and take NOW, then enable the new directions. A gap
is allowed. Discard records of disabled channels, unselected directions
and ticks earlier than the new snapshot. This comparison assumes no
wrap within the service interval.

DIVMASK is independent of NREF. With NREF zero the Linux driver treats
each divider as a rising-only measurement input. Its channel directory
reserves the name `prescaler` for N. Probe sets N to 10000000. Write
10000 for a 1 kHz stream from 10 MHz, or 1 for slow calibration pulses.
Read back N before enabling. Missing input edges pause the countdown.
MISSED counts losses after selection. It cannot diagnose a spurious
transition or a missing edge before division.

Each selected edge that the sampler resolves must be pending transfer,
inserted exactly once or accounted for as missed. This rule applies
between resets, clears and clock switches. An implementation must
document the input pulse widths and spacings its sampler resolves.
A pending record stays intact until transferred. A full FIFO may leave
records pending. If capture has no room for a new record, count a miss.
Insertion preserves order within a channel. Any order is legal between
channels. Continued progress of a pending transfer requires space,
running clocks and service by the arbiter.

MISSED at offset 0x40 + 4k holds channels 4k through 4k + 3 in order
from the least significant byte. Each count wraps modulo 256. Set the
channel's sticky UNCERTAIN bit if the transfer of misses to the register
block can lose increments. A clear bit alone cannot exclude a full
wrap. Read the byte difference modulo 256 and check UNCERTAIN afterwards.
Exact counts require fewer than 256 misses between samples, reliable
transfer and no intervening clear, switch or reset.

### Reading the FIFO

1. Read EVT. An empty queue returns zero and leaves the event latch
   unchanged. Otherwise atomically remove the head, return its header
   with valid set and latch its entire tick. The zero-based channel is
   below the advertised count. All 16-bit fractions are valid.
2. If valid, read EVT_LO and EVT_HI and combine as HI × 2³² + LO. These
   reads have no side effects. Only a successful EVT read or reset
   replaces the latch. In particular, NOW has its own latch.
3. Check STATUS before using the record. Hold exclusive access through
   this check. A reset between words invalidates the entire operation.

A simultaneous insertion goes after the contents seen by EVT. Reading
an empty queue on that cycle returns invalid and leaves the new entry
queued. STATUS reports queue occupancy excluding pending transfers
and the read latch. A reader that completes k + 1 pops without reset
or CLEAR gets an entry with k predecessors on the last of those pops.

### Interrupt

The interrupt is level sensitive. Its assertion condition is

    CTRL[0] && (FIFO nonempty || (PEROUT.IE && PEROUT.PEND))

Allow one register clock for the line to follow a state change. Masking
interrupts preserves the sources. Popping the last event removes the
FIFO source. Service both sources, allowing an empty read on entry and
a new arrival during service. A bounded drain may leave work queued.
The line stays asserted while the condition holds. Calibration, missed
counts and clock faults have no interrupt of their own.

## Calibration

Read the active array by writing CHSEL once and then, for each index
from zero, writing CALBIN and reading CAL_LO and CAL_HI. Combine the
words as a signed two’s complement integer in units of 2⁻³² nominal ns.
An out-of-range index reads zero. Serialise the entire transfer with
other users of the indices and with commands. Wait for BUSY to clear
before reading a complete array.

Write a channel number and exactly one command bit to CAL. The channel
must be idle, the engine free and the clock locked outside a switch.
Ignore ineligible requests. Command bits read zero. An accepted command
records the channel, clears DONE and invalidates the staging area for
the next command. BUSY covers measurement, calculation and validation.
Completion can be immediate. Check the channel and DONE after BUSY
clears. Failure clears both bits and preserves the entire active array.

- **START** measures and installs new values on a channel advertising
  automatic calibration.
- **DEFAULT** restores that channel's reset values.
- **REPLACE** installs a complete staged array. First write CHSEL, then
  for each index write CALBIN and both data words using full-word writes
  with BUSY clear. Writes to CHSEL discard all staged halves, even if
  the channel stays the same. REPLACE fails if CHSEL differs from the
  command channel, any half is missing or the sampler rejects a value.

While BUSY, ignore CLKSEL writes and force both edge masks off for the
reserved channel. Other channels continue capturing. Lock loss aborts
the operation. A software timeout alone does not cancel a command.
Check BUSY before reusing the port. Reset discards staging and restores
all default arrays. CLEAR leaves calibration alone.

The twelve-phase sampler advertises `bin_centers`, twelve positions in
order from the start of a tick. Values must be nondecreasing, at least
zero and strictly less than the nominal period P rounded to Q32 ns.
The default for bin k of B is (2k + 1)P / (2B). START counts rising
edges from an internal source through the same decoder before division,
outside FIFO and miss accounting. Restore the input and allow it to
settle before releasing the channel. For n edges in a bin, s in earlier
bins and N in total, use (2s + n)P / (2N). Require 4096 ≤ N < 524288.
Round centres to nearest, ties up, limiting them to P − 1 in Q32 units.
Empty bins can coincide. CAL_COUNT exposes the frozen counts indexed
by CALBIN for the last successful START until another command is accepted
or reset. Otherwise it reads zero.

At acceptance of EVT, resolve the raw bin against the active table.
Round 65536 × centre / P to nearest, ties up, saturating at 65535.
This applies even to observations pending at disable. A simultaneous
table change takes effect after that pop. No pop can combine entries
from two tables. Software still discards events outside the current
enable interval.

## Skew source

INFO bit 23 advertises SKEW. Require the last channel to be internal.
This register selects the signal used to measure input delays. The driver
applies the resulting corrections in software.

| Value | Output | Last channel |
|---|---|---|
| 0 | Low | Normal input |
| 1 | Divided source with varying divisor | Same divided signal |
| 3 | Divided source with fixed divisor | Same divided signal |

A low-byte write with bit 0 clear also clears bit 1. Writes take effect
only when the last channel is IDLE, CAL is idle, the counter is locked,
no clock switch is in progress and LOCK_LOST and NOW_FAILED are clear.
Read back the selected mode and allow the sampler to settle before enabling
capture. The reference driver waits 1 µs. Disable both edges on that channel
and wait for IDLE before changing or releasing the source.

While enabled, the hardware ignores CLKSEL writes and CAL commands
(START, DEFAULT and REPLACE). PEROUT remains independent. Reset, loss of
lock, switching or a sticky clock or snapshot fault clears SKEW even if
the last channel is enabled. Stopping the output needs no further source edges. The DE25-Nano uses a ring oscillator
and the NEO Dock uses the PCIe reference.

## Clock references

Reference 0 is the default clock source. With no external references,
CLKSEL, REFOK, REFINFO and REFFREQ read zero, MEASURED is set and the
active reference is zero. Otherwise number the external references
from 1. Byte k − 1 of REFINFO, low byte first, describes reference k.
Bits 4:0 select an existing timestamp channel. Bits 7:6 are 1 for a
removable external source or 2 for a fitted oscillator. Bit 5 and
unused bytes are zero. REFFREQ must be nonzero. MEASURED marks the
first completed presence measurement. REFOK is updated thereafter.
Presence is an indication of input rate, with lock checked separately.

Write CLKSEL only with both edge masks clear, calibration idle and both
outputs disabled. When locked, also wait for all channels to be idle.
Ignore writes that violate these conditions, out-of-range requests
and requests while switching.
An accepted request records the selection and sets SWITCHING until
completion. An immediate completion is allowed. While switching, block
FIFO insertion, abort snapshots and hold the output low. At completion
publish the active reference and SWITCH_FAIL together and clear
SWITCHING. Success requires lock on the requested reference. On failure
retain the old reference or fall back to 0. LOCKED reports the actual
state even if fallback fails. A switch invalidates old time. Discard
outstanding transfers or complete them before clearing SWITCHING.
No record from the old clock may arrive after the subsequent CLEAR.
Reinitialise before using timestamps again.
No spontaneous switch is allowed.

## Periodic output

One output schedules one pulse per arming. It uses no FIFO entry.
If INFO bit 21 is clear the entire block at 0x6C–0x7C is absent.

| PEROUT bits | Read | Write |
|---|---|---|
| 0 ARM | Pulse requested | 1 arm, 0 cancel |
| 1 EN | Output enabled | 0 disable, 1 enable |
| 2 BUSY | Cancellation or completion still crossing clock domains | Ignored |
| 3 FIRED | Pulse began since last accepted arming | Ignored |
| 4 LEVEL | Synchronised output level | Ignored |
| 5 IE | Interrupt for pulse starts enabled | Set interrupt enable to this bit |
| 6 PEND | Pulse start pending | 1 clears PEND and ignores all other bits of this write |
| 23:16 COUNT | Pulse starts modulo 256 | Ignored |

Write TARGET and WIDTH only with ARM and BUSY clear. Otherwise writes
to those words are ignored. Write both halves of each before setting
ARM and EN together. Hardware accepts arming only while idle, locked
and outside a switch. Acceptance clears FIRED and commits both 64-bit
values together. A refused ARM+EN write has no effect, including on
FIRED and IE. A concurrent pulse report or loss of lock still takes
its usual effect. A write with PEND set is always a clear operation.

Use a future target, a width of at least four ticks and at least four
low ticks between pulses. Schedule within one counter epoch without
wrapping target + width. A smaller width is clamped to four. Allow
time for arming to reach the counter. If the target has already passed
when arming takes effect, no late edge is generated. Software must
cancel a stale arming before reuse or wrap.

The output rises on the edge loading TARGET and falls on the edge
loading TARGET + WIDTH. At the rise, save the fall time independently
so the next pulse can be programmed while high. The start disarms the
pulse, sets FIRED and PEND and increments COUNT once. A concurrent
clear of PEND loses to a new start. Clearing PEND leaves FIRED and COUNT
alone. Clearing ARM cancels a pending rise and preserves a pulse already
high. Once ARM and BUSY are both clear, no further rise can result from
that arming and FIRED and COUNT include any rise that won the race.

Clearing EN disarms, forces the output low and clears PEND. Reset, a
switch or loss of lock also disables the output and forces it low even
if the counter stops. Software scheduling margins, minimum period and
whether to skip an edge too near to arm are driver policy.
