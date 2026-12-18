# A well-defined register interface

> Archived. The FPGA and driver implement [interface 0.1](../../interface.md). The [verification guide](../../build.md#lean-proofs) describes which properties are proved and which are tested.

The task: a register interface specified in its own document, which any FPGA design can
implement, and a driver that depends only on it, so that one driver serves every such
design. This would also make the driver fit to be upstreamed.

The interface must be independent of the sampler. Four-phase sampling,
eight-phase sampling and a [delay-line TDC](../subnanosecond.md#a-tdc-in-the-fpga-design)
must all work with the same driver. Changing the sampler alone must leave
the counter units, snapshot and event read protocols, timestamp hub and
periodic output unchanged. The driver can discover different bin counts
and calibration data without knowing how a channel samples its input.

## Where it stands

The [version 0.1 specification](../../interface.md) keeps the 256-byte register
space and the three reads per event. Indexed channel and histogram
access lets a TDC have more bins than would fit in a direct register
array. A distinct ID prevents a prototype driver from misreading ticks.
The [Lean layout](../../fpga/lean/TsSpec/Registers.lean) covers the offsets,
access modes and event header.

The [register map](../../how-it-works.md#register-map) and the driver use whole
ticks and per-channel bins. The optional Agilex hub operation supplies raw
counter pairs to the common driver. The [verification guide](../../build.md#lean-proofs)
describes the model and the implementation checks.

## What the interface has

- An identifier and a version.
- A description of the hardware including the number of channels, counter
  rate, bin counts and optional features. The [external timestamp design](external-timestamps.md)
  describes removing the pipeline delay in hardware and reporting a tick
  and a bin separately.
- The parts that depend on one SoC, such as the cross-timestamp through the Agilex 5
  timestamp hubs, kept apart from the core interface; the device tree binding kept apart
  too.

## The names

The interface is the multi-channel timestamping clock, MCTC, and the driver is named after
it, not this board: the driver `ptp_jclark_mctc`, its compatible `jclark,mctc`, the PHC's
name "jclark MCTC", the module package `jclark-mctc-modules`, and the ID register, which
reads "MCT1" in 0.1 and "MCTC" on older prototypes. `jclark` is the owner's device-tree prefix. The names are free to change until
a first release.

## Specification and verification

Specify the register interface formally in plain Lean 4 (a design-time dependency only,
not a build dependency; see [correct-verilog.md](correct-verilog.md)):

- **Layout and behaviour in Lean 4**: define both the static register map (offsets,
  bitfields, access modes, with proofs that offsets and fields do not overlap) and an
  executable hardware state machine over 32-bit reads, writes and captured edges,
  together with an abstract driver model. Prove end-to-end protocol properties: untorn
  `NOW_LO`/`NOW_HI` snapshots under locking, FIFO delivery in insertion order and conservation
  across `EVT` reads, atomic `CLEAR` and `MISSED` wrap-around accounting, consistent
  tick and bin numbering, and Q64.32 counts-to-time / `adjfine` re-anchoring (including
  events captured before a re-anchor).
- **RTL against the specification**: SymbiYosys (`yosys-slang`) proves the same
  invariants directly on the SystemVerilog; the executable Lean model can also generate
  sequences of bus operations and expected responses to replay against the RTL in
  Verilator (differential testing).
- **Driver against the RTL**: test the real C driver logic against the real Verilog by
  wiring `readl`/`writel` in a small test harness to Verilator's compiled RTL, testing
  register accesses, IRQ draining, `MISSED` wrap accounting and timestamp conversion on
  the build host without a board or Quartus run.

The [architecture plan](architecture.md) sets out the first protocol to model
and prove before publication. Testing the implementations against the model
leaves formal correspondence as a separate, incremental goal. For example,
a later proof could target the production C for timestamp conversion.
