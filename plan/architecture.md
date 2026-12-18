# MCTC architecture before publication

Publish a working MCTC with an interface we expect to keep, a modular FPGA
implementation, one Linux driver and a useful demonstration of formal
verification across the hardware/software boundary. Keep the working
four-phase design as the starting point. Each stage should leave something
useful in its own right.

The reason to pursue upstream Linux support is to make the case for
[fractional external timestamps](subnanosecond.md) with real hardware and
a userspace application. A portable driver must retain the fine timing
information supplied by the bins. The DE25-Nano is the first implementation.
Another FPGA should be able to implement the interface and use the same driver.

## Start here

After README.md and build.md, read [the register interface plan](register-interface.md),
[how it works](../how-it-works.md) and [the calibration plan](calibration.md).
The first task is to draft the design of the external timestamp path, from
a sampled edge to a PTP event. Work through one example with unequal bins
and a second with a different number of bins. Use the existing four-phase
and experimental eight-phase designs to expose assumptions.

1. Trace the event through [ts.sv](../fpga/src/ts.sv) and through
   `mctc_enable`, `mctc_irq` and `mctc_event_ns` in the
   [driver](../kernel/driver/ptp_jclark_mctc.c). List what the driver
   relies on and which component should guarantee each property.
2. Propose the event representation and the boundary between sampler,
   queue, registers and driver. Compare a counter value plus a bin index
   with the current combined count. Decide who removes pipeline delay and
   who applies calibration. Explain how NOW, output targets and the counter
   sent to the timestamp hub relate to that representation.
3. Write the observable rules in English and sketch the corresponding Lean
   operations. Review the proposed boundaries before committing to register
   offsets or a large refactor.

## Design the interface and factor both implementations together

Write a standalone interface specification for an implementer. Give the
interface a version and define how a driver discovers capabilities and
rejects unsupported combinations. Specify units, ranges, atomicity, reset,
clock failure, timeouts and interrupt behaviour. Distinguish hardware limits
from driver policy. Decide which prototype interfaces are worth preserving.

**RTL.** Split [ts.sv](../fpga/src/ts.sv) by responsibility. Candidate
boundaries are sampling and bin decoding, capture and clock-domain transfer,
event buffering, counter snapshots, calibration, periodic output, and bus
access. Clock selection already has its own module. Specify the assumptions
and guarantees at each boundary. Keep placement-sensitive logic and vendor
primitives identifiable. Check the hierarchy paths in the timing constraints,
placement assignments, build checks and formal harnesses as modules move.
Separate structural changes from changes in behaviour where practical.

**Linux.** Keep one production implementation. Extract the Agilex-specific
SMTG, MAC, MDIO and ARM counter handling behind an optional capture operation,
taking the stmmac platform glue as a precedent. Consider returning a raw
counter pair so the common driver owns the PHC time conversion. Preserve
capture validation and define what happens if the clock is adjusted during
capture. Keep the portable driver useful without the hub. Factor protocol
and arithmetic where it helps readability and verification. Leave the
source file and kernel module boundaries open until the design warrants them.

Keep the same source buildable with stock and [patched PTP headers](subnanosecond.md).
Check that whole nanoseconds agree and the signed fraction recovers the
calibrated, rate-adjusted timestamp, including ties and second rollover.

## A meaningful Lean result before publication

Use the interface as the common specification. The RTL must produce only
permitted observations. The driver must work for every behaviour the
interface permits. Start with a tractable part of event delivery.

- Model an executable register protocol and a driver routine in Lean.
  Allow captures between bus operations and specify which orders are legal.
  FIFO insertion order can differ from the time order of edges on two inputs.
- First prove that a valid EVT read followed by EVT_LO and EVT_HI gives
  the driver one complete event from the head of the queue, exactly once,
  even if another event arrives between reads. State the locking assumptions.
  Define the effects of an empty read, CLEAR and a reset partway through
  the operation. Include a progress guarantee under explicit service assumptions.
- Extend the accounting to events still crossing clock domains, overflow,
  missed counts and disable/re-enable. Distinguish what the wrapping counters
  can actually tell software from what the model knows.
- Check the corresponding properties on production RTL with SymbiYosys
  and exercise the production C against the model. Replay representative
  transactions with Verilator. Demonstrate that an intentional fault such
  as returning the next event's high word is detected.

State precisely what Lean proves, what is checked directly on the RTL and
what is compared by testing. Formal proofs connecting the implementations
to Lean can grow incrementally. A later trial of
[CLean](https://github.com/Certora/clean) on a self-contained driver function
is one option. Keep Lean a design-time tool.

## Publication milestone

Aim to publish once the factored design works on hardware, the portable
driver delivers fractional external timestamps with the patch, and the
event example connects the Lean work to the code we ship. Update the build,
interface and verification documentation together. Preserve the existing
history. See [publication](public.md) for the documentation and privacy review.

Further proofs, skew characterisation, faster sampling and upstream submission
can proceed in public. A second FPGA implementation is useful evidence of
portability and can follow later.
