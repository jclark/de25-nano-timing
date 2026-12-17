# Building from source

This repository builds two Debian packages: the FPGA core image and the Linux kernel module.
Both are built against [de25-nano-debian](https://github.com/jclark/de25-nano-debian), which must be built first.
This repository has no standalone FPGA build of its own.

## Core image

```mermaid
flowchart LR
  b(["de25-nano-debian<br/>base FPGA build (main branch)"]) --> q["Apply hooks and compile<br/>base fpga/build.sh"]
  t(["fpga/<br/>timing design"]) --> q
  q --> o1[/"fpga.rbf, fpga.dtbo"/] --> p["Package<br/>base mkdeb-core"] --> o2[/"de25-nano-core-timing_&lt;version&gt;_arm64.deb"/]
```

### Prerequisites

You need a checkout of de25-nano-debian with Task B (U-Boot) built, along with everything needed for its Task F (the FPGA build).
See `build.md` and `fpga/README.md` in de25-nano-debian for Quartus installation and licence requirements.
The timing core must be compiled with the same Quartus version as the base HPS image; using the base build takes care of this.

### Building

Point `BASE` at your de25-nano-debian checkout and run `fpga/build.sh`:

```
BASE=/path/to/de25-nano-debian fpga/build.sh
```

If `BASE` is not set, the script clones or updates de25-nano-debian's `main` branch under `fpga/work/`.
You will still need to build U-Boot in that clone before the core build can finish.

The compile takes about 25 minutes.
It stops with an error if timing is not met or if the design changes any SoC settings.
Next, `fpga/test-fourphase/window6.sh` extracts the sampling instants of every channel from the timing model (taking a few minutes), and `fpga/check.py` checks the compile.
For each header channel, `window6.py` checks that all four pin-to-sampler paths pass through the same calibration switch.
The `.deb` package is created only if no check fails:

| Check | Failure condition |
|---|---|
| `timing` | Any clock has negative setup, hold, recovery, removal or pulse-width slack |
| `clocks` | An expected clock is missing, or has the wrong frequency or phase |
| `critical-warnings` | Any Quartus report contains a critical warning |
| `sta-warnings` | (Warning only) The timing analyser reports a warning not on the expected list |
| `ignored` | An assignment or constraint from this design is ignored or overridden, beyond the known cases listed in `check.py` |
| `sdc` | The Design Assistant flags any clock rule (`CLK-*`) |
| `ring` | Synthesis reports any combinational loop other than the 63 cells of the calibration oscillator, or fails to retain that loop |
| `regions` | The sampler placement regions differ from `fpga/assignments.qsf`, or a sampler is placed outside its region |
| `spread` | (Warning only) A channel's four sampling offsets span more than 450 ps at some timing corner |
| `order` | Missing phase data, or (warning only) adjacent sampling instants cross, including at the group boundary |

`fpga/check.py` also prints per-clock setup and hold slack and Design Assistant rule counts for comparing builds.
With `--window6`, `sample_gaps_ps` in the JSON gives the estimated spacing after each of the four physical samplers, repeated twice per counter period.
A negative gap triggers the `order` warning. It means two sampling instants have exchanged places in the timing model.
The detector counts samples at each level, so an exchange inside the window leaves the count unchanged.
An exchange at its end can leave one fewer usable step. Check the [calibration](how-it-works.md#accuracy-and-calibration) on the board for the affected channels.
You can run it by itself on an existing build tree.

Results go in `fpga/out/`:

| File | Description |
|---|---|
| `fpga.rbf` | FPGA core image, about 2 MB |
| `fpga.dtbo` | Device tree overlay (base overlay plus `fpga/overlay/mctc.dtso`) |
| `window6.txt` | Sampling instants of each channel's four samplers across timing corners |
| `check.json` | Check results and metrics from `fpga/check.py` |
| `de25-nano-core-timing_<version>_arm64.deb` | Debian package with the core image and overlay (see [install.md](install.md)) |

The build tree is `fpga/work/build`.
After modifying a source file, delete `fpga/work/build` and build again; the base build script refuses to reuse a build tree prepared from different sources.

The package version is in `fpga/VERSION`.
Bump it whenever a changed core image leaves the build machine.

### Source layout

| Path | Role |
|---|---|
| `fpga/core.conf` | Core name (`timing`) |
| `fpga/src/ts.sv` | Counter, eight-phase capture, FIFO, registers and periodic output |
| `fpga/src/tsclk.sv` | 10 MHz reference detector and counter clock controller |
| `fpga/ext/ports.svh`, `fpga/ext/logic.svh`, `fpga/ext/connections.svh` | Additions to the base top-level module via its three hooks |
| `fpga/platform-designer.txt`, `fpga/tcl/` | Platform Designer scripts for the MCTC PLL, register bridge and three UARTs |
| `fpga/assignments.qsf` | Pins, sampler placement regions, source files and constraint files |
| `fpga/constraints/ts.sdc`, `fpga/constraints/ts_pll_in.sdc` | Timing constraints; `ts_pll_in.sdc` is read before the PLL's own constraints to define the 10 MHz reference clock on the counter PLL input |
| `fpga/lean/` | Lean 4 proofs for edge detection, `tsclk`'s frequency window and periodic output target calculation |
| `fpga/overlay/mctc.dtso` | Device tree nodes for the MCTC and added UARTs |
| `fpga/VERSION` | Core package version |

### Simulation

Two standalone Verilator 5 testbenches run without Quartus or a board.
Both exit non-zero on failure.

To test the timestamper and periodic output (`ts.sv`):

```
fpga/sim/run-ts.sh
```

This drives pulses at random times on channels that timestamp rising edges, falling edges or both, and checks each timestamp to the eighth of a period and which edge it is marked as, along with missed-edge counts, the FIFO, the snapshot register, the interrupt and the counter output to the hub.
The calibration test supplies edges in known, unequal proportions in the eight steps, checks the counts on two channels and checks that a burst cannot take an enabled channel or inject events into the FIFO.
It tests the digital logic with simulated oscillator edges. The routed ring needs a board to measure its frequency and phase distribution.
It then runs the periodic output as the driver does, arming each pulse after the previous one and checking the clock cycle of every rising and falling edge and, with no channel enabled, the interrupt that each pulse raises.
Before that, it checks that both edges of 1 us pulses are timestamped.
It also tests arming while the previous pulse is high, cancellation, targets in the past and disabling the output.
Make sure `run-ts.sh` passes after any change to `ts.sv`.

To test the clock controller (`tsclk.sv`) together with the timestamper:

```
fpga/sim/run-clk.sh
```

This tests the clock controller through the register bus as the driver uses it: 10 MHz presence detection, successful switches, failing switches (absent reference, off-frequency reference, chattering PLL lock, and reference 0 refusing to lock), loss of an active reference, `NOW_LO` timeouts, `CLEAR`, the channel dividers and a calibration interrupted by loss of lock.
A stand-in PLL model locks only on a 10 MHz signal with the right period and duty cycle.

### Formal verification

The formal checks use SymbiYosys (`sby`) with the `slang` plugin, ABC and Bitwuzla from OSS CAD Suite:

```
cd fpga/formal && sby -f cal.sby && sby -f tsclk.sby && sby -f ts10m.sby && sby -f pout.sby
```

- `cal.sby` proves by induction that a calibration reserves just one disabled channel, keeps both of its enables off and runs the oscillator for a bounded time even if the counter clock stops.
  It uses the full burst length with two channels and allows any response from the counter side.
  Its covers include competing writes, counting while another channel is enabled, reset and loss of lock.
- `tsclk.sby` proves clock controller properties by unbounded k-induction: the PLL reference mux changes only while the PLL is held in reset (with the required wait before and after), `ts_done` toggles once per request, a successful switch ends on the requested reference with a settled PLL lock, a failed switch stays on the previous reference or falls back to reference 0, the PLL input always matches the mux selection (with reference 0 from the divide-by-5 counter), and a steady input is reported not present.
  Its `bmc` task bounds how long a switch can take, and its `cover` task shows every outcome can happen.
- `ts10m.sby` checks the timestamper across independent clocks, with the counter clock stopped or running during switches and a system reset at any cycle.
  It checks the handshakes, event conservation, `NOW_LO`, `STATUS` and the dividers.
- `pout.sby` checks the periodic output across independent clocks, with PLL lock free to drop on any cycle.
  It checks that a pulse rises only on the clock edge that loads the target into the counter (once per arming), falls at `target + width` and cannot stay high, stays low when disabled or unlocked, and leaves the counter side disarmed with every pulse counted once `ARM` and `BUSY` are clear (which is what the driver relies on when cancelling an edge).
  Its `cover` task shows a full pulse, two consecutive pulses, cancellation and other cases can happen.

The other three harnesses use scaled-down parameters.
Allow several minutes for each of `tsclk.sby`, `ts10m.sby` and `pout.sby`.
Each harness header lists what it assumes and what it proves.

### Lean proofs

To check the Lean 4 proofs:

```
fpga/lean/check.sh
```

This requires Lean 4 (via `elan`, using the version in `fpga/lean/lean-toolchain`) with no external packages, and runs in a few seconds.
It fails on any error, warning or unfinished proof.

- `TsSpec/Edge.lean` proves that transitions at least eight samples apart give one edge at the first sample of the new level. With ten samples between transitions, a single wrong sample next to a rise can shift the timestamp by at most one step. The separate `crossed_samples` proof shows which calibration step disappears when a neighbour crosses the final sample of a period.
- `TsSpec/Window.lean` proves the band of frequencies `tsclk` accepts as 10 MHz and that its edge counter cannot overflow.
- `TsSpec/Target.lean` proves the driver's conversion of a periodic output edge time into a hardware target: the result lies on the 2.5 ns grid, is within half a grid step of the exact count, and never moves earlier for a later time.

These proofs check the algorithms as written in Lean. To compare the edge model with `src/ts.sv` using Verilator 5, run

```
fpga/lean/check-edge.sh
```

`EdgeVectors.lean` generates all 512 combinations of the previous level and eight samples.
`tb_edge.sv` drives them through the sampler pipeline and compares the two endpoint levels, decoded position and rising-edge calibration bin.
This checks the digital decoder for all binary input patterns. The test bypasses oscillator selection and the bus.
The frequency-window and output-target proofs rely on manual correspondence to the RTL and C.

## Kernel module

```mermaid
flowchart LR
  k(["de25-nano-debian<br/>kernel build tree"]) --> m["Build module<br/>kernel/build.sh"]
  d(["kernel/driver/"]) --> m
  m --> o1[/"ptp_jclark_mctc.ko"/] --> o2[/"jclark-mctc-modules-&lt;release&gt;_&lt;version&gt;_arm64.deb"/]
```

The driver is a single file, `kernel/driver/ptp_jclark_mctc.c`, built out of tree for one kernel release.
The package holds the compiled module and depends on that kernel package.

### Prerequisites

You need a checkout of de25-nano-debian with Task K (the kernel) built, because the module builds against `work/linux-obj` with the compiler that built the kernel.
The script uses your host compiler if it matches the compiler recorded in the kernel configuration, and falls back to de25-nano-debian's kernel container otherwise.
You need nothing beyond what de25-nano-debian's kernel build needed.

### Building

```
BASE=/path/to/de25-nano-debian kernel/build.sh
```

The build takes a few seconds and puts its outputs in `kernel/out/`:

| File | Description |
|---|---|
| `ptp_jclark_mctc.ko` | Compiled kernel module |
| `jclark-mctc-modules-<release>_<version>_arm64.deb` | Debian package installing the module to `/lib/modules/<release>/updates/` |

The script stops if the module's version string does not match the kernel release.
The package version is in `kernel/VERSION`.

The driver is written to go into `drivers/ptp/` of a Linux kernel tree unchanged, together with the device tree binding in `kernel/binding/`.
