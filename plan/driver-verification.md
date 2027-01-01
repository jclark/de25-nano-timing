# Verifying the driver

Extend the Lean model and connect its operation contracts to executions
of the whole driver. Compare those operations with production C. The
[proof index](../fpga/lean/driver.md) gives the scope of each existing
result and the assumptions that still have to be supplied by its caller.

## Lean model

Start with what a Linux caller can observe. Specify the permitted return
values, timestamps, events, output edges and effects on later requests.
For each operation write a program in Lean using the memory and device
operations below. Prove that every allowed execution meets the contract.
Keep the contract independent of the program so it can rule out mistakes
in the algorithm itself. This phase needs no C frontend.

### Execution model

Represent a thread by its private state and its next operation. Threads
include callbacks, the hard IRQ handler, the delayed worker, probe and
teardown. Allow the device to step independently, even during a locked
sequence. Record the order required between actions and leave unrelated
actions unordered. In particular, avoid assuming a single instant at
which a request changes both driver memory and the device.

Use the [Linux locking and I/O ordering guarantees](https://docs.kernel.org/core-api/wrappers/memory-barriers.html)
for normal RAM and default device mappings on arm64. Document separately
any stronger requirement on the board or bridge. Keep the following
distinctions explicit in the proofs.

| Operation | Rule to model | Obligation for the driver |
|---|---|---|
| Read or write ordinary memory | Identify a location, width and value. Distinguish private data, immutable published data and mutable shared data. | Prove initialization, lifetime, publication and synchronization for every access. Flag conflicting unordered accesses as proof failures. |
| Acquire or release a lock | Mutual exclusion and visibility through handoff of that lock. Local IRQ masking prevents local reentry. | Establish which lock protects each location and that each exit restores the caller's IRQ state. Allow other CPUs to run. |
| Issue an MMIO write | A posted write can remain pending. Preserve same-peripheral order for one thread and write order across successive holders of the same spinlock. | Prove when the driver needs the write to have reached the peripheral. Unlock alone supplies no completion event. |
| Accept an MMIO access | Apply [Bus.read and Bus.write](../fpga/lean/TsSpec/Bus.lean) at device acceptance. Keep read side effects and the returned word together. | Use an appropriate [same-device readback](https://docs.kernel.org/driver-api/device-io.html) for completion. Distinguish accepting a command from finishing it. |
| Poll, sleep or resume | Repeated reads can see different device states. A sleeping thread retains private data and any reservation it owns. | Prove that each saved fact used on resumption is stable or revalidated. Give timeout paths their own postconditions. |
| Publish, schedule, cancel or unregister | Give each Linux service an explicit contract for entry, visibility and completion of outstanding users. | Prove all callback interleavings allowed by that contract safe, including failure during probe. |

For RAM protected by one lock, prove that observations agree with a
sequence of critical sections. This lets later proofs use a single copy
of the protected state. Justify that simplification separately for each
group of locations. A spinlock handoff gives no such argument for a
reader outside the lock. Treat the hub mutex, MCTC lock, two register
blocks and architectural counter as distinct. Identify any ordering
needed between them explicitly.

### Event delivery

Connect the [twelve-phase transition theorem](../fpga/lean/TsSpec/Micro/Sampler.lean)
to the selected hit that starts [event delivery](../fpga/lean/driver.md#event-delivery).
The [joined model](../fpga/lean/TsSpec/Micro/Joined.lean) uses two four-phase
channels. The [production array](../fpga/lean/TsSpec/Micro/Array.lean)
has 21 channels and twelve bins and starts at the sampler port.
Carry the direction, tick and bin through that boundary. State where
pipeline fill, input spacing and the common tick epoch enter the proof.

The [delivery theorem](../fpga/lean/TsSpec/Delivery.lean) uses the active
FPGA table and signed skew. Use the [clocked command proof](../fpga/lean/TsSpec/Micro/Transaction.lean)
and [concurrent pop proof](../fpga/lean/TsSpec/Micro/Readback.lean) to relate each
published bank to the session view across a timeout and late completion.
Check the C conversion against the model for adjusted rates, negative
offsets and rejection of unrepresentable times.

### Channel enable during calibration

Use the [existing examples](../fpga/lean/driver.md#example-executions)
to check the composition of the lock, MMIO and session proofs. Trace
permission from the CAL observation to acceptance of the mask writes.
Keep software ownership separate from hardware BUSY through a sleeping
poll, timeout and retry. Derive the initial state from probe and the
weaker guarantee after reset. Preserve unrelated channel selections and
account for the IDLE timeout, cutoff and missed byte on each exit.

### Remaining operations

| Area | Existing Lean results to reuse | Remaining composition work |
|---|---|---|
| Discovery and clock selection | Device, Setup, ClockBus | Establish valid dimensions, capabilities and initial state from discovery. Cover refusal, fallback, publication before readiness and partial acquisition. |
| IRQ and external events | Protocol, Driver, Epoch, Missed, Timestamp | Derive exclusive FIFO access, selection epochs and notification semantics across callbacks. Separate the service assumptions for exact accounting. |
| PHC and periodic output | Adjust, Target, OutputDriver, Periodic | Combine mapping changes with snapshot failure, output programming, IRQ and worker service. Relate returned errors to pulses still possible. |
| Cross-timestamps | `Driver.Across.convert` in Adjust, `Hub.captured` and `Hub.three_attempts` | Connect generation changes and trigger ordering in the driver to the [hub assumptions](../fpga/lean/altera/hps-assumptions.md#cross-timestamps) and the retry proof. |
| Shutdown and removal | Reuse the operation postconditions | Prove cancellation, IRQ quiescence, callback exclusion and mapping lifetime in each teardown path. Distinguish shutdown from unbind. |

For each area separate safety under arbitrary delays from progress
under explicit clock, fairness and service bounds. Connect the results in
a theorem over executions from probe, a list of environmental assumptions
and a mapping from every public operation to its contract and proof.

## C implementation

Start with the gaps in the [existing C checks](../kernel/verify/README.md#connection-between-the-model-and-the-c-code).
Trace the request, protected fields, device replies and return value of
`mctc_enable` to the operation in Lean. Check that the comparison detects
both a missing STATUS readback and an omitted hardware BUSY test.

Map concrete locations, control flow and kernel primitives to the model.
Account for all effects and reject unsupported ones. A candidate starting
point is Clang's LLVM IR. Account for the compiler and Linux primitives
on the way to arm64 memory operations. An IR comparison alone cannot
establish the ordering of the machine code or the correctness of the bridge.

Extend the comparison using the [operation contracts](../fpga/lean/driver.md#contracts-and-proof-boundaries)
and [function inventory](../kernel/verify/functions). Distinguish the
session invariants from the separate contracts for each operation.
For each comparison state the environmental assumptions, bounds and
effects outside the model. Keep progress assumptions about clocks,
scheduling and service separate from safety under arbitrary delays.
