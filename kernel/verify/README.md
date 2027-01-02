# Verifying the MCTC driver

Run this from the repository root.

```
kernel/verify/run.sh
```

Use the [Lean and replay tools](../../doc/build.md#comparing-implementations),
Python 3 with PyYAML, a 64-bit Linux host with GCC, gcov with JSON output,
AddressSanitizer, UndefinedBehaviorSanitizer and CBMC 6 (tested with 6.6).
On Ubuntu, install the `cbmc` and `minisat` packages.
Allow about a minute with Lean already built. Outputs, including a
trace for the first failing assertion of each job, go in `build/verify/driver`.
The [kernel build](../../doc/build.md#kernel-module) checks the actual Linux
types, macros, format strings and module linkage for the chosen kernel.

For the optional Linux lifecycle test, first build the driver package
and the base's kernel and SD image. Install `qemu-system-aarch64`,
`fdtput` (device-tree-compiler), GNU tar and coreutils on the host.

```
BASE=/path/to/de25-nano-debian kernel/verify/qemu.sh
```

The first optional argument selects a different base SD image and
the second selects a directory of freshly built platform modules. The test boots a
temporary snapshot on QEMU's Arm virt machine with networking disabled.
It extracts the packaged udev rule and uses the module names and paths
from `dkms.conf` to install the two prebuilt modules in the guest.
An idle register page in guest RAM outside Linux's memory limit supplies
the clock identity, capabilities and status. The test loads by the device
tree alias, checks module options, sysfs and `/dev/ptp_mctc`, unbinds
during a blocking read and unloads both modules with a descriptor open.
After reload the stale descriptor must return `ENODEV` and the device
link must open the new PHC. The console log goes in `build/verify/qemu/`.
The host checks below exercise changing register values, IRQs and SMTG.

The [PCI guest](pci/run.sh) needs an uncompressed arm64 Linux Image
with fractional PTP, MSI, generic PCI host, initramfs, sysfs and devtmpfs, plus
the matching modules from an `MCTC_PCI=y` build. Use a QEMU build
with `vfio-user-pci`, aarch64-linux-gnu-gcc, cpio and Python 3.10
or later. Run from the repository root.

```sh
kernel/verify/pci/run.sh /path/to/Image /path/to/modules
```

This boots a separate initramfs without a disk or network. A small
[device fixture](pci/device.py) presents a synthetic BAR0 and one MSI.
For a cross-platform check, pass the directory containing the platform
module built for the same kernel as a third argument. This also needs
`fdtput`. Use separate Kbuild output directories for the two attachments.

```sh
kernel/verify/pci/run.sh /path/to/Image /path/to/pci-modules /path/to/platform-modules
```

The combined guest loads a single core module and both attachments.
It reads the 100 MHz PCI clock and a 400 MHz platform clock, writes
different fractional skew corrections on channel 0 of each and checks
both. Removing the platform device must invalidate its descriptor
while leaving the PCI clock and its correction intact. The platform
page is static and omits SMTG. Both guest devices are synthetic.

The guest programs channel 8 for 1 kHz and leaves channel 9 at 1 Hz.
It checks falling-edge rejection and a busy write while channel 8 is enabled through
PTP_EXTTS_REQUEST2. Two Q16 events must reach userspace with signed
residuals of −0.5 and +0.25 ns. The fixture advances time on reads
and completes calibration immediately. Use the real board checks for
PCIe ordering, physical clocks, timing and controller recovery.

## Scope

The [independent Lean model](../../fpga/lean/driver.md) has its own
proofs of lock handoff, ordered MMIO and histories starting at probe.
Run `fpga/lean/check.sh` for those proofs alone.
The driver runner requires all four combinations of stock or fractional
timestamps with or without the Arm timer. It checks the CBMC job list
against every entry in `proof.c`, plus both fractional variants and
the deliberately broken enable case.

The contract starts at the Linux callbacks. Linux checks the request type,
flags and channel index against the advertised capabilities and keeps
callback arguments alive. The driver owns the register block exclusively.
Each aligned 32-bit access is one transaction. A side-effect-free read
flushes posted writes. The device can advance even with the lock held.
See the [bus contract](../../doc/interface.md) and the
[clocked implementation and its configurations](../../fpga/lean/microarchitecture.md).

The table distinguishes universal model results from checks on production
C. Each CBMC job checks all inputs within the bounds given here and in
[proof.c](proof.c). Host cases run compiled C with the device and Linux
services in [host.c](host.c). Replay uses the existing Lean transactions.
The [function inventory](functions) assigns each internal entry point to
one of these operations.

| Operation and caller obligation | Lean model | Production C under CBMC | Host cases, replay and remaining limits |
|---|---|---|---|
| Probe and capability publication. Reject an incompatible block before writing it. | Device, Channels and Setup take validated dimensions. Startup proves that the defaults are restored on every channel and that a failed calibration does not stop the probe. | `discovery` covers arbitrary size, ID, VERSION, INFO, INTERNAL and FREQ, exact error and access order through the first failed channel allocation. | Host varies 1–32 channels, 0–128 calibration values, log depth 1–12 and capability combinations, including invalid descriptions and names with nonzero padding. Dimensions vary together. A calibration that never ends leaves every channel with its defaults and the clock registered. The host checks both sides of the 0x280-byte SMTG resource limit. |
| Clock selection and dividers. Keep inputs, IRQ and output off during a switch. | Setup and ClockBus require an accepted request and an idle divider. | Discovery checks the initial disable writes. | Host checks automatic choice, 0–4 references, bad mappings, zero frequency and DIV mismatch. Replay exercises switch results. Refusal, fallback and lock timing rely on the controller contract. |
| External timestamps. Start a new epoch only after IDLE, MISSED and a validated NOW. | Ownership, Driver and Epoch cover mask agreement and exclusion of old records. | `enable` covers every valid channel, arbitrary flags, both capabilities, prior masks, readiness, fault, reservations and replies. Checks errno, reads and writes including flushes, fault shutdown, masks, and an arbitrary channel's cutoff and missed byte. | Host races enable against a sleeping calibration and retries after timeout. Replay checks complete selection and drain sequences. Tick comparisons require a service interval without wrap. |
| Fixed-clock dividers | Measurement proves the ratios and selection after idle. | `measurement` compares 256 Lean outcomes with the locked write for all channel indices, three reloads, arbitrary CAL ownership and readback. `enable` checks falling-edge exclusion. | Host checks discovery, name conflicts, both rates alongside PPS, bypass, timeout and readback failure. The PCI guest checks the indexed reloads and busy refusal. |
| Skew source | SkewDriver proves the write guards and successful readback. | `source` compares the C helper with 256 Lean outcomes for arbitrary channel counts, all three modes and matching or mismatching readback. `shutdown` checks release after both masks are cleared, including snapshot failure and retry after an idle timeout. | Host exercises the sysfs methods, stale output at probe, contention with capture and calibration, idle timeout, shutdown, removal and a snapshot fault. |
| Calibration and sysfs. Reserve under lock, poll unlocked, recheck after hardware completion. | CalPort proves exact readback, atomic publication and retention on hardware failure. Ownership separates software ownership from device BUSY. | `calibration` checks each command on an arbitrary channel, contention, IDLE, first reply and completion words, `-EINVAL` only for a refused REPLACE on a healthy device, loss of readiness and final health. | Host checks signed skew readback, exclusion during capture and calibration, persistence across recalibration, manual writes, malformed input, a write cut at one page, a late IDLE, values the FPGA refuses, a 128-value decimal round trip, a second name with three signed values, a skew-only channel, defaults on reload, shutdown exclusion, competing requests and invalid histograms. Replay and Python cover empty bins. Linux supplies a terminated sysfs buffer. |
| IRQ and missed events. Check status even on an empty IRQ and before reporting each record. | Protocol, Driver, Missed and Timestamp require exclusive reads, valid queue entries and a representable result. | `pop` checks arbitrary words. `interrupt` checks empty or one record then empty, one enabled direction, channel bounds and Q16 fractions, cutoff, malformed headers, status, rounding and notification in both layouts. `missed` checks one enabled channel, arbitrary old and new bytes and uncertainty. | Host uses all channels and continuous arrivals at every depth, alternating zero skew and a correction that moves the timestamp before the tick. Replay drives the AXI adapter and RTL FIFO, detects a second pop during response stalls and checks warning arguments. Exact misses require reliable transfer and fewer than 256 between samples. Linux event queue capacity and log rate limiting are external. |
| PHC reads and adjustments. Keep fractions on rate changes and invalidate sleeping captures on mapping changes. | Adjust and Timestamp give continuity and exact shifts. | `snapshot` checks the system timestamp hooks, NOW pairing and failure. `adjust` checks signed shifts including range rejection with output off. Both use 1 ns/tick and representable initial time. `timestamp` checks the tick fraction minus signed skew (full signed 64-bit range), rounding and rejection within ±2¹⁰⁸ Q32 units at nominal rate, with both event layouts. | Host and replay exercise settime, adjfine and rearming. Python compares varying rates, fractions and target rounding with unbounded integers. The caller supplies an in-range adjustment and times must stay representable through the final snapshot. |
| Output request, IRQ and worker. Disarm before programming and acknowledge PEND separately. | OutputDriver, Periodic and Target prove scheduling and pulse properties given clock conversions, lock and completion. | `request` checks all seconds and nanoseconds. `disarm` checks arbitrary ARM, BUSY and FIRED replies. `pulse` checks all four data writes, ARM readback and lateness at 1 ns/tick, period 1 ms, phase 500 µs and widths 100–999900 ns. | Host injects a start, changes time and rate, services a stale target and rejects ARM. Replay covers retries. Actual pulse timing depends on the hardware and service latency. |
| Cross-timestamp and SMTG. Return a pair from one trigger under one mapping. | `Hub.assembled` proves reconstruction despite delayed publication under the [hub assumptions](../../fpga/lean/altera/hps-assumptions.md#cross-timestamps). `Driver.Across.convert` in Adjust proves equal generations preserve the mapping with fewer than 2⁶⁴ changes during capture. | `cross` allows a mapping change and any capture result (success, `-ETIMEDOUT`, `-EAGAIN` or `-EIO`) on each of three attempts with healthy STATUS and 1 ns/tick. It distinguishes a capture error from `-EAGAIN` after three mapping changes. `mdio` checks both counter addresses, all divider codes, descending reads, reconstruction, bracket limits and uniqueness given fresh low bits. | For both callbacks, the host checks stale and mixed words, spans of 65,535 and 65,536 ticks on each counter, each of eight MDIO failures and adjustments during capture. After a timeout it checks the next callback while MDIO remains busy, each possible transition from old to new words in either bank across a carry, and a subsequent fresh capture. Brackets alone cannot prove simultaneity. Linux performs interpolation. |
| Cycles. Convert at the nominal rate alone, under no mapping. | [Cycles](../../fpga/lean/TsSpec/Cycles.lean) proves that no adjustment from probe onwards changes the cycles of a tick, the snapshot result and error, and that one hub capture suffices without a generation test. | `cycles` checks the snapshot under an arbitrary mapping, an invalid STATUS and an already invalid clock. `crosscycles` checks one attempt with or without a mapping change, the same capture results as `cross` and arbitrary STATUS after success. It distinguishes capture `-EIO` from STATUS failure. Both use 400 MHz, 2.5 ns/tick, and ticks within 2^63 ns of configuration, as `cycles_fit` assumes. | Host checks cycles at 400 MHz through adjfine, adjtime and settime, and after the clock fails. Python compares the conversion at four rates with unbounded integers. The design has run for less than 2^63 ns. |
| Shutdown, probe failure and unbind. Stop work, prevent new enables, release IRQ before PTP and keep mappings live until callbacks finish. | Mask and generation invariants cover shared state during service. | `shutdown` checks cancellation, readiness, cached state and ordered writes for arbitrary masks and capabilities. | Host injects failure at each managed acquisition on a successful probe path, runs reverse cleanup, calls enable during publication and removal, and runs IRQ at request and release. It checks clock, reset and node references. Linux must drain callbacks and synchronously cancel work. |

## Connection between the model and the C code

[Ownership.lean](../../fpga/lean/TsSpec/Ownership.lean) defines the decision
taken on an external timestamp request. [DriverContract.lean](../../fpga/lean/DriverContract.lean)
evaluates all 512 combinations of its nine Boolean inputs. The C harness
indexes this table using independent predicates on the request, cached state
and device replies. It interprets the decision as a return value, state
changes and a sequence of accesses. The real `mctc_enable` must match
each access as it happens. This includes the legacy rising default, the
already-enabled case, timeouts and faults. An arbitrary observer index
checks preservation of unrelated cutoffs and missed counts.

`Change.applied` carries permission from CAL through the first mask writes,
any number of IDLE observations, the missed count and the snapshot.
`Run.invariant` starts with the masks disabled and CLEAR. Induction covers
arbitrary sequences of background steps, calibration reservations,
releases and guarded writes. Active bits must agree with the implemented
masks and be free of both reservations. Other channels may change during
sleep. Releasing the software reservation after timeout leaves hardware
BUSY independent. A reset ends the agreement guarantee. The sticky fault
invalidates subsequent time reads until a fresh probe.

For optional interrupt control, `Session.rearm` relates readiness to the
Linux lifetime. `DriverContract.lean` emits the order of mask, service and
rearm for the eight combinations of control, readiness and final fault.
The `interrupt` jobs compare this with the locked callbacks and MMIO
boundaries. The `shutdown` job checks masking before disabling CTRL.
A second host attachment varies capture independently of interrupt
control, passes its own owner and reference options, and tests early
delivery, a partial drain, a fault and teardown with a pending handler.

[PCI host checks](pci_host.h) replay the 4,096 combinations emitted by
the Lean PCI probe model. Rejection must produce exactly the expected
prefix of reads and no writes, including an image mismatch in any word. A successful probe must mask and flush
before enabling MSI. The host posts each control write until readback,
injects failures at managed acquisitions and checks vector and BAR
lifetime during early service, a 129-event burst, faults and removal.
PCI enumeration, ordering across the bridge and physical image identity
remain external assumptions. The arithmetic tests compare the Linux 6.18
long division and current helpers against the same integer results.

The decision tables are generated from Lean. The predicates, interpretation of each
action and mapping between C and bus state are handwritten. Other CBMC
jobs use handwritten contracts. The proofs do not establish equivalence
of the entire C program to Lean or quantify over the Linux scheduler.

The host exercises [late completion](../../fpga/lean/driver.md#late-completion)
with two channels and two bins. After a START timeout it checks that BUSY
still blocks enable and skew changes on the selected channel, readback on
both channels and a competing command. The simulated device finishes the
pending command with either 4096 or 2048 edges. The test checks both rows
and skews, retries enable and supplies an EVT fraction from the active
row. At 4 ns per tick and −1.375 ns skew, the next event must be 4.875 ns
after its tick on success or 3.125 ns on failure. Both layouts check the
rounded time and the fractional layout also checks the signed residual.

### Choosing the checker

The same change to a scratch copy weakens the BUSY test only on channel
31. The current eight-channel replay cannot distinguish it. CBMC must
find channel 31 from an arbitrary valid index after a calibration timeout.
Both masks and the software reservation are clear, but CAL still names
the busy channel. The driver must return `-EBUSY` without writing.
The mutant must fail on an unexpected write. A compiler error, timeout or unrelated failed
assertion fails the test. The trace includes request flags, decisions and
individual register values. See `enable-mutant.log`.

| Method | Cost and tradeoff |
|---|---|
| GCC replay of scripted Lean accesses | A fraction of a second for the driver rows after export. Uses GCC cleanup and exact trace comparisons. New cases require inputs and expected transcripts. The replay shim substitutes some helpers and uses smaller arrays. |
| CBMC on production functions | Several seconds for symbolic enable on a typical host. The C frontend handles promotions, signedness, casts, aliases, pointers, branches and side effects. Bounds, pointer, signed overflow, division and shift checks run with unwinding assertions. Unsigned wrapping is intentional in several operations. Check it explicitly where the contract forbids it. |
| Translating C into Lean | Would also require semantics for GNU extensions, pointer provenance, kernel macros, integer conversions, undefined behaviour and loop invariants. The direct checks avoid maintaining a second C frontend. The price is trusting CBMC and the contract adapter. |

### Bounds and maintenance

- [check.py](check.py) copies the production files, replacing system include
  lines with blank lines. [linux.h](linux.h) supplies LP64 Linux types,
  lock operations, math helpers, registration and poll interfaces. Linux
  UAPI request structures come from host headers. The two event layouts
  and timer configurations are compiled separately. GCC exercises cleanup
  attributes. CBMC 6.6 ignores them, so the calibration and retry checks
  model release at return and the retry jump explicitly.
- CBMC explores indirect calls to unrelated functions of the same arity.
  In the interrupt, discovery and shutdown jobs the checker asserts that
  the IRQ control callback is the harness function and calls it directly.
  The host builds exercise the original indirect calls.
- CBMC runs one job at a time with a 2 GiB address space limit and a
  180-second timeout. It unwinds loops up to 10 with unwinding assertions. Inputs left uninitialised in the harness are symbolic.
  A poll represents its last read. Lean accounts for intervening hardware
  steps and replay checks the actual driver poll sites and timeouts.
  The checks assume ordered MMIO and one owner. Sleeping calls permit
  the specific interleavings in the table. They exclude arbitrary memory
  reordering and simultaneous unsynchronised kernel accesses.
- For depth D the drain processes at most min(2D, 128) records. Each
  successful pop costs four reads. The full-channel host test also counts
  the entry status, two output checks and eight MISSED/UNCERTAIN pairs.
  Output service, fault shutdown, polling, diagnostics and Linux event
  delivery can add work. A 200 µs atomic poll bounds delay requests.
  Wall time also includes MMIO, lock contention and interrupt latency.
  The [board checks](../../TODO.md) and routed timing checks cover physical
  questions. Host timings give no bound on pulse jitter or lost edges.
- Changes to the source file list, Kbuild, conditional compilation, function
  inventory, CBMC entry points or the mutation site trigger review.
  gcov checks that every listed function executes in each applicable
  configuration. It cannot detect every changed branch inside a function.
  Extend the input contract and assertions for new state and effects.
  The binding check compares the schema, example, overlay and driver
  match strings. It assumes firmware provides the described hardware.
