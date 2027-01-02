# Linux driver model

Run `fpga/lean/check.sh` from the repository root. Lean checks the
model and proofs independently of a C compiler, kernel tree or board.
[DriverAudit](TsSpec/DriverAudit.lean) also checks the dependencies of
the main results. It permits only `propext`, `Classical.choice` and
`Quot.sound`. Other bit-vector results in the project can depend on
Lean's native certificate checker. A separate audit checks that the
clocked late completion proof adds no axioms to those of the existing
transaction, count and read proofs.

The model describes the algorithm at the level of shared memory,
register accesses and callbacks. Its observable results include return
codes, event times and register effects. Correspondence with production
code is a [separate phase](../../plan/driver-verification.md).
[Replay and the C checks](../../kernel/verify/README.md) give additional
evidence about the implementation.

## Lock and device ordering

Consider an enable racing a sysfs calibration. CPU A starts calibration,
observes the CAL response, reserves the channel and releases the lock.
CPU B takes the lock. It must see the reservation even if the burst has
already finished. Conversely, A can time out, release the reservation
and return while hardware still masks writes to the channel. B then
needs the CAL read even though its RAM view is up to date.

[Handoff](TsSpec/Handoff.lean) models the RAM protected by the MCTC
spinlock. An acquire imports the previous release's view. Other CPUs
can retain stale views. A holder changes its own view and release
publishes it. The model records the CPU and its saved IRQ mask.
`Lock.Execution.serial` proves that these executions project to
sequential histories of protected operations and that the holder has
local interrupts masked. `Lock.Execution.visible` relates the next
holder's masks to the device. `Lock.Execution.published` relates the
sleeping continuation to the published reservation even while another
CPU holds the lock. `Lock.restore` checks restoration of
the prior local IRQ mask. Private continuations and immutable device
dimensions are separate from the protected fields.

[Memory](TsSpec/Memory.lean) models posted writes to one device.
Issue appends to a queue. Acceptance consumes the head and applies
[Bus.write](TsSpec/Bus.lean). A same-device read returns after earlier
ordered writes have arrived. The device can advance before acceptance
and before the response. Unlock makes no change to that queue.
`Load.after_store` locates the acceptance of a posted write and relates
the read result and side effects to the same bus transition.
`Edges.accepted` recovers the two mask writes used by the bus proofs.
The [AXI adapter](microarchitecture.md#axi4-lite) preserves this order
when the interconnect supplies both halves of the write by the read
address handshake. The [generated bus test](../../doc/build.md#simulation)
checks the posted write and STATUS sequence at both boundaries.

These are assumptions about [Linux RAM and MMIO ordering](https://docs.kernel.org/core-api/wrappers/memory-barriers.html)
on arm64 with ordinary RAM, default I/O mappings and aligned full-word
accesses. The bridge must honor the [readback rule](https://docs.kernel.org/driver-api/device-io.html).
The model groups protected changes into critical sections. It does not
derive synchronization from individual arm64 instructions or assign
semantics to arbitrary racing RAM accesses. The lock and MMIO projections
are separate. There is no assumed global order between MCTC, the hub
and the architectural timer.

[PCI](TsSpec/Pci.lean) checks the selected function, BAR, both
signatures, revisions and a nonzero matching build ID before the first mask. Readback of the same transport
register drains the single posted write. The arm can be consumed before
the host sees the reply. Masking leaves a message in flight until ACK.
[Long division](TsSpec/LongDivision.lean) proves the per-bit remainder
and quotient invariant used by the 6.18 arithmetic fallback.

## Session invariants

[Session](TsSpec/Session.lean) describes finite prefixes starting with
the CLEAR transaction at probe. A prefix may end with a calibration in
flight. Linux can publish a clock before the IRQ is ready, admit and
drain callbacks and unwind resources after a partial probe. A step can
also be a device transition or an unlocked CAL poll.
The two most useful entry points are `Session.safe` and `Session.removed`.

* At reset-free boundaries the cached edge masks agree with the
  implemented bits. Every active channel is free of both software and
  hardware reservations. The cached enabled mask equals the union of
  the two edge masks.
* A sleeping calibration needs a live mapping and a sysfs user. A
  successful automatic result uses the completed hardware histogram. Shutdown closes the readiness gate and leaves
  no running worker.
* Below the clock registration stage all callback counts are zero,
  there is no sleeping calibration and the enabled mask is zero.
  At a reset-free boundary the hardware masks are off as well.
* After reset, agreement is no longer promised. The reset indication
  is sticky until CLEAR. A successful new time read requires a healthy
  status. A sticky software fault cannot be cleared by a callback.

`irqResult` carries the failure bit through the entry check and each
pop. The abstract drain omits shutdown writes so it can include extra
discarded records. `Session.irqFault` locates a failed status read,
uses the prefix through that read and takes the actual `Stop` writes
there. Remaining accesses must start from the state after those
writes. `Session.snapshotFault` covers the same transition after NOW.
Both clear the software masks and output flag. `Call.afterFailure`
proves that each further callback preserves the failure, rejects time
reads and leaves subsequent interrupts unable to deliver events, even
if hardware status recovers. These results start at an observed fault.

An attachment may mask its interrupt before service and rearm it
afterwards. `Session.rearm` relates the decision at the end of the
locked drain to the registration stage, shutdown and the final fault
bit. A level interrupt requires neither operation. The model covers
the order of the calls. The attachment is responsible for making each
call take effect before it returns.

[MSI service](TsSpec/MsiService.lean) connects that sequence to the
clocked message generator. During a reset-free drain the level and
acknowledgement can vary on every edge. Acknowledgement can also arrive
on either write edge, or after rearm. Once service and any outstanding
acknowledgement are complete, a pending level causes a request on the
next edge exactly when the session permits rearm. This assumes ordered
delivery of the writes, with no intervening control writes.

The history projection keeps the state needed for these invariants.
For instance, output service can change the pulse state while preserving
the channel registers. Its detailed timing contract is proved separately.
A history is not a cycle-accurate schedule of the Linux kernel.

## Event delivery

[`Delivery.capture_to_notification`](TsSpec/Delivery.lean) follows one
accepted sample through the clocked array and the driver's IRQ service.
Apply `Reported.public_event` to its result in a `Calibrated` session
to obtain the public data words and the notification they produce.
The same step applies to `board_delivery`.

[`Probe.setup`](TsSpec/PublicEvent.lean) initializes the equal-bin
tables, PHC multiplier and nominal period from the FREQ accepted by
discovery. The anchor tick and system time are inputs. The general
`Session` allows independent periods and clocks. `Calibrated` chooses
the period and initial PHC from the same device frequency.
`Calibrated.nominal` uses `Across.nominal` to carry this equality through
arbitrary adjustments, including changes to the multiplier.

1. [`Micro.Array.deliver`](TsSpec/Micro/Delivery.lean) follows the
   request toggle and holding slot across arbitrary fast and system
   edges, including coincident edges. It derives a FIFO position for
   the captured channel, polarity, tick and bin. The register block
   asserts IRQ on the next system edge with CTRL enabled and reset
   released, given the array's empty signal.
2. The session invariant connects the settled hardware enables to the
   protected software masks. A sample at or after the channel cutoff
   passes the driver's selection test.
3. A healthy `Pass` reads EVT, LO, HI and STATUS for each pop. More
   records may arrive between any two reads. The result locates the
   notification after exactly the older FIFO entries that survive
   selection and time conversion, even if two entries are identical.
   It gives the channel and rounded nanoseconds under the current PHC
   mapping, plus the signed fraction when supported. The resulting
   session includes Linux IRQ entry and return around the drain.

The bound counts system edges after capture with space in the FIFO,
no clock switch and no delay at the first request synchronizer stage.
Two such edges suffice for visibility and one per channel for round-robin
service. Other edges can still make progress. `board_delivery` uses
the device channel count plus two such edges (23 for 21 channels).
For FIFOs up to 128 entries it constructs a service pass using the
driver's drain limit when arrivals cease during the drain.

[Serial delivery](TsSpec/SerialDelivery.lean) starts with a single
transition in a word of the channel's reported bin count, including the
first sample of the following word as the last endpoint. It assumes the
decoder result reaches the sampler interface, the selected polarity is
enabled and the undivided channel is ready. The same bound applies.
The proof assumes host service of the interrupt.

`Pass.prefix` retains the reads of every predecessor and the target
record. [`Record.observed`](TsSpec/PublicEvent.lean) relates the raw
FIFO transaction to `CalPort.pop`. Both leave the same queue and latch.
The public decoder takes the channel, direction and low 16 bits of EVT
and the tick from HI and LO. `Record.convert` proves that applying the
channel skew and current PHC mapping to that decoded edge agrees with
the table-based conversion. `convert.exact` gives the rounded timestamp
and signed residual.

`Shared.tables` represents the pre-edge active FPGA banks at the pop.
[`Public.read_evt`](TsSpec/Micro/Readback.lean) relates the registered
EVT word to that view given agreement on the banks.
[Late completion](#late-completion) derives this agreement across an
automatic calibration that outlives its owner.
The [C checks](../../kernel/verify/README.md) exercise both kernel layouts.

The guarantee starts at a selected hit with a free slot and ordered
toggles. Until service the bus is idle or reads STATUS, the background
obeys the bus contract and there is no resynchronisation. Linux must
admit and schedule the IRQ. The theorem requires a healthy device and
driver, valid FIFO entries, depth at most 128, a cutoff in the same tick
epoch and a representable timestamp. It covers the input drain within
the handler. Output service, missed-count accounting, Linux queueing
and the time until userspace runs are separate.

[`Examples.Delivery.edge`](TsSpec/DeliveryExample.lean) supplies a
complete one-channel example. It starts at CLEAR, registers the IRQ,
writes CTRL with a STATUS readback and enables rising edges at tick 12.
Two fast edges propagate the mask. A hit at tick 13 crosses into the FIFO
on the third system edge. At 100 MHz this tick starts at 130 ns.
The centre is 3.75 ns plus 25 units of 2⁻³² ns. EVT reads
`0x80006000`, a phase of 3/8 tick. Both layouts report channel 0
at 134 ns. The fractional layout preserves the −0.25 ns residual
(−2³⁰ Q32 units). The whole-nanosecond layout returns zero residual.

## Late completion

[`Late.timeout`](TsSpec/Late.lean) starts with the posted START and
CAL readback in an admitted sysfs call. It locates the accepted write,
follows the expired BUSY poll and allows a further delay before the
healthy final STATUS check. If BUSY persists, the caller returns timeout
and releases its reservation. `Returned.wait` allows further background
steps. `Returned.blocked` proves that an otherwise eligible enable still
returns BUSY on that channel and the device ignores new START writes.
The readback guard applies to every channel.

`Late.Completion` relates the first reset-free return to idle to the
command at acceptance. Its inputs include hardware availability and
the measured histogram. DONE and the successful counts must match that
command. `Completion.result` proves that the resulting session uses
the computed centres on success and keeps every old row on failure.
The other channels and signed skews survive either outcome. The
`Session.publish` transition updates only the logical FPGA view.
No driver field holds a copy of the centres.

`Completion.readback` reconstructs any indexed centre from both words
while the calibration mutex excludes a new command. The index and
channel are supplied directly. Formatting and final STATUS are separate.
`Completion.retry` carries the bank through an enable and into the public
report proof. A changed candidate excludes a stale row even on retry.

[`Public.late`](TsSpec/Micro/Late.lean) uses the two-channel, four-bin
clocked model. It needs agreement on the initial banks at START, a busy
prefix through timeout, and matching CAL observations at completion.
It derives the histogram, DONE outcome, both final banks and the EVT
word on either side of publication. The bus and clocked traces share
the command and CAL observations. Their other registers and the timing
of Linux calls are independent.

The general `Session.outside` gap can omit a bank change. Use the
`Late.Completion` trace and its fixed endpoint `Late.settled` to reason
about which bank is active. The driver trace allows autonomous steps
between the call, poll, release and completion. It covers a healthy
timeout with the engine still busy on return, before a new command
or reset. It does not compose arbitrary intervening callbacks, a
completion inside a callback, or a timeout on DEFAULT or REPLACE.

## Contracts and proof boundaries

| Operation | Lean result | Boundary |
|---|---|---|
| Fixed-clock dividers | [Measurement](TsSpec/Measurement.lean) uses DIVMASK when NREF is zero. It checks rising-only enable, the reserved name, the three ratios, readback, first selection, spacing and isolation of another channel. | The indexed write holds the calibration mutex and the channel lock. The period proof starts at acknowledged idle with phase zero and counts resolved rising edges. |
| Skew source | [SkewDriver](TsSpec/SkewDriver.lean) models selection with the lock held. A write needs a healthy device, no enabled last channel, no calibration owner or busy hardware, and an idle acknowledgement. Success needs matching readback and a final health check. | The selection operation uses the separate skew port model. The general bus traces cover calibration with the source off. For forced release, a timed-out snapshot sets the fault that clears the source on the next system clock. |
| Discovery, reference and initialization | [Discovery](TsSpec/Discovery.lean) checks header, dimensions, names and automatic calibration flags. [Tables](TsSpec/Tables.lean) derives initial centres from frequency and bin counts. [Setup](TsSpec/Setup.lean) proves switch outcomes and divider readback. [Startup](TsSpec/Startup.lean) proves that restoring all defaults before the first calibration gives every channel a valid array, and that a timeout, busy engine or bad histogram does not stop the probe. | Discovery and clock setup precede the session. At CLEAR acceptance both masks must be off and the CAL channel must fit five bits. A healthy readback starts the session. |
| Enable and disable | [Selection](TsSpec/Selection.lean) derives permission from the observed CAL through background steps, the idle poll and NOW. [Results](TsSpec/Results.lean) proves authorization even on a cache hit, the requested hardware bits on success, preservation of other channels and error effects. | Linux supplies a valid channel. The legacy default is rising. STATUS and CAL can observe different states. IDLE timeout leaves the channel off. |
| Calibration and manual tables | [Reservation](TsSpec/Reservation.lean), [Interleave](TsSpec/Interleave.lean) and [Histogram](TsSpec/Histogram.lean) prove exclusion and preservation across sleeping operations. `History.publish` connects a changed table to that channel's complete histogram and final health check. `Session.tables` and `Tables.read` bound every lookup. | One command owner. `Manual.publish` projects a successful DEFAULT or REPLACE to its bank change. The [late completion proof](#late-completion) covers a timed-out START after software releases its reservation. `CalPort.decimal_exact` proves the decimal round trip. Host tests check the parser. |
| IRQ and missed counts | [Service](TsSpec/Service.lean) proves the drain bound, origin of delivered records and timestamp representation. [Interleave](TsSpec/Interleave.lean) updates selected baseline bytes. [Missed](TsSpec/Missed.lean) relates modulo counts to actual losses. | FIFO contents must satisfy the advertised dimensions. Drain models suppression after faults and permits discarded conversions. Exact missed counts need reliable transfer and fewer than 256 increments. Linux event queue delivery is external. |
| PHC reads and changes | `gettime_ok` checks the tag, delay and time of a successful snapshot. [Adjust](TsSpec/Adjust.lean) proves shifts, rate continuity, settime and mapping stability across service. | Arithmetic uses mathematical Q32 values. Supply valid adjustment inputs, representable times, a positive nominal period and an epoch without tick wrap. |
| Cycles | [Cycles](TsSpec/Cycles.lean) defines cycles as the tick at the nominal period, truncated to whole nanoseconds. `Session.cycles` proves that no adjustment from probe onwards changes them. `getcycles_ok` checks the tag, delay and value of a successful snapshot and `readNow_invalid` the error, for both reads, once the clock is invalid. `getcycles_gettime` gives the constant offset from the clock's time at the nominal rate. `cycles_fit` proves that, since the counter starts at zero, cycles fit in an s64 for 2^63 ns from configuration. `Hub.crossCycles_valid` and `Hub.crossCycles_changed` prove that one capture suffices without a generation test. | As for PHC reads and the cross-timestamp. The design has run for less than 2^63 ns, about 292 years. Linux's handling of a failed read under a virtual clock is external. |
| Periodic output, IRQ and worker | [Programming](TsSpec/Programming.lean) derives the target and width at ARM from four posted writes and readbacks. [OutputDriver](TsSpec/OutputDriver.lean) proves disarm, target spacing, late retry and acknowledgement properties. | The session retains the effect on shared state. Scheduling takes the locked conversions as inputs. Physical edges and deadlines depend on the clocked proofs and service latency. |
| Cross-timestamp | [Hub](TsSpec/Hub.lean) checks the command fields, high-word-first reconstruction, both brackets and the three-attempt mapping test. Even if a bank changes during the reads, an accepted result equals the sample. | One owner and a common trigger. Each bank obeys the [publication and sampling assumptions](altera/hps-assumptions.md#cross-timestamps). Each failed MDIO wait yields no word. Require fewer than 2⁶⁴ mapping changes per attempt. Timer ordering and Linux interpolation are external. |
| Shutdown and removal | [Lifetime](TsSpec/Lifetime.lean) proves resource bounds for callbacks. [Shutdown](TsSpec/Shutdown.lean) proves that CTRL, input masks and output enable are off after a reset-free shutdown. Unregistration executes the final mask writes. | Linux must close entry and wait for active users before releasing each resource. Synchronous worker cancellation includes self-requeue. Individual allocator, reset and clock APIs are abstracted by acquisition stages. |

Progress needs [clock and scheduling bounds](TsSpec/Polling.lean).
Safety of finite prefixes assumes no fixed number of polls and makes
no promise that a sleeping thread runs again.

## Example executions

`Memory.missing_readback` permits the final ENABLE to remain pending
at unlock on a rising-only device. `Memory.after_readback` proves mask
agreement after the ordered transaction under the ownership condition.

[SelectionExamples](TsSpec/SelectionExamples.lean) constructs executions
of the same relations used in the proofs. `two_cpus` runs the sleeping
poll on one CPU while a second holds the spinlock and attempts an
enable. `lost_enable` omits the
hardware BUSY test. The write is flushed and still has no effect. The
cache then prevents the retry from repairing the hardware state.
`interleaved` follows the guarded operation through timeout, publication
and retry. `late_readback` takes the same timeout at 100 MHz through two
possible completions. With 4096 edges in the single bin, the centre is
5 ns. A failed burst preserves the original 25 units of 2⁻³² ns.
`readout` exercises the opposite order, with an enable after BUSY has
cleared and before software releases the channel.
