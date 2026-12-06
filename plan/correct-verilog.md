# Producing correct Verilog with AI

The task: ways for an AI to produce the design's SystemVerilog and to verify that it is
correct, that it does what it is meant to. The key goal is a loop in which the AI can try
something out and find out, by itself, whether it works. Synthesis into a bitstream
(Quartus) is not part of this task.

What helps: checks a machine can run and judge on its own; fast feedback; properties
stated once and proved, not tested case by case.

## What there is now

The SystemVerilog is written by hand, and checked by a Verilator test bench
(`fpga/sim/run-ts.sh`, seconds): random edges on every channel, each timestamp checked to
the quarter period, the missed counts, the FIFO, the snapshot register, the interrupt and
the counter copy to the hub. It tests cases; it proves nothing.

## Division of labour

An FPGA design has two kinds of work: chip-dependent physical/multi-clock wiring and
system-independent logic and arithmetic. No single tool fits both, so the plan is to split
modules cleanly along that boundary:

- **Verilog-first (SymbiYosys + `yosys-slang` + Verilator)** for the physical and
  multi-clock parts:
  - Chip-dependent hardware: PLLs, pins, four-phase samplers (`ts_capv`), placement
    regions, carry-chain delay lines, and 10 MHz clock selection.
  - The multi-clock and bus shell: clock-domain crossings (400 MHz ↔ 100 MHz toggle
    handshakes) and the Avalon-MM interface, where Quartus's timing file (`ts.sdc`) needs
    stable register names.
  - Formal harnesses live alongside the RTL (e.g. `fpga/formal/`), using unbounded
    induction (`mode prove`) for safety invariants, multiclock bounded model checking for
    async crossings, and mandatory `cover` checks so contradictory assumptions cannot make
    a proof pass vacuously.
- **Lean-first (plain Lean 4 and Sparkle)** for system-independent specifications,
  arithmetic, and self-contained single-clock logic:
  - **Plain Lean 4** (no HDL dependency): the register interface specification, the
    fixed-point arithmetic from counts to time (rates, Q64.32 sub-nanosecond fractions,
    overflow bounds), and calibration math.
  - **Sparkle** (github.com/Verilean/sparkle, 0.2.x, Lean 4): self-contained single-clock
    logic submodules where algorithmic correctness is the hard part (for example a TDC
    delay-line decoder, an event queue core, or a programmable divider). Sparkle gives
    kernel-checked Source → IR proofs (`#ved_*`) and emission checks (`#verify_emit`), and
    emits a standalone `.sv` module that the outer SystemVerilog instantiates like any
    other submodule.
  - **Why Sparkle stays inside single-clock submodules**: Sparkle synthesises single-clock
    modules only (its CDC library is a multi-threaded simulator, not synthesizable
    multi-clock hardware), its built-in SV parser does not accept general hand-written
    SystemVerilog, and its generated modules use internal names and packed outputs that
    sit behind a thin SystemVerilog wrapper.
  - Generated `.sv` files are committed (e.g. under `fpga/src/gen/`) so Quartus builds
    need only SystemVerilog, with a check that Lean regenerates them unchanged. Where
    hand-written SystemVerilog is preferred over Sparkle's emitted text, Yosys equivalence
    checking (`equiv_induct`) can prove it bit-for-bit equivalent to the Sparkle module.

## Done

The experiment's result is three skills: `symbiyosys-formal` (SymbiYosys, `yosys-slang`),
`verilator-sim` (lint and simulation) and `lean-hw-spec` (plain Lean 4 specifications).
They are how the design's SystemVerilog is now written and checked.

## Next

Apply them to the design on main:

- Formal harnesses in `fpga/formal/` for `fpga/src/tsclk.sv` and `fpga/src/ts.sv`: the
  10 MHz clock control and its crossings first, then the existing handshakes, including
  the mid-reset `NOW_LO` corner case and the use-before-declare references in `ts.sv`.
- The register interface in Lean, as in [register-interface.md](register-interface.md).

## Open

- Which modules of the design (existing and planned) belong in each bucket as the design
  grows (10 MHz inputs, TDC, register interface).
- How the verification toolchains (OSS CAD Suite for SymbiYosys/`yosys-slang`, Lean 4 /
  Sparkle) are installed and invoked cleanly by scripts.
