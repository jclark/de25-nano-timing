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

## To try

- **Lean**, where a proof is worth more than a test bench: the register interface's
  specification, written so that properties of it can be stated and proved; the
  arithmetic from counts to time (rates, fixed-point scaling, the sub-nanosecond
  fraction); properties of `ts.sv`, such as the event queue never losing or reordering an
  event.
- **Sparkle** (github.com/Verilean/sparkle): an HDL embedded in Lean 4, after Clash,
  which simulates and generates SystemVerilog from the same code the proofs are about, and
  has a clock-domain-crossing library. It would suit the queue, the registers and the
  crossings to the system clock, not the parts that depend on the FPGA's clocking and
  placement: the sampler clocks, the PLLs, the placement regions. It is young (0.1).
- **Formal checks of the SystemVerilog as it stands** (assertions, an open-source checker
  such as SymbiYosys), without changing language.
