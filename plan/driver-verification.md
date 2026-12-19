# Verifying the driver

The [Lean driver model and proof index](../fpga/lean/driver.md)
describes the Phase 1 results, assumptions and examples. The next
phase is implementation correspondence. Keep the scope of each
comparison explicit, particularly where the session model uses a
separate operation contract.

## Phase 1 — Prove the design in Lean

Start with what a Linux caller can observe. Specify the permitted return
values, timestamps, events, output edges and effects on later requests.
For each operation write a program in Lean using the memory and device
operations below. Prove that every allowed execution meets the contract.
Keep the contract independent of the program so it can rule out mistakes
in the algorithm itself. This phase needs no C frontend.

### What an execution means

Represent a thread by its private state and its next operation. Threads
include callbacks, the hard IRQ handler, the delayed worker, probe and
teardown. Allow the device to step independently, even during a locked
sequence. Record the order required between actions and leave unrelated
actions unordered. In particular, avoid assuming a single instant at
which a request changes both driver memory and the device.

Use the [Linux locking and I/O ordering guarantees](https://docs.kernel.org/core-api/wrappers/memory-barriers.html)
for normal RAM and default device mappings on arm64. Document separately
any stronger requirement on the board or bridge. The first model needs
only the following distinctions.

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

### First milestone — Channel enable during calibration

1. Start with one lock, two callers, an arbitrary valid channel and
   arbitrary activity on the other channels. Include the enabled, rising
   and falling masks, software reservation, readiness, fault state,
   cutoff, missed byte and device state. Establish the initial relation
   after disabling the inputs and clearing the device.
2. Give issue and acceptance separate steps. Exhibit a legal execution
   on a rising-only device where the final ENABLE write is still pending
   at unlock if its STATUS readback is removed.
   Prove that the readback excludes that execution. Allow reset and
   autonomous hardware progress between all accesses.
3. Model calibration from the first eligibility check through START,
   readback, reservation, unlock, sleeping poll, histogram readout and
   locked commit or abort. Software can own a channel after BUSY clears.
   BUSY can persist after the software times out and releases it.
4. Model enable, unchanged selection and disable. Derive the decision
   from the values actually read. Include the IDLE timeout, MISSED
   sample, NOW pair, status check and fault shutdown. Show that each
   caller gets the specified result and that unrelated selections
   survive ordinary changes.
5. Derive the premises of [Change](../fpga/lean/TsSpec/Driver.lean)
   and [Run.invariant](../fpga/lean/TsSpec/Ownership.lean) from the
   execution. In particular, `Run.masks` takes a guard as a premise.
   Prove where the CAL observation comes from and why permission lasts
   until the writes land. Prove agreement at healthy lock boundaries
   over arbitrary repetitions. Specify the weaker guarantee after reset.

As a second negative example, omit the hardware BUSY check. Construct
a timeout followed by an enable that reports success while hardware
masks the write. Show how a retry after BUSY clears can leave the
channel disabled. Require the intended program to satisfy both the
completion invariant and the caller-visible success contract. Include
successful executions to check that the assumptions admit useful
behaviour.

### Extend the model

| Area | Existing Lean results to reuse | Remaining composition work |
|---|---|---|
| Discovery and clock selection | Device, Setup, ClockBus | Establish valid dimensions, capabilities and initial state from discovery. Cover refusal, fallback, publication before readiness and partial acquisition. |
| IRQ and external events | Protocol, Driver, Epoch, Missed, Timestamp | Derive exclusive FIFO access, selection epochs and notification semantics across callbacks. Separate the service assumptions for exact accounting. |
| PHC and periodic output | Adjust, Target, OutputDriver, Periodic | Combine mapping changes with snapshot failure, output programming, IRQ and worker service. Relate returned errors to pulses still possible. |
| Cross-timestamps | `Driver.Across.convert` in Adjust | Establish generation changes on every mapping update, bounded retry, trigger ordering and counter brackets. State the simultaneous latch assumption. |
| Shutdown and removal | Reuse the operation postconditions | Prove cancellation, IRQ quiescence, callback exclusion and mapping lifetime in each teardown path. Distinguish shutdown from unbind. |

For each area separate safety under arbitrary delays from progress
under explicit clock, fairness and service bounds. Finish Phase 1 with
a theorem over executions from probe, a list of environmental assumptions
and a mapping from every public operation to its contract and proof.

## Phase 2 — Establish implementation correspondence

Use the Phase 1 operations as the target for a mechanical comparison
with production code. Map concrete locations, control flow and kernel
primitives to the model. Account for all effects and reject unsupported
ones. A candidate starting point is Clang's LLVM IR. Explicitly account
for the compiler and Linux primitives on the way to arm64 memory
operations. An IR comparison alone cannot establish the ordering of
the machine code or the correctness of the bridge.
