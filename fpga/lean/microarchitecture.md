# From the interface to the hardware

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
A synchroniser advances by one stage per receiving edge.

## What the proofs cover

The RTL comparison uses a separate instance for each row. The model
names are also the command-line arguments.

| Model | RTL instance | Examples of Lean results |
|---|---|---|
| [Sampler](TsSpec/Micro/Sampler.lean) | `ts_fourphase` including `ts_decode`, one channel in group A | Six arbitrary periods of resolved samples give the expected edge, polarity, bin and tick for the second period, including borrow at wrap. |
| [Capture](TsSpec/Micro/Capture.lean) | `ts_capture`, one channel with a 24-bit divider, four bins | Selection, held payload, miss on a busy slot, Gray difference modulo 16, disable acknowledgement and divider reset. |
| [Ring](TsSpec/Micro/Ring.lean) | `ts_fifo`, two channels, two slots, four bins | After reset the pointer difference stays in range. `refinement` proves the full state update agrees with the list model for valid occupancy and mutually exclusive CLEAR and EVT. |
| [Snapshot](TsSpec/Micro/Snapshot.lean) | `ts_snapshot`, 256-cycle timeout | For a drained handshake the third fast edge supplies both words. A held read stalls for at most 256 system edges without reset, even if the fast clock stops. Expiry returns zero and sets NOW_FAILED. |
| [Calibration](TsSpec/Micro/Calibration.lean) | `ts_cal`, two channels, four 19-bit counters | START sets the mask. BUSY drops within 65,577 system edges after acceptance. A successful finish publishes the frozen counts through `Bus.finishCal`. |
| [Periodic](TsSpec/Micro/Periodic.lean) | `ts_perout`, output enabled | Pipelined 64-bit comparison, status word, a reported start racing with clearing PEND, and cancellation. |
| [Reference](TsSpec/Micro/Reference.lean) | `tsclk`, four references, production counters | A missing reference is rejected. An active switch completes within 1,048,644 rising 50 MHz edges without reset, including at most one fallback. This excludes startup, request transfer and return to the bus. Lock may change arbitrarily. |
| [Fabric](TsSpec/Micro/Fabric.lean) | `ts`, two channels with dividers, two FIFO slots, four bins, four references, periodic output enabled | Register decoding, byte writes, registered response, clock result publication, IRQ and child wiring. Each child output is an arbitrary input. |
| [Integrated](TsSpec/Micro/Integrated.lean) | The same `ts` flattened with all five children, full-word transfers, idle cycles and reset | [`cycle`](TsSpec/Micro/Contract.lean) compares every aligned offset, stalls and idle cycles with the bus specification, including concurrent activity. |

The disable and cancellation bounds use four fast edges per system
period and fixed inputs. The last fast edge coincides with or follows
the system edge, with the same ordering each period. IDLE and zero
divider phase follow within seven periods with both enables off and
reset released. After clearing ARM with no further command, the pulse
handshake is idle within nine periods.

### The composed bus theorem

[Integrated.cycle](TsSpec/Micro/Contract.lean) covers every system edge
with reset released, including a coincident fast edge. It compares
read-valid, the returned word, IRQ and the entire projected bus state.
The [decoder](TsSpec/Micro/Decode.lean) derives the effects of an accepted
transfer from `Bus.read` and `Bus.write` at every aligned word in the
256-byte aperture, including reserved words and arbitrary write data.
[System.response](TsSpec/Micro/System.lean) supplies unspecified read
values. History variables retain the last NOW low word and a logical
request number. They never drive the hardware.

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
NOW access and a clock acknowledgement must correspond to a request.
The background rules constrain safety. Progress still needs clock and
service assumptions, as in the separate bounds above.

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
The results are separate lemmas with explicit preconditions.

## How the RTL comparison works

Yosys elaborates each instance, lowers processes and memories to cells,
and writes JSON. [netlist.py](equiv/netlist.py) translates the logic
driving each register and output into Lean bit-vector expressions.
[Fabric wiring](equiv/fabric.py) cuts the hierarchy at named ports,
checks clock connections and includes the signals sent to children
among the outputs. The [integrated comparison](equiv/integrated.py)
independently checks the flattened instance against the composed step.
The two channels share the disable handshake. With the oscillator
absent, synthesis removes the unused calibration run bit.
The checker requires mappings for all state bits
and ports. Unsupported expressions in a checked path stop the check.

Generated files in `fpga/work/micro/` contain the actual proof
obligations. Lean checks that the power-up constraints agree in both
directions and that each next register value and output agrees for
arbitrary mapped states, inputs and clock edges within each row's
scope. Individual block comparisons include reset. This covers any number of steps starting in matching
states. Changing a parameter or adding a pipeline stage can require
a different state mapping or a new model.

Bit-vector proofs use Lean's `bv_decide` and trust its native evaluation
of the certificate checker. The RTL comparison also trusts the SystemVerilog
frontend, Yosys transformations, cell translator and handwritten mappings. Its scope is the
listed two-state instances. The composition ends at the sampler and clock-controller
ports. Other channel counts, depths and bin widths need their own
instantiation or a parameterised refinement proof.
The [RTL harnesses](../../build.md#formal-verification) cover additional
configurations. Physical sampling, metastability, clock quality, placement
and timing still require their own checks.
