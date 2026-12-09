# Building it

Two things are built, each with its package: the FPGA core image and the kernel module. Both
are built against [de25-nano-debian](https://github.com/jclark/de25-nano-debian), which
must be built first: this repository has no FPGA build of its own.

## The core image

```mermaid
flowchart LR
  b(["de25-nano-debian<br/>its FPGA build, from its main branch"]) --> q["Apply and compile<br/>the base's fpga/build.sh"]
  t(["fpga/<br/>this design"]) --> q
  q --> o1[/"fpga.rbf, fpga.dtbo"/] --> p["Package<br/>the base's mkdeb-core"] --> o2[/"de25-nano-core-timing_&lt;version&gt;_arm64.deb"/]
```

### What it needs first

A checkout of de25-nano-debian in which its Task B (U-Boot) has been built, and everything
its Task F (the FPGA design) needs: see that repository's `build.md` and `fpga/README.md`
for Quartus and its licence. This design must be compiled with the same Quartus version as the
base's HPS image; using the base's build takes care of that.

### Commands

With a checkout of the base somewhere:

```
BASE=/path/to/de25-nano-debian fpga/build.sh
```

Without `BASE`, the script clones the base's main branch into `fpga/work/` (or brings that
clone up to date);
that clone then needs its U-Boot built before the script can finish.

The compile takes about 25 minutes and stops with an error if timing is not met, or if the
design would change the SoC's settings. Then `fpga/test-fourphase/window6.sh` takes the
sampling instants of every channel from the timing model (a few minutes), and
`fpga/check.py` checks the compile; the package is made only if no check fails:

| Check | Fails when |
|---|---|
| timing | any clock's setup, hold, recovery, removal or pulse-width slack is negative |
| clocks | one of this design's clocks is missing, or at the wrong frequency or phase |
| critical-warnings | any report has a critical warning |
| sta-warnings | (warns) the timing analyser gives a warning not known to be expected |
| ignored | an assignment or constraint of this design's is ignored or overridden, beyond the known ones listed in `check.py` with their reasons |
| sdc | the Design Assistant's clock rules (CLK-*) find anything |
| regions | the samplers' placement regions are not those in `fpga/assignments.qsf`, or a sampler is outside its region |
| spread | (warns) a channel's four sampling instants spread over 450 ps at some corner |

It also prints the setup and hold slack per clock and the Design Assistant's counts per rule,
for comparison between builds. `fpga/check.py` can be run by itself on a build tree.
Results, in `fpga/out/`:

| File | What it is |
|---|---|
| `fpga.rbf` | The core image, about 2 MB |
| `fpga.dtbo` | Its device tree overlay: the base's, plus `fpga/overlay/mctc.dtso` |
| `window6.txt` | The sampling instants of each channel's four samplers, per corner |
| `check.json` | The checks' results and the figures behind them |
| `de25-nano-core-timing_<version>_arm64.deb` | The core image and overlay as a package, for [install.md](install.md) |

The build tree is `fpga/work/build`. After changing a source, delete it and build again:
the base's build refuses a build tree prepared from other sources.

The version of the package is in `fpga/VERSION`. Raise it whenever a changed core is given
to anyone.

### Source

| | |
|---|---|
| `core.conf` | The core's name, `timing` |
| `src/ts.sv` | The counter, samplers, FIFO, registers and the periodic output |
| `ext/ports.svh`, `ext/logic.svh`, `ext/connections.svh` | What the design adds to the base's top level, through its three hooks |
| `platform-designer.txt`, `tcl/` | Platform Designer scripts: the MCTC's PLL and its register bridge, the three UARTs |
| `assignments.qsf` | Pins, placement regions for the samplers, source and constraint files |
| `constraints/ts.sdc`, `constraints/ts_pll_in.sdc` | Timing constraints; the second, read before the PLL's own, puts the counter PLL's 10 MHz reference clock on the PLL's input |
| `lean/` | Proofs in Lean of the edge detection, of `tsclk`'s detection window and of the periodic output's target |
| `overlay/mctc.dtso` | Device tree nodes for the MCTC and the UARTs |
| `VERSION` | The package's version |

### Simulation

```
fpga/sim/run-ts.sh
```

Seconds, with Verilator 5; no Quartus and no board. The bench drives edges at random times
on every channel and checks each timestamp to the quarter period, the missed counts, the
FIFO, the snapshot register, the interrupt and the copy of the counter that goes to the
hub. Then it runs the periodic output as the driver does, each pulse armed after the one
before, and checks the clock on which every pulse begins and ends and its timestamp on its
own channel; also a pulse armed while the last is high, a cancelled one, a target already
passed and the enable. Change `ts.sv` only with this passing.

```
fpga/sim/run-clk.sh
```

The clock controller (`tsclk.sv`) with the timestamper, through the bus as the driver uses
it: detection of the 10 MHz inputs, switches that succeed and every kind that fails, a lost
reference, NOW_LO giving up, the dividers, and the Ethernet clock's choice. Stand-in PLLs
lock only on a 10 MHz of the right period and duty. Both scripts exit non-zero on a failure.

### Formal checks

```
cd fpga/formal && sby -f tsclk.sby && sby -f ts10m.sby && sby -f pout.sby
```

SymbiYosys with the `slang` plugin and Bitwuzla (OSS CAD Suite). `tsclk.sby` proves the
clock controller's properties for good (k-induction): each PLL's mux changes only under a
held reset, what a switch's success and failure mean, the Ethernet clock's choice, the mux
data path; its bmc task bounds how long a switch and the Ethernet clock's choice take, and
its cover task shows each outcome can happen. `ts10m.sby` checks the timestamper's side
across independent clocks, with a stopped or running counter clock during a switch and a
system reset at any time: the handshakes, event conservation, NOW_LO, STATUS and the
dividers. `pout.sby` checks the periodic output the same way, with the PLL's lock free to
drop at any step: a pulse begins only on the clock that loads the target into the counter,
once for each arming; it ends on the clock that loads target + width, and cannot stay high;
the output is low when disabled or unlocked; and when the registers say the output is neither
armed nor busy, the counter's side is not armed and every pulse has been counted, which is
what the driver relies on to cancel an edge. Its cover task shows a whole pulse, two pulses,
a cancel and the rest can happen. Small parameters; minutes for `tsclk.sby` and `pout.sby`,
longer for `ts10m.sby`. Each harness's header says what is assumed and what is proved.

### Proofs in Lean

```
fpga/lean/check.sh
```

Lean 4 (through elan; the version is in `fpga/lean/lean-toolchain`), no other packages; a
few seconds. It fails on any error, warning or unfinished proof. `TsSpec/Edge.lean` proves,
for every input, what the four samples of a period make of an edge: exactly one timestamp
for each rising edge, exact to the quarter, and one quarter out at most when the sample
nearest the edge goes the wrong way. `TsSpec/Window.lean` proves the band of frequencies
`tsclk` accepts as 10 MHz, and that its count cannot overflow. `TsSpec/Target.lean` proves
the driver's conversion of a periodic output edge's time to its target: on the output's
grid, within half a grid step of the exact count, never earlier for a later time. These are
proofs about the algorithms as written out in Lean, which follow `src/ts.sv`, `src/tsclk.sv`
and the driver; nothing ties them to the SystemVerilog or the C mechanically.

## The kernel module

```mermaid
flowchart LR
  k(["de25-nano-debian<br/>its kernel's build tree"]) --> m["Build the module<br/>kernel/build.sh"]
  d(["kernel/driver/"]) --> m
  m --> o1[/"ptp_jclark_mctc.ko"/] --> o2[/"jclark-mctc-modules-&lt;release&gt;_&lt;version&gt;_arm64.deb"/]
```

The driver is one file, `kernel/driver/ptp_jclark_mctc.c`, built out of tree for exactly one
kernel. The package holds the built module and depends on that kernel's package.

### What it needs first

A checkout of de25-nano-debian in which its Task K (the kernel) has been built: the module
is built against that build's tree, `work/linux-obj`, with the compiler that built the
kernel. The script uses this machine's compiler if it is the one the kernel's
configuration records, and the base's kernel container otherwise, so it needs what the
base's kernel build needed and nothing more.

### Commands

```
BASE=/path/to/de25-nano-debian kernel/build.sh
```

Seconds. Results, in `kernel/out/`:

| File | What it is |
|---|---|
| `ptp_jclark_mctc.ko` | The module |
| `jclark-mctc-modules-<release>_<version>_arm64.deb` | The module as a package: it goes in `/lib/modules/<release>/updates/` |

The script stops if the module's version string is not the kernel's release. The version
of the package is in `kernel/VERSION`.

The driver is written to go into `drivers/ptp/` of a kernel tree unchanged;
`kernel/binding/` has the device tree binding that would go with it.
