# Hardware models

For new hardware behaviour, start in Lean. Describe the observable effect
in the [bus model](TsSpec/Bus.lean) if the interface changes. Write a
clocked model in [TsSpec/Micro](TsSpec/Micro) and prove its properties.
Then implement the SystemVerilog from that model and check the two agree.

The bus model describes accepted accesses and hardware actions between
them. For example, a NOW reply carries a tick and a logical request
number. The clocked model describes how the tick reaches the bus. It
has a toggle, two synchronisers, a holding register and a timeout counter.
Its inputs include clock edges and the free-running tick. There is no
input saying that a snapshot has completed.

## Checking a change

Run from the repository root with Lean, Python 3.10 or later and Yosys
with the slang plugin. The first command checks all the handwritten
proofs. The second also checks the RTL. The third limits the RTL part
to two blocks.

```sh
fpga/lean/check.sh
fpga/lean/check-rtl.sh
fpga/lean/check-rtl.sh Sampler Capture
```

Add a register and port mapping in [equiv/check.py](equiv/check.py)
for a new block. Include an `initial` predicate describing configuration
values. Leave unspecified power-up values free, even if reset later
sets them. Define `step` using the pre-edge state for every clock domain.
The edge flags allow stopped clocks and simultaneous edges. The sampler
and reference controller distinguish positive and negative edges.
The RTL comparison advances each synchroniser by one stage per receiving
edge. The [delay proofs](#clock-crossings) vary what the first stage sees.

## Proof scope

The RTL comparison uses a separate instance for each row. The model
names are also the command-line arguments.

| Model | RTL instance | Examples of Lean results |
|---|---|---|
| [Axi](TsSpec/Micro/Axi.lean) | `ts_axi_lite_regs`, 8-bit byte address, 32-bit data, arbitrary strobes | AW and W pairing, arbitration, stalled requests, response order, payload and reset. |
| [Sampler](TsSpec/Micro/Sampler.lean), `SamplerReduced` | `ts_multiphase`, one channel in group A with twelve or four phases respectively | Eight arbitrary periods of resolved samples give the expected edge, polarity, bin and tick for the second period, including borrow at wrap. |
| [PcieRx](TsSpec/Micro/PcieRx.lean) | `ts_pcie_rx` | Stalled packet stability, address normalization, requester, payload and direction for a single-word transfer. |
| [PcieRegs](TsSpec/Micro/PcieRegs.lean) | `ts_pcie_regs` | Only a checked BAR0 word can reach the core or MSI control. Transport reads sample the pre-edge state. The four image words are constant. |
| [Msi](TsSpec/Micro/Msi.lean) | `ts_msi`, one message in flight | Sending consumes an arm. Writes take priority over IRQ. A mask or rearm survives an arbitrary wait for acknowledgement. |
| [SerialStart](TsSpec/Micro/SerialStart.lean) | `ts_serial_start` | Loss of lock clears both enables even with a stopped clock. Reset release and clock start follow four and eight good system edges respectively. |
| [IdesAlign](TsSpec/Micro/IdesAlign.lean) | `ts_ides_align` | Reassemble a tick from two IDES14 words, subtract two counts modulo 2⁶⁴ and mask old hits through reset. |
| [Serial](TsSpec/Micro/Serdes.lean) | `ts_serdes_decode`, four, eight and fourteen bins | One transition determines the tick, direction and bin. Multiple transitions are ambiguous. A gap breaks the pair of words. |
| [Capture](TsSpec/Micro/Capture.lean) | `ts_capture`, one channel with a 24-bit divider, four bins | Selection, held payload, miss on a busy slot, Gray difference modulo 16, disable acknowledgement and divider reset. |
| [Ring](TsSpec/Micro/Ring.lean) | `ts_fifo`, two channels, two slots, four bins | After reset the pointer difference stays in range. `refinement` proves the full state update agrees with the list model for valid occupancy and mutually exclusive CLEAR and EVT. |
| [Snapshot](TsSpec/Micro/Snapshot.lean) | `ts_snapshot`, 256-cycle timeout | For a drained handshake the third fast edge supplies both words. A held read stalls for at most 256 system edges without reset, even if the fast clock stops. Expiry returns zero and sets NOW_FAILED. |
| [Calibration](TsSpec/Micro/Calibration.lean) | `ts_cal`, two channels, four 19-bit counters | START sets the mask. The raw measurement engine clears its busy flag within 65,577 system edges after acceptance. A successful finish publishes the frozen counts through `Bus.finishCal`. |
| [Periodic](TsSpec/Micro/Periodic.lean) | `ts_perout`, output enabled | Pipelined 64-bit comparison, status word, a reported start racing with clearing PEND, and cancellation. |
| [Reference](TsSpec/Micro/Reference.lean) | `tsclk`, four references, production counters | A missing reference is rejected. An active switch completes within 1,048,644 rising 50 MHz edges without reset, including at most one fallback. This excludes startup, request transfer and return to the bus. Lock may change arbitrarily. |
| [Skew](TsSpec/Micro/Skew.lean) | `ts_skew` | Idle and calibration guards, registered readback and fault priority. |
| [SkewDiv](TsSpec/Micro/SkewDiv.lean) | `ts_skew_div`, one fast edge per rising ring edge | Preload bound, all 255 nonzero preloads before repeating, toggle at terminal count and asynchronous clear even when the ring stops. |
| [SkewPort](TsSpec/Micro/SkewPort.lean) | `ts`, two channels and four bins with skew source | Child wiring, discovery, source selection, readback and exclusion of calibration and clock writes. |
| [ManualPort](TsSpec/Micro/ManualPort.lean) and [ManualFabric](TsSpec/Micro/ManualFabric.lean) | Same reduced port and fabric with automatic calibration off | Reject START including mixed commands, preserve DEFAULT and REPLACE, disable injection and histogram reads, clear both discovery bits. The Dock dimensions are checked separately for eight inputs with or without a ninth internal channel. |
| [Port](TsSpec/Micro/Port.lean) | `ts`, two channels and four bins without skew source | Raw event to fraction, command decode, status and channel reservation. |
| [Centers](TsSpec/Micro/Centers.lean) | `ts_centers`, two channels and four bins at 400 MHz | Equal centres and Q16 fractions, writes to the inactive bank. |
| [CalControl](TsSpec/Micro/CalControl.lean), [Banks](TsSpec/Micro/Banks.lean) | `ts_cal_control`, `ts_banks` | Loss of readiness aborts a command. The other channel keeps its bank. |
| [Divide](TsSpec/Micro/Divide.lean) | `ts_divide` | After 64 steps the quotient equals unsigned division for every nonzero 42-bit divisor. |
| [Fabric](TsSpec/Micro/Fabric.lean) | `ts_raw`, two channels with dividers, two FIFO slots, four bins, four references, periodic output enabled | Register decoding, byte writes, registered response, clock result publication, IRQ and child wiring. Each child output is an arbitrary input. |
| [Integrated](TsSpec/Micro/Integrated.lean) | The same `ts_raw` flattened with all five children, full-word transfers, idle cycles and reset | [`cycle`](TsSpec/Micro/Contract.lean) compares every aligned offset, stalls and idle cycles with the bus specification, including concurrent activity. |
| [Public](TsSpec/Micro/Public.lean) | Flattened `ts` without skew source including that raw engine, calibration port, controller, divider and both banks at 400 MHz | [`cycle`](TsSpec/Micro/Interface.lean) covers the public bus. [`transaction`](TsSpec/Micro/Transaction.lean) relates START, DEFAULT and REPLACE to `CalPort.execute` through completion. |

The PCIe address proof assumes the hard controller decodes a 1 MiB BAR
and that LitePCIe and the AXI adapter preserve the normalized ten-bit
address. The [endpoint simulation](../../board/tang-mega/README.md#verification)
exercises that path from the packet pins through both register pages
and back to the completion. It excludes link training and the hard controller.

The endpoint must reset `Msi` before use. A request is a one-cycle
pulse. The endpoint must accept it and return an acknowledgement on a
later clock edge. Only a software write can rearm the interrupt. An
acknowledgement releases the busy flag even on a write edge. A pending
level can then trigger another message on the next edge.

The `Serial` job compares all sample windows with Lean using Verilator.
The [induction check](../formal/serial_fv.sv) checks the pipeline on
arbitrary sequences of samples, validity flags and tick values.
The [Tang Mega simulation](../../board/tang-mega/README.md#verification)
checks the assumed word order, phase and latency using vendor primitives.
It runs separately so the shared checks need no device library.

The disable and cancellation bounds use four fast edges per system
period and fixed inputs. The last fast edge coincides with or follows
the system edge, with the same ordering each period. IDLE and zero
divider phase follow within seven periods with both enables off and
reset released. After clearing ARM with no further command, the pulse
handshake is idle within nine periods.

### AXI4-Lite

[Axi.sequences](TsSpec/Micro/Axi.lean) compares the sequences of
handshakes, register acceptances and replies over every interval between
resets. At any prefix, the difference is exactly the payload still
buffered. AW and W are independent, with a common acceptance edge.
A complete write wins contention. A half write leaves the read free to
proceed. Once a read stalls, it retains the port and address. A register
reply fills the R slot once. B and R can wait independently. Safety
needs no fairness. Delivery requires the host eventually to accept the
reply. Synchronous reset drops partial requests, outstanding reads and
queued replies, including an undelivered response to an accepted command.

[AxiBus](TsSpec/Micro/AxiBus.lean) connects this state to the two-channel
`Integrated` instance. `start` and `maintain` establish that the register
read-valid bit matches the adapter's outstanding read and that a busy
snapshot retains NOW_LO. `follows` derives the hold condition used by
`System.preserves`. The reference acknowledgement premise remains.
`word_step` propagates aligned addresses and full strobes from handshakes.
`cycle` applies the register theorem on every live system edge, including
idle cycles and stalls. The adapter proof covers all strobes. The
full-word bus theorem excludes partial writes. `Fabric` checks each byte
enable against RTL separately.

`Axi.deadline` bounds every reset-free prefix after an AR handshake
until RVALID. The remaining number of system edges decreases on each
system edge while the read is pending. Fast-only edges leave the bound
unchanged. The proof includes arbitration, the actual snapshot timer
and the registered reply. It needs no assumption on RREADY or on the
frequency of the counter clock.

The [wiring check](equiv/axi.py) elaborates the production extension
hooks with the Platform Designer subsystem and ring oscillator as black boxes.
It checks individual nets between the subsystem, the adapter and the
21-channel core, including clocks, reset and IRQ. It checks the oscillator,
the counter and clock exported to the SMTG hub, all clock controller
connections, the order of the four references and 21 timestamp inputs,
the divider's two destinations (the last input and JP2 pin 40) and the
periodic output on JP2 pin 6. The check ends at the hook ports.

[Memory.Load](TsSpec/Memory.lean) requires ordered same-device readback.
The HPS can see B while the write is still in the peripheral bridge.
`Axi.readback` proves the local ordering if both halves of an earlier
pending write reach the adapter by the AR handshake. AXI allows channels
to arrive independently, so this is a requirement on the master and
interconnect. The [peripheral test](../../doc/build.md#simulation) checks
specific generated paths and traffic sequences. It does not prove CPU
or interconnect ordering for all traffic.

### The composed bus theorem

[Public.cycle](TsSpec/Micro/Interface.lean) covers the public registers.
It applies [Integrated.cycle](TsSpec/Micro/Contract.lean) to the access
that reaches the raw engine after command gating and channel reservation.
The raw theorem covers every system edge
with reset released, including a coincident fast edge. It compares
read-valid, the returned word, IRQ and the entire projected bus state.
The [decoder](TsSpec/Micro/Decode.lean) derives the effects of an accepted
transfer from `Bus.read` and `Bus.write` at every aligned word in the
256-byte aperture, including reserved words and arbitrary write data.
[System.response](TsSpec/Micro/System.lean) supplies unspecified read
values. History variables retain the last NOW low word and a logical
request number. They never drive the hardware.

[Public.start and Public.preserves](TsSpec/Micro/Composition.lean)
extend the raw invariant with the measurement handshake, staging masks,
active banks and work in progress. Reset selects the equal-bin ROM
regardless of the power-up contents of either RAM bank. Fast-only edges
can change the live histogram while leaving the table engine unchanged.
[Public.read](TsSpec/Micro/Readback.lean) relates the registered word to
the pre-edge state for every accepted read. An EVT pop concurrent with
publication uses the old row, including when the final write and the
lookup address the same bin. For the two-channel model,
`Public.read_evt` connects the registered response to `CalPort.pop`
used in the [driver delivery proof](driver.md#event-delivery).
The projections must agree on the pre-edge active arrays. Skew and
private staging data do not affect the EVT word.

Reads and IRQ use the old state. [Background.advance](TsSpec/Background.lean)
then applies the concurrent hardware actions. An idle cycle or stalled
NOW read has just this background effect on the projected state. A pop
can coincide with a grant. CLEAR discards a concurrent insertion, and
a new fault wins over CLEAR.

[The interface rules](TsSpec/Background.lean) constrain those actions
independently of the clocked implementation. [Activity](TsSpec/Micro/Activity.lean)
proves that the hardware meets them.

* IDLE requires both edge masks off. Each FIFO arrival needs space,
  a valid channel and bin, and a matching held record. Each new record
  requires a sampler hit with the same tick, bin and polarity, enabled
  by the mask sampled two fast edges earlier in this instance. A grant
  consumes the record. An earlier record can arrive after disable.
  The divider advances on each matching sample even if the slot is busy.
  `Integrated.fast_only` proves that only the divider phase can change
  in the projected bus state between system edges.
* [Reporting](TsSpec/Micro/Reporting.lean) proves that a start report
  requires an arming or a cancellation still in flight. With reset
  released, another report requires a fresh arming. A refused ARM+EN
  has the same effect as no control write, even while unlocked.
* A clock result requires an outstanding switch. Calibration can
  finish only while busy. Success requires a ready clock. An eligible
  START takes effect even while the old acknowledgement drains. An
  acknowledgement still high at gate opening aborts the burst.

`Integrated.start` derives the invariant from the configuration
constraints and one system edge with reset asserted. The initial FIFO
pointers are arbitrary. Reset establishes legal occupancy, agreement
between the calibration mask and busy channel, and separation of a
snapshot in flight from a switch. The capture and output handshakes
start at configuration and continue across bus reset.

`Integrated.preserves` carries the invariant across subsequent edges,
including fast-only edges and warm reset. The master must hold a pending
NOW access. This inner theorem takes a matching clock acknowledgement
as a premise. [Joined](TsSpec/Micro/Joined.lean) connects the request and
return toggles to the reference controller and proves the premise from
configuration through warm reset, including delayed first observations.
Its two four-phase sampler instances feed the capture ports directly. `decoded`
uses eight periods of resolved samples and the pipeline alignment condition.
Pin resolution, phase ordering and PLL behaviour remain external.
The background rules constrain safety. The progress obligations below
also need clock and service assumptions.

### Progress at the bus

[Progress](TsSpec/Progress.lean) sets the [interface deadlines](../../doc/interface.md)
in nanoseconds. `Job.visible` relates completion to the driver's register
tests, including BUSY after disarming. A negative result such as NOW_FAILED
counts as completion. An implementation must exhibit completion by the
deadline or bound every waiting prefix through its next service edge.
`Job.no_overrun` rules out a still-waiting prefix beyond that limit.

In the [clocked bounds](TsSpec/Micro/Progress.lean), `Progress.visible`
matches the six completion conditions to the raw register tests.
After a successful raw measurement, the public CAL register stays busy
through centre calculation and validation. In the two-channel, four-bin
model with reset released, [`Public.terminates`](TsSpec/Micro/Transaction.lean)
bounds the time to completion by [`remaining`](TsSpec/Micro/Composition.lean)
plus one system edge. The initial value of `remaining` is at most 140,000.

The bounds assume an uninterrupted operation, a held stalled read,
system edges at most 10 ns apart and reference edges at most 20 ns
apart, including the first edge. Disable
and cancel also require a running counter at four fast edges per system
period, with controls held steady.

| Operation | Interface limit | Clocked argument allowing delay |
|---|---:|---|
| NOW_LO | 10 µs | At most 256 stalled system edges plus AR capture, one preceding write, read acceptance and reply capture. `Axi.deadline` allows 260 clocks (2.6 µs), excluding host backpressure |
| Disable | 100 µs | IDLE and divider reset within 11 system periods |
| Cancel | 100 µs | Idle within 11 system periods |
| Calibration | 100 ms | At most 140,001 system edges for the full command in the reduced model, plus observation |
| Measurement | 100 ms | Two reset-release edges and two 524,288-edge reference windows, then up to three system edges |
| Switch | 100 ms | Up to four reference edges for dispatch, 1,048,644 for the active controller including fallback and five system edges for publication |

The reference results are separate dispatch, controller and return
proofs. They assume a ready controller for a new switch, a drained
handshake and stable commands and results. Completion can report failure.
The probe that additionally requires LOCKED needs a working clock source.
[Polling](TsSpec/Polling.lean) checks that all ten polling timeouts in
`mctc_main.c` leave at least 100 µs beyond the device budgets, even allowing measurement
and switching in sequence. `poll_safe` requires bus and scheduling
overhead to fit in the remaining margin.

### Clock crossings

[Delayed](TsSpec/Micro/Delayed.lean) lets first-stage flops independently
retain their old values. The following synchronous stages are timed
in their receiving domains. `exact_step` recovers the RTL comparison
model with ideal observations. `start`, `preserved` and `cycle` carry
the composed bus proof through these choices. Each mask bit has its own
observation history.

* [Crossing](TsSpec/Micro/Crossing.lean) proves conservation of an
  outstanding event and stability of its payload even with arbitrary
  delays. A stable toggle taken by the second receiving edge reaches
  the second stage by the third. A fresh NOW request captures on fast
  edge three or four. Its response may also be a system edge late.
  The system timeout and [calibration timer](TsSpec/Micro/Delayed.lean)
  keep working even with arbitrary delays.
* [Disable](TsSpec/Micro/Disable.lean) and [Cancel](TsSpec/Micro/Cancel.lean)
  allow the fast and system edge alignment to vary each period. Progress
  requires bounded deferral in both directions. A start notification
  must never defer twice consecutively for the cancellation safety proof.
  At idle the previous request cannot fire or produce a late start report.
  [Return](TsSpec/Micro/Return.lean) allows mixed clock result bits at
  the first observation. They must settle by the next one.
* [Gray](TsSpec/Micro/Gray.lean) allows each bit to resolve independently
  across one source transition per sampling aperture. With at most 14
  increments between observations, successive differences recover every
  miss, allowing one still owed until a stable sample. The four-bit
  counter can wrap. The software byte still wraps at 256. The proof
  assumes ordered transitions, supported by the [Gray path constraint](../../board/de25-nano/constraints/ts.sdc).
  `overlapping` gives a counterexample if transitions overlap. Physical
  timing and resolution of metastability are assumptions.

The [post-fit analysis](../../board/de25-nano/test-fourphase/window6.tcl) checks the Gray
paths against 2.4 ns for a 2.5 ns source period. It checks pulse start
against the returning arm toggle and clock result bits against done.
Both use a 5 ns limit, leaving half the 10 ns observation interval for
other delays. These checks measure relative arrival times. The assumption
that a stable input cannot defer twice also depends on metastability
resolving before the second stage samples it.

For each accepted hit, [capture](../src/ts_capture.sv) launches the tick,
bin and edge direction together with the request toggle. If system edge
one sees the request at `req_m1`, edge two copies it to `req_s`. The
[FIFO](../src/ts_fifo.sv) can first write the data on edge three, 20 ns
after edge one. A stall only increases this interval. The handshake
holds the source registers until the acknowledgement returns.

The clocks have no fixed phase relationship. The post-fit check asks
Quartus for the routed paths excluded from ordinary timing analysis.
At each corner it takes the worst setup slack S across all 69 bits of
each of the 21 channels, through the input selector to both the FIFO
RAM and its bypass registers. Subtracting the reported 2.5 ns setup
relationship removes the assumed spacing of the clock edges. The worst
hold slack H from `req_f` to `req_m1`, reported for coincident edges,
bounds how early edge one can see the new request. An earlier edge
would still capture the old value. A negative H allows the first
observation to precede the nominal launch edge.

The required margin is `20 ns + H + S − 2.5 ns − 0.002 ns > 0`.
Both slacks include clock routing, uncertainty and the receiving
register's timing requirement. Taking their minima independently
allows the earliest request and latest data to come from different
channels. The last term allows 1 ps per reported slack for rounding.

The [counter snapshot](../src/ts_snapshot.sv) launches all 64 bits of
`now_f` with `snap_ack_f`. If system edge one sees the acknowledgement at
`snap_ack_m1`, edge two copies it to `snap_ack_s`. Edge three can first
complete a successful NOW_LO read. On that edge the
[bus reply register](../src/ts_raw.sv) takes the low 32 bits and
`now_s` saves the high 32 bits for NOW_HI. The post-fit check uses
the same margin calculation for each word, with its own worst setup
slack and the common hold slack from `snap_ack_f` to `snap_ack_m1`.
It checks the source and destination of every bit at every corner.

The input dividers cross from the 100 MHz system clock to the 400 MHz
counter clock. The [register block](../src/ts_raw.sv) accepts a DIV
write only while the channel is idle. A write to ENABLE or FALLING
can follow at the next system edge, 10 ns later. If counter edge one
sees that enable at `en_m1` or `fall_m1`, edge two copies it to `en_f`
or `fall_f`. The first hit that can load `pre_f` from `div_s` is on
edge three, another 5 ns after edge one.

For these writes the margin calculation therefore uses 15 ns in place
of 20 ns. At each corner S is the worst setup slack across the 24 bits
of each divider on channels 16–19. H is the worst hold slack across
both enable paths for all four channels. The check assumes the channel
has reached idle and no reset interrupts the operation.

For the [periodic output](../src/ts_perout.sv), the last target write
precedes ARM by at least one system cycle. ARM sets `parm_p`, then
`parm_s` rises one system cycle later. If `parm_m1` samples it on
counter edge one, a pulse can start on edge three. That decision uses
the eight byte comparisons made on edge one. The target therefore has
20 ns from the last write to the first relevant comparison. The falling
time is registered as target plus width as late as the ARM write and
copied on edge three, giving 15 ns. Both margins use the hold slack
from `parm_s` to `parm_m1` and assume a stable, running clock.

The [calibration engine](../src/ts_cal.sv) requires a high gate
acknowledgement at closure and a low one for a successful finish.
The last increment of each 19-bit count precedes the falling edge of
`cal_ack_f` by at least one counter cycle. Even allowing simultaneous
launch, a low at `cal_ack_m1` on system edge one reaches `cal_ack_s` on
edge two and can qualify the published counts on edge three. The 20 ns
check covers every bin. A failed burst can copy counts but cannot
publish them as a successful histogram.

[Capture](../src/ts_capture.sv) samples each channel's disabled state
on the counter edge that returns the ping by changing `pong_f`. If
`pong_m1` sees that change on system edge one, `pong_s` changes on edge
two. The earliest use of `disabled_f` by `idle_s` is edge three.
The check allows 20 ns and covers all 21 channels.

The system writes the three reference selection bits and toggles `creq`
together. The 50 MHz controller can use the selection for the presence
test and for `ts_want` two controller periods after `rq[0]` first
samples the request. Check all three bits to each of the 24 fitted
destinations against that 40 ns interval, using the earliest request
and removing the analyser's assumed 10 ns setup relationship. A change
in the fitted destinations requires checking the inventory again.

Quartus excludes automatically identified chains from its design MTBF.
The script marks the first stages for analysis in memory and discards
these assignments on close. [check.py](../../board/de25-nano/check.py) checks every expected
chain at every corner, including the slack from the first stage to the
second. Quartus's total settling time can include slack after the second
stage. The per-chain MTBF check uses the tool's highest reporting band
and its default toggle rates. It estimates risk under those rates.
It gives no deterministic upper bound on resolution time.

### Driver transactions

[Driver](TsSpec/Driver.lean) models the capture paths under the driver
lock. Other software cannot change the latch or masks between accesses.
Autonomous actions and sticky reset can intervene. `cal_available` shows
that checking CAL excludes a channel still reserved by hardware after
a driver timeout. A changed selection
clears the masks, polls IDLE, reads MISSED and NOW, checks STATUS and
installs the new cutoff and masks. `WriteEdges.applied` proves agreement
with the hardware bits for a writable channel in the absence of reset.
An IDLE timeout or failed NOW leaves the driver selection off.
The interrupt checks status even when empty and pops at most twice the
advertised depth, capped at 128 records. A failed check suppresses further reports. Timestamp
conversion can discard a record.

[History](TsSpec/Epoch.lean) dates each queued or held record strictly
before the current fast count. [The hardware proof](TsSpec/Micro/Epoch.lean)
starts with empty slots and assumes a filled sampler pipeline, samples
dated no later than capture and no counter wrap. `Crossing.clock` connects
a fresh NOW reply to the IDLE boundary. `no_previous_selection` excludes
every record already held or queued there from subsequent reports on
that channel under the new selection. The cutoff is the NOW tick before
the enable writes. Equality passes. This concerns decoded event ticks,
with a continuous counter and no intervening clock change.

[Missed](TsSpec/Missed.lean) specifies the eight packed words, the
sticky warning mask and CLEAR. [System.transfer](TsSpec/Micro/Missed.lean)
accounts for the observed Gray delta and a held request discarded on
resynchronisation. The transfer rule needs the Gray observation history
and bound separately from `Background.Legal`. Between reads without
CLEAR or reset, `Driver.interval` relates the driver's logged byte to
misses plus the initial unposted balance less the final balance, modulo
256, when the enabled bank gives no warning. An exact multiple of 256
remains invisible.

[OutputDriver](TsSpec/OutputDriver.lean) proves that a successful disarm
poll leaves no arm outstanding and that an idle gap preserves FIRED and
the pulse count. It checks the four programming writes, acknowledgement
of PEND, minimum pulse width and low time, target overflow and the
three-attempt retry decision. Scheduling takes the locked time conversions
as functions. [Adjust](TsSpec/Adjust.lean) proves the Q32 mapping for a
step, offset or rate change and describes a failed rearm.
[Setup](TsSpec/Setup.lean) relates a switch result to the driver's choice,
checks divider readback and models the raw histogram. It proves that the calculated
centres stay in order and within the tick even when bins are empty.
[CalPort](TsSpec/CalPort.lean) defines the public registers and commands.
[Public.transaction](TsSpec/Micro/Transaction.lean) compares the first
return to idle with `CalPort.execute` using the staged words at acceptance
and the histogram frozen by the raw engine. The result covers DONE,
channel, cleared staging masks and both active rows. [Public.counts](TsSpec/Micro/Interface.lean)
checks the visible counts. A failed command leaves both rows intact.

[`Public.late`](TsSpec/Micro/Late.lean) splits the busy interval at a
driver timeout. Given agreement on the two rows at START, it derives
agreement at timeout, on the last busy edge and on return to idle.
The transaction and visible count proofs supply the command outcome
and four frozen counts for the [driver trace](driver.md#late-completion).
An accepted EVT on the last busy edge reads the old row. An EVT on
the next edge reads the resulting row. Each read uses the public
invariant and the FIFO of its own pre-edge state.

[Engine.Work](TsSpec/Micro/Sequence.lean) tracks the prefix sum, both
uses of the divider and the validated entries in the private bank.
It allows arbitrary intervening accesses. Each busy system edge either
completes the command or decreases a bound that includes the measurement
timer and the remaining divider steps. `Public.terminates` proves
completion for any stream of system edges with reset released, including
loss of lock. A synchronous reset starts a new history.

The [Linux driver model](driver.md) connects these transactions to RAM
visibility, posted writes, concurrent calibration and service histories
from probe through unregistration. The [host replay](../../doc/build.md)
exercises the production C against scripted observations.

### Event delivery

[Path](TsSpec/Micro/Path.lean) connects capture channels to the
[list FIFO](TsSpec/Micro/Fifo.lean). A free channel accepting a selected
event on a fast edge has a new request. `crossing` counts down two
system edges to `arrived`, preserving the polarity, bin and tick even
if other hits occur. The toggle ordering invariant starts with equal
toggles and survives arbitrary sequences of edges. A pending record
cannot be overwritten.

For any channel count n, `one_round` proves that a pending record is
inserted within n successful grants, assuming no reset, CLEAR or
resynchronisation. It counts actual grants in the clock trace. Full FIFO
stalls can take arbitrarily long. A pop from a full FIFO makes room for
the next system edge. The [bus proofs](TsSpec/Timestamp.lean) describe
how continued reads drain older records and reconstruct the timestamp.
[Service](TsSpec/Micro/Service.lean) proves the same grant bound for
independently delayed request and acknowledgement crossings once the
request is visible.

[Array](TsSpec/Micro/Array.lean) and [Front](TsSpec/Micro/Front.lean)
parameterise the event path by the discovered dimensions. Each holding
slot stores a bin in the channel's advertised range. The array uses the
clocked capture controls, delayed toggles, arbiter, list FIFO and missed
bytes. `from_sample` traces each granted record back to a sample accepted
since configuration. `bus` relates the projected update to every bus
offset. Other control effects use the bus semantics directly. This proof
starts at the sampler port and uses a running device with reset released.
`production` instantiates 21 channels, 64 FIFO entries and twelve bins.
The RAM pointer proof and flattened RTL comparison retain the smaller
dimensions in the table.

[`Array.deliver`](TsSpec/Micro/Delivery.lean) follows an accepted
sample forward. Its progress measure counts the request synchronizer
stages still to cross, then the round-robin distance to the pending
channel. [`Driver.Delivery.capture_to_notification`](TsSpec/Delivery.lean)
connects the resulting FIFO position to the register block's IRQ and
the exact position and timestamp in the driver's notification stream.
See the [service assumptions and example](driver.md#event-delivery).

## RTL comparison method

Yosys elaborates each instance, lowers processes and memories to cells,
and writes JSON. [netlist.py](equiv/netlist.py) translates the logic
driving each register and output into Lean bit-vector expressions.
[Fabric wiring](equiv/fabric.py) cuts the hierarchy at named ports,
checks clock connections and includes the signals sent to children
among the outputs. The [integrated comparison](equiv/integrated.py)
independently checks the flattened instance against the composed step.
The two channels share the disable handshake. The comparison checks
`cal_run` and the switched sampler inputs for arbitrary `cal_in`.
The checker requires mappings for all state bits
and ports. Unsupported expressions in a checked path stop the check.

Generated files in `build/verify/rtl/` contain the actual proof
obligations. Lean checks that the power-up constraints agree in both
directions and that each next register value and output agrees for
arbitrary mapped states, inputs and clock edges within each row's
scope. Individual block comparisons include reset. This covers any number of steps starting in matching
states. Changing a parameter or adding a pipeline stage can require
a different state mapping or a new model.

Bit-vector proofs use Lean's `bv_decide` and trust its native evaluation
of the certificate checker. The RTL comparison also trusts the SystemVerilog
frontend, Yosys transformations, cell translator and handwritten mappings. Its scope is the
listed two-state instances. The flattened comparison ends at the sampler,
calibration source and clock-controller ports. The outer wiring in `Joined` is handwritten Lean.
Changing the RTL dimensions requires another comparison for those dimensions.
The [RTL harnesses](../../doc/build.md#formal-verification) cover additional
configurations. Physical sampling, metastability, clock quality, placement
and timing still require their own checks.
