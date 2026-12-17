# A well-defined register interface

The task: a register interface specified in its own document, which any FPGA design can
implement, and a driver that depends only on it, so that one driver serves every such
design. This would also make the driver fit to be upstreamed.

## Where it stands

The register map is defined only in the header of `fpga/src/ts.sv` (and copied into
`how-it-works.md`). The driver already reads from the hardware the number of channels,
the FIFO depth, the counter rate and which channels are internal. On cores with
calibration it also reads the number of steps per counter clock. The driver still assumes

- a capture delay of four counter clocks, with one extra step subtracted to select
  the preceding interval (33 units with eight steps, 17 with four)
- the cross-timestamp through the Agilex 5 timestamp hubs, read over an Ethernet MAC's
  MDIO.

For calibration, specify that `CAL_COUNT[k]` counts edges in interval `k` of the
corrected timestamp, in time order. A count may be zero. The driver can calculate
centres from these counts without knowing how many physical samplers there are,
which clocks drive them or which codes can disappear. Any check that depends on
the sampler layout belongs with the FPGA design.

## What the interface has

- An identifier and a version.
- A description of the hardware, so that nothing is a constant in the driver: the
  number of channels, the counter rate, the step (four- or eight-phase capture or a TDC), the fixed
  delay, and which optional parts are there.
- The parts that depend on one SoC, such as the cross-timestamp through the Agilex 5
  timestamp hubs, kept apart from the core interface; the device tree binding kept apart
  too.

## The names

The interface is the multi-channel timestamping clock, MCTC, and the driver is named after
it, not this board: the driver `ptp_jclark_mctc`, its compatible `jclark,mctc`, the PHC's
name "jclark MCTC", the module package `jclark-mctc-modules`, and the ID register, which
reads "MCTC". `jclark` is the owner's device-tree prefix. The names are free to change until
a first release.

## Specification and verification

Specify the register interface formally in plain Lean 4 (a design-time dependency only,
not a build dependency; see [archive/correct-verilog.md](archive/correct-verilog.md)):

- **Layout and behaviour in Lean 4**: define both the static register map (offsets,
  bitfields, access modes, with proofs that offsets and fields do not overlap) and an
  executable hardware state machine over 32-bit reads, writes and captured edges,
  together with an abstract driver model. Prove end-to-end protocol properties: untorn
  `NOW_LO`/`NOW_HI` snapshots under locking, in-order event delivery and conservation
  across `EVT` reads, atomic `CLEAR` and `MISSED` wrap-around accounting, consistent
  capture delay correction, and Q64.32 counts-to-time / `adjfine` re-anchoring (including
  events captured before a re-anchor).
- **RTL against the specification**: SymbiYosys (`yosys-slang`) proves the same
  invariants directly on the SystemVerilog; the executable Lean model can also generate
  sequences of bus operations and expected responses to replay against the RTL in
  Verilator (differential testing).
- **Driver against the RTL**: verify the real C driver logic against the real Verilog by
  wiring `readl`/`writel` in a small test harness to Verilator's compiled RTL, testing
  register accesses, IRQ draining, `MISSED` wrap accounting and timestamp conversion on
  the build host without a board or Quartus run. Do not try to formally verify Linux
  kernel C code in Lean; for isolated C arithmetic functions (such as `tic_cyc2ns`), a C
  bounded model checker (such as CBMC) is an optional extra.
