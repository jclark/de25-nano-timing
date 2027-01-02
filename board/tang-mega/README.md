# Tang Mega 138K serial sampler

This is the sampler for the [138K port](../../plan/tang-mega.md).
The clock and lane modules can be simulated together. There is no pin
assignment or loadable image here.

[The clock module](clock.sv) takes a 50 MHz reference and an independent
system clock. The PLL supplies 700 MHz for double data rate sampling.
CLKDIV divides by seven for the 100 MHz counter. Loss of PLL lock clears
the startup sequence asynchronously. After four system clock edges with
lock, the divider and lanes leave reset. Four more edges enable the PLL
output. All lanes must see reset released before the first sampling edge.

[Each lane](ides14.sv) uses IDES14 with CALIB low. The last four samples
of one word and the first ten of the next form one counter tick. At the
receiving edge the counter still holds that tick plus two. The decoder
needs the following tick's first sample to close bin 13. One transition
produces a hit. Multiple transitions flag ambiguity and produce no hit.
For one timestamp per edge, allow at least a full tick between resolved
transitions. The nominal sample spacing is 714 ps.

A lane discards its first five words after reset. The next two words
can produce the first hit. A stopped clock can leave a hit registered.
Reset masks it until the pipeline has refilled, including the first
counter edge after relock.

## Verification

Run from the repository root. The first command uses Lean, Yosys with
slang and Verilator. The second uses Icarus Verilog and the GW5A models
under `$GOWIN_IDE/simlib/gw5a`. Set `GOWIN_IDE` to the IDE directory.

```sh
fpga/lean/check-rtl.sh SerialStart IdesAlign Serial
board/tang-mega/sim/run.sh
```

The [clocked models](../../fpga/lean/microarchitecture.md#proof-scope)
cover the digital logic. The vendor simulation checks both polarities in
every bin, wraparound and restart. A second bench drives sixteen simulated
lanes with different reset delays. It interrupts a pending hit between
system clock edges and checks alignment again after relock.

The physical input count, reset distribution, sampling phase and timing
margins still require a fit and board measurements. The benches use
resolved digital inputs and ideal clocks.
