# Building from source

This repository builds two Debian packages: the FPGA core image and the Linux driver source for DKMS.
Both are built against [de25-nano-debian](https://github.com/jclark/de25-nano-debian), which must be built first.
It also builds the skew calibration program, which needs nothing from there.
This repository has no standalone FPGA build of its own.

Everything that the builds and checks write goes in `build/`, which Git ignores.
You can delete it, or any directory in it, at any time.

| Directory | Contents |
|---|---|
| `build/fpga`, `build/kernel` | The packages and the files that go with them |
| `build/calibrate` | The skew calibration program |
| `build/quartus` | The Quartus build tree, several hundred megabytes |
| `build/base` | A clone of de25-nano-debian, if you do not supply one |
| `build/sim`, `build/formal`, `build/lean`, `build/verify` | Simulations, SymbiYosys runs, compiled proofs, and comparisons of the RTL and driver with the Lean model |
| `build/trials` | Placement trials from `board/de25-nano/test-fourphase` |

## Core image

```mermaid
flowchart LR
  b(["de25-nano-debian<br/>base FPGA build (main branch)"]) --> q["Apply hooks and compile<br/>base fpga/build.sh"]
  t(["fpga/<br/>timing design"]) --> q
  q --> o1[/"fpga.rbf, fpga.dtbo"/] --> p["Package<br/>base mkdeb-core"] --> o2[/"de25-nano-core-timing_&lt;version&gt;_arm64.deb"/]
```

### Prerequisites

For the FPGA package, use de25-nano-debian with the `mkdeb-core` documentation hook (commit `cb2ce76` or later on main). Earlier versions omit `build-info.json`.
You need a checkout of de25-nano-debian with Task B (U-Boot) built, along with everything needed for its Task F (the FPGA build).
See `build.md` and `fpga/README.md` in de25-nano-debian for Quartus installation and licence requirements.
The timing core must be compiled with the same Quartus version as the base HPS image; using the base build takes care of this.

### Choosing the base

The released base and the development HDLCD base use different video hardware.
HDLCD is under development on the base's `hdlcd` branch. Point `BASE` at
a checkout of a revision that supports both HDMI clock rates.
Use its matching kernel with the two HDLCD fixes and built-in display,
HDMI bridge and GPIO drivers described in its `kernel/README.md`.
Keep the combined overlay with its image. The base supplies LPDDR4B and
both HDMI clock rates. The HPS settings stay the same.

The lightweight bus decodes separate register windows. The HDLCD base
takes interrupt bit 31 above the extension hook. All interrupts are level high.

| Device | HPS byte address | FPGA interrupt | GIC SPI |
|---|---|---|---|
| Ethernet PTP reference | 0x20010100 | — | — |
| HDMI clock select (HDLCD base) | 0x20010120 | — | — |
| HDLCD | 0x20010400–0x200107ff | 31 | 80 |
| MCTC | 0x20011000–0x200110ff | 0 | 49 |
| UARTs | 0x20012000, 0x20012200, 0x20012400 | 1–3 | 50–52 |

`ts_axi_lite_regs` lives here so simulation and proofs work without
a base checkout. The HDLCD branch's `axi_lite_regs` has no stall input.
The two names allow both modules to compile together.

When the base exports a stall-capable adapter, require the first base
release providing it. The base should include the source once in the
project and connect `waitrequest` explicitly in `hdlcd_axi`. Remove the
local source and its QSF entry together. Use the same pinned base source
for standalone simulation, the protocol proofs and the RTL comparison.
Keep two instances with separate request buffers and responses.
The shared adapter suppresses both register strobes during reset.
Update HDLCD’s protocol assertions to require that behaviour even
when a complete write was buffered. Its register file already gives
reset priority.

| Instance | Byte address bits | `waitrequest` | Reset |
|---|---:|---|---|
| HDLCD | 10 | Tied low | Video |
| MCTC | 8 | `u_ts.avs_waitrequest` | System |

Platform Designer still decodes both windows. The upstream peripheral
bridge can delay a display register access behind a snapshot. The full
AXI4 framebuffer port to LPDDR4B is independent.

### Building

Point `BASE` at your de25-nano-debian checkout and run `board/de25-nano/build.sh`:

```
BASE=/path/to/de25-nano-debian board/de25-nano/build.sh
```

If `BASE` is not set, the script clones or updates de25-nano-debian's `main` branch in `build/base`.
You will still need to build U-Boot in that clone before the core build can finish.

The compile takes about 25 minutes.
It stops with an error if timing is not met or if the design changes any SoC settings.
Next, `board/de25-nano/test-fourphase/window6.sh` extracts the sampling instants of every header input from the timing model (taking a few minutes), and `board/de25-nano/check.py` checks the compile.
For each header channel, `window6.py` checks that all pin-to-sampler paths pass through the same calibration switch.
It checks that phase zero comes first and the final phase comes last before the next tick.
The decoder counts samples, so the script sorts the interior instants before calculating bin widths.
The `.deb` package is created only if no check fails:

| Check | Failure condition |
|---|---|
| `timing` | Negative slack, missing analyses for the system, controller, reference, ring or sampler clocks, or disagreement between the five timing tables and the short summary |
| `clocks` | An expected clock is missing, or has the wrong frequency or phase |
| `critical-warnings` | Any Quartus report contains a critical warning |
| `sta-warnings` | (Warning only) The timing analyser reports a warning not on the expected list |
| `ignored` | An assignment or constraint from this design is ignored or overridden, beyond the known cases listed in `check.py` |
| `sdc` | A clock finding other than the counter PLL input definition, the ring clock on the last delay cell or the HDLCD base’s exact pair of logically exclusive video clock groups |
| `hdmi` | On the HDLCD base, either pixel rate or forwarded clock is missing or wrong, or any of the 27 outputs lacks passing setup and hold results at all four corners |
| `ring` | Synthesis reports any combinational loop other than the 63 cells of the calibration oscillator, or fails to retain that loop |
| `skew_pin` | JP2 pin 40 differs from the 3.3 V LVCMOS output on BV16 |
| `skew` | At any corner, a different register drives pin 40 or one of the twelve first-stage samplers on channel 20, or a path is missing |
| `regions` | The sampler placement regions differ from `board/de25-nano/assignments.qsf`, or a sampler is placed outside its region |
| `gray` | Missing or failing post-fit 2.4 ns skew check across the 21 four-bit missed counters |
| `fifo` | A request or event data path is missing, or the held timestamp, bin or edge direction has no positive setup margin at the earliest FIFO write |
| `now` | The snapshot acknowledgement or any of the 64 data paths is missing or duplicated, a bit reaches the wrong register, or either word has no positive setup margin when NOW_LO can first complete |
| `divider` | A divider bit or enable path on channels 16–19 is missing, duplicated or misconnected, or the divider has no positive setup margin at the first enabled hit |
| `notice`, `clock_result` | Missing or failing 5 ns skew check for pulse start relative to arm acknowledgement, or clock selection and failure relative to done |
| `pulse` | A target, falling time or ARM path is missing or duplicated, or either time has no positive margin before use |
| `cal_counts` | A histogram bit or gate acknowledgement path is missing or duplicated, or the count has no positive margin at successful completion |
| `idle` | A channel disable sample or acknowledgement path is missing or duplicated, or the sample has no positive margin when IDLE uses it |
| `clksel` | Reference selection can arrive too late for the first controller decision, or a path is missing or duplicated |
| `synchronizers` | A first stage is missing or duplicated, has no positive interstage slack, or lacks a worst-case MTBF estimate above a billion years at the Quartus default rates |
| `spread` | (Warning only) A channel's sampling instants deviate from their nominal positions by a range of more than 350 ps at some timing corner |

`board/de25-nano/check.py` also prints per-clock setup and hold slack and Design Assistant rule counts for comparing builds.
You can run it by itself on an existing build tree. For the crossing checks, run
`window6.sh` first and pass its output to `check.py --window6`. Keep the matching
`rptw6/` directory with the design. The JSON includes the first-stage slack
of every expected synchronizer and the margins and limiting paths for
the held data crossings at every corner. See the
[clock crossing assumptions](../fpga/lean/microarchitecture.md#clock-crossings).

Results go in `build/fpga/`:

| File | Description |
|---|---|
| `fpga.rbf` | FPGA core image, about 2 MB |
| `fpga.dtbo` | Device tree overlay (base overlay plus `board/de25-nano/overlay/mctc.dtso`) |
| `window6.txt` | Sampling instants, bin widths and RMS quantisation error per header channel across timing corners |
| `doc/build-info.json` | The version and image checksum, the pins of each channel, and Quartus's estimates of its delay and bin sizes |
| `check.json` | Check results and metrics from `board/de25-nano/check.py` |
| `de25-nano-core-timing_<version>_arm64.deb` | Debian package with the core image and overlay (see [install.md](install.md)) |

`board/de25-nano/build-info.py` writes `build-info.json` from the design's reports. The comment at the top
of the script describes the fields. To produce the file for an existing build, run `window6.sh`
and then the script, from the checkout that the image was built from.

The build tree is `build/quartus`.
After modifying a source file, delete `build/quartus` and build again; the base build script refuses to reuse a build tree prepared from different sources.

The package version is in `board/de25-nano/VERSION`.
Bump it whenever a changed core image leaves the build machine.

### Source layout

| Path | Role |
|---|---|
| `board/de25-nano/core.conf` | Core name (`timing`) |
| `fpga/src/ts_axi_lite_regs.sv` | AXI4-Lite to the internal register port |
| `fpga/src/ts.sv` | Public registers, calibration commands and event fraction |
| `fpga/src/ts_raw.sv` | Raw FIFO and register engine, counter and calibration input switch |
| `fpga/src/ts_centers.sv`, `ts_cal_control.sv`, `ts_divide.sv`, `ts_banks.sv` | Shared calculation, validation, lookup and atomic publication |
| `fpga/src/altera/ts_ring_agilex5.sv` | Agilex 5 ring oscillator for bin and skew calibration |
| `fpga/src/ts_skew.sv`, `fpga/src/ts_skew_div.sv` | Source selection, ring enable and divided output |
| `fpga/src/ts_multiphase.sv` | Multiphase sampling, channel grouping, sample alignment and latency-corrected tick and bin |
| `fpga/src/ts_capture.sv`, `ts_fifo.sv` | Held transfers, missed counts and queue |
| `fpga/src/ts_snapshot.sv`, `ts_cal.sv`, `ts_perout.sv` | Snapshot, calibration and output handshakes |
| `fpga/src/tsclk.sv` | 10 MHz reference detector and counter clock controller |
| `board/de25-nano/ext/ports.svh`, `board/de25-nano/ext/logic.svh`, `board/de25-nano/ext/connections.svh` | Additions to the base top-level module via its three hooks |
| `board/de25-nano/platform-designer.txt`, `board/de25-nano/tcl/` | Platform Designer scripts for the MCTC PLL, register bridge and three UARTs |
| `board/de25-nano/assignments.qsf` | Pins, sampler placement regions, source files and constraint files |
| `board/de25-nano/constraints/ts.sdc`, `board/de25-nano/constraints/ts_pll_in.sdc` | Timing constraints; `ts_pll_in.sdc` is read before the PLL's own constraints to define the 10 MHz reference clock on the counter PLL input |
| `fpga/lean/` | Lean 4 bus specification and proofs for capture, delivery, timing and control |
| `board/de25-nano/overlay/mctc.dtso` | Device tree nodes for the MCTC and added UARTs |
| `board/de25-nano/VERSION` | Core package version |

### Simulation

The standalone Verilator 5 benches run without Quartus or a board.
All exit non-zero on failure.

```
fpga/sim/run-axi.sh +verilator+seed+37
```

The AXI master varies AW, W, AR and response timing independently.
The scoreboard checks accepted payloads, byte strobes, stalled requests
and responses. It exercises the 21-channel core with synthetic events,
a stopped counter, timeout and retry, reset, CLEAR, calibration, IRQ,
ordered reads and the periodic output.

After building, exercise the generated interconnect with

```
board/de25-nano/sim/run-peripheral.sh
```

An optional first argument names the applied `baseline-a55` directory.
This test starts at the lightweight HPS AXI input. It uses the generated
bridges, interconnect and reset controller, a model of the synchronous
FIFO RAM primitive and the core RTL from that build. It measures latency,
checks returned IDs and checks that both halves of a posted write reach
the adapter by the STATUS address handshake and that the write takes
effect before STATUS is sampled. It queues writes during a stopped-clock NOW
and checks the last value. With HDLCD it also exercises the display
registers, interrupt independence, MCTC operation during video reset and
read response routing across both targets. Video events are synthetic.
The test leaves CPU ordering outside the simulated path.

To test the core with synthetic [sampler events](sampler.md), run

```
fpga/sim/run-bins.sh
```

A synthetic sampler drives 1, 5, 8, 12 and 128 bins. The bench checks discovery,
both directions, every histogram count and each calibrated fraction.
It compares Q32 readback with the previous driver's C calculation, including
empty bins. It also checks failed commands, reset and queued ticks across
wrap, with the first pop on the same cycle as publication.

To check the sampler alone at four, eight and twelve phases, run

```
fpga/sim/run-multiphase.sh
```

The bench drives random transitions on five channels across all three groups and checks every timestamp through counter wrap.

To test the timestamper and periodic output (`ts.sv`):

```
fpga/sim/run-ts.sh
```

This drives pulses at random times on channels that timestamp rising edges, falling edges or both, and checks each tick, bin and edge direction, along with missed-edge counts, the FIFO, the snapshot register, the interrupt and the counter output to the hub.
A burst of 2048 transitions one tick apart exercises multiple missed edges per system clock, byte wrap and a pending record held behind a full queue.
The congestion test keeps all 21 channels competing for one free slot at a time and checks two complete rounds through the registers.
With different calibration tables active on channels 4 and 20, the bench checks the readback and the EVT fraction for every bin on both channels.
The bin calibration test supplies edges in known, unequal proportions in all twelve bins, checks the counts on two channels and checks that a burst cannot take an enabled channel or inject events into the FIFO.
The bench drives simulated edges directly on `cal_in` and checks `cal_run`.
It counts ring edges for both divider modes, loops the output back into an external channel and checks both timestamps reach the FIFO.
It also checks that a stop with no further ring clocks clears the output.
Timing analysis budgets 5 ns per ring cycle, including reset release and minimum pulse widths.
The actual frequency and phase distribution need to be measured on a board.
It then runs the periodic output as the driver does, arming each pulse after the previous one and checking the clock cycle of every rising and falling edge and, with no channel enabled, the interrupt that each pulse raises.
Before that, it checks that both edges of 1 us pulses are timestamped.
It also tests arming while the previous pulse is high, cancellation, targets in the past and disabling the output.
The recovery bench stops the counter during calibration, retries as soon as lock returns and checks both recovery and a stuck gate acknowledgement.
It also checks that a refused ARM+EN leaves FIRED and IE intact.
Make sure `run-ts.sh` passes after any change to `ts.sv`.

To test the clock controller (`tsclk.sv`) together with the timestamper:

```
fpga/sim/run-clk.sh
```

This tests the clock controller through the register bus as the driver uses it: 10 MHz presence detection, successful switches, failing switches (absent reference, off-frequency reference, chattering PLL lock, and reference 0 refusing to lock), loss of an active reference, `NOW_LO` timeouts, `CLEAR`, the channel dividers and a bin calibration interrupted by loss of lock.
A stand-in PLL model locks only on a 10 MHz signal with the right period and duty cycle.

### Formal verification

The formal checks use SymbiYosys (`sby`) with the `slang` plugin, ABC and Bitwuzla from OSS CAD Suite:

```
fpga/formal/check.py
```

The runner compares the harnesses and expanded task lists with the
expected jobs, modes and event widths before running every task.
Use `fpga/formal/check.py --list` to check the inventory alone.

- `axi.sby` proves request pairing, arbitration, payload and response stability by induction at 8 and 10 address bits.
  It allows arbitrary register stalls and host backpressure, assumes initial reset and a one-cycle registered reply after acceptance.
  Covers exercise both write orders, contention, reset and recovery. The `core` task uses the real two-channel core to reach a write during NOW_LO, reset during the stall and a stalled EVT reply with another record queued.
- `decode.sby` proves the alignment of the production samplers and decoder against serial samples by induction.
  It assumes ideal clocks with twelve sampling instants per tick and independent resolved inputs on four channels split between the two header groups and the internal group.
  Once the pipeline fills, a window with at most one transition gives the correct hit, direction, tick and bin, including the borrow at counter wrap.
- `msi.sby` proves one request per software arm, with at most one message in flight.
  Covers include masking, reset during transmission and rearming before, during or after acknowledgement.
- `pcie.sby` proves single-word packet framing, format conversion, address isolation and stability during stalls.
  Covers include an out-of-range EVT alias, a four-word-header MSI write and a delayed acceptance.
- `serial.sby` proves the four-bin and fourteen-bin serial decoder by induction.
  It checks adjacent valid words, ambiguity, bin, polarity and the original tick.
  Run `fpga/sim/run-serial.sh` to compare every window with Lean and Verilator.
  The [Tang Mega sampler checks](../board/tang-mega/README.md#verification)
  exercise PLL startup and lane alignment with the Gowin models.
- `event.sby` runs induction and cover tasks for each bin width from 1 to 16 bits.
  It checks selection, held data and misses for one undivided channel with arbitrary events and acknowledgements.
  It separately proves the production FIFO against a shift queue with two channels and depth two.
  It checks header, latch, occupancy, acknowledgements and missed counts. A reset can occur during service.
  Covers include pop and insertion on one clock, full and empty reads, CLEAR and reset.
- `arbiter.sby` proves round-robin selection on the 21-channel, 64-entry FIFO by induction.
  Between resets, CLEARs and clock resynchronisations, at most 20 successful insertions can bypass a continuously pending channel.
  Covers exercise that worst case, wraparound and a full queue.
- `cal.sby` proves by induction that bin calibration reserves just one disabled channel, keeps both of its enables off and asserts `cal_run` for a bounded time even if the counter clock stops.
  It checks that only the selected channel switches to `cal_in` and all others keep their own inputs.
  It uses the full burst length with two channels and allows any response from the counter side.
  It checks acceptance even with a previous acknowledgement high and failure if it persists at gate opening.
  It checks the idle and fault guards on the skew source and mutual exclusion with bin calibration.
  A second instance with automatic calibration disabled checks direct input wiring,
  refusal of START and continued acceptance of DEFAULT and REPLACE.
  The skew-enabled instance’s covers include both divider selections, competing writes in both orders, counting while another channel is enabled, reset and loss of lock.
- `tsclk.sby` proves clock controller properties by unbounded k-induction: the PLL reference mux changes only while the PLL is held in reset (with the required wait before and after), `ts_done` toggles once per request, a successful switch ends on the requested reference with a settled PLL lock, a failed switch stays on the previous reference or falls back to reference 0, the PLL input always matches the mux selection (with reference 0 from the divide-by-5 counter), and a steady input is reported not present.
  Its `bmc` task bounds how long a switch can take, and its `cover` task shows every outcome can happen.
- `ts10m.sby` checks the timestamper across independent clocks, with the counter clock stopped or running during switches and a system reset at any cycle.
  The `prove` task uses ABC PDR to check the event handshakes, conservation and a rising-edge divider with arbitrary sampler events.
  The `bmc` task checks the snapshot handshake, `NOW_LO` and `STATUS` for 50 steps.
- `pout.sby` checks the periodic output across independent clocks, with PLL lock free to drop on any cycle.
  It checks that a pulse rises only on the clock edge that loads the target into the counter (once per arming), falls at `target + width` and cannot stay high, stays low when disabled or unlocked, and leaves the counter side disarmed with every pulse counted once `ARM` and `BUSY` are clear (which is what the driver relies on when cancelling an edge).
  It checks that a refused arming leaves IE and FIRED unchanged except for a concurrent start report.
  Its `cover` task shows a full pulse, two consecutive pulses, cancellation and other cases can happen.

The integration harnesses use scaled-down parameters. The counter and timestamp fields retain their full widths.
`tsclk.sby` and `pout.sby` take a few minutes each; `ts10m.sby` takes longer.
Each harness header lists what it assumes and what it proves.

### Lean proofs

To check the Lean 4 proofs:

```
fpga/lean/check.sh
```

This requires Lean 4 (via `elan`, using the version in `fpga/lean/lean-toolchain`) with no external packages.
It fails on any error, warning or unfinished proof.

- `TsSpec/Edge.lean` proves detection for rising transitions at least one tick apart, and the one-period falling case. Its one-sample error bound needs one tick plus two sample intervals between transitions.
- `TsSpec/Registers.lean` defines the [0.3 byte offsets](interface.md#access-and-discovery), checks the layout and proves the packed header round trip.
- `TsSpec/Device.lean` and `TsSpec/Bus.lean` define the device description and the state seen by the driver. `Bus.read` and `Bus.write` take an offset and return a 32-bit word and the next state. Only EVT and NOW_LO reads and writes to the listed controls, including CLEAR, can change state. Each read of REFOK, REFINFO or REFFREQ can return an arbitrary word in this model.
- `TsSpec/Channels.lean` relates ID, VERSION, FREQ, INFO and indexed CHINFO reads to the device constants. Raw events carry a bin within the sampler range. It proves IDLE behaviour, the disable acknowledgement, idle-only divider programming and the spacing of selected edges.
- `TsSpec/ClockBus.lean` proves snapshot word pairing, timeout, rejection of late replies, sticky NOW_FAILED and recovery. It also proves switch guards, SWITCHING and the publication of the active reference, lock and failure on completion.
- `TsSpec/Periodic.lean` proves ARM, BUSY, PEND and count behaviour. A cancellation can race with a rise. Once ARM and BUSY both read clear, the old request can no longer fire.
- `TsSpec/Calibration.lean` proves START acceptance, protection of both edge masks while BUSY, failed completion and indexed readout of the frozen histogram only after DONE.
- `TsSpec/Event.lean` proves FIFO order. `TsSpec/Protocol.lean` runs the driver's locked reads at 0x28, 0x2c, 0x30 and 0x0c. It derives sticky RESET and rejection on reset or lock loss, permits intervening insertions and proves the queue and latch effects. The reader lock excludes CLEAR. A separate recovery rule shows what survives CLEAR.
- `TsSpec/Accounting.lean` proves that selected edges equal pending plus queued plus popped plus missed events for any sequence of actions. CLEAR starts a new interval with the held requests. This is a count invariant. Given space and a grant, continued service retrieves the held event after its predecessors. The byte difference gives an exact count with reliable transfer, fewer than 256 misses and no counter reset.
- `TsSpec/Arbitration.lean` proves that with `n` channels a selected edge with a free holding slot enters the FIFO within `n` successful grants, including its own. The model assumes intact transfer to the system side, enough space over time and uninterrupted service. Other requests may change at every grant. The `held_head` theorem derives delivery of an already held request through bus reads using the FIFO depth from INFO.
- `TsSpec/Timestamp.lean` combines the grant bound with FIFO order. Given continued exclusive reads it derives when the record reaches the head, even with later insertions. With good status and a representable time it proves exact reconstruction of calibrated Q32 time from the rounded time and residual. It also proves the residual range and continuity at a rate change.
- `TsSpec/Multiphase.lean` connects the resolved edge to that theorem using the multiphase sampler, aligned counter history and inverted samples for a fall. The edge must pass any divider and have a free slot at capture.
- `TsSpec/Window.lean` proves the frequency window for 10 MHz presence.
- `TsSpec/Target.lean` proves nearest-tick rounding with a fractional anchor, monotonicity and separation of targets at least a tick apart.
- `TsSpec/Progress.lean` defines the six operation deadlines and the grant bound. `TsSpec/Polling.lean` compares the device budgets with the driver timeouts.
- `TsSpec/Driver.lean` models capture mask writes, IDLE polling, snapshot reads and the bounded interrupt drain under the driver lock. `TsSpec/Epoch.lean` proves that the tick cutoff excludes records held or queued at the IDLE boundary.
- `TsSpec/Missed.lean` specifies packed counters and sticky uncertainty and proves the driver's modulo-256 difference across an interval of transfers.
- `TsSpec/OutputDriver.lean` covers cancellation, scheduling, programming, retry and interrupt acknowledgement. `TsSpec/Adjust.lean` covers changes to the clock mapping and the effect of rearming failure.
- `TsSpec/CalPort.lean` models discovery, staging, readback, commands and lookup.
  It proves that a failed hardware operation keeps the whole active array,
  and that a successful replacement preserves skew and the other channels.
- `TsSpec/Startup.lean` models the defaults and calibrations at probe. It proves that a failed calibration leaves every channel with a valid array and does not stop the probe.
- `TsSpec/Cycles.lean` proves that adjustments leave cycle readings unchanged for both a snapshot and a single hub capture.
- `TsSpec/Setup.lean` covers reference selection, switch outcomes, divider programming and calibration.
  It proves that a histogram with at least 4096 edges gives one centre per bin in nondecreasing order within the tick, including empty bins.

The bus model describes accepted full-word accesses. Hardware transitions
supply disable acknowledgements, snapshot replies, pulse starts, switch
outcomes and calibration results. The snapshot model uses a logical request
number and the 10 µs interface deadline. The proofs describe what the driver
observes given these transitions.

### Clocked Lean models and RTL comparison

[TsSpec/Micro](../fpga/lean/microarchitecture.md) models individual clock
edges, synchronisers, queues and timers. Its [progress proofs](../fpga/lean/microarchitecture.md#progress-at-the-bus)
relate the clocked bounds to the interface deadlines. The
[clock crossing proofs](../fpga/lean/microarchitecture.md#clock-crossings)
allow late observations and skew between bits under explicit timing assumptions.
The [composed bus theorem](../fpga/lean/microarchitecture.md#the-composed-bus-theorem)
covers aligned full-word accesses at every offset, stalled reads and idle cycles.
The [calibration proof](../fpga/lean/TsSpec/Micro/Transaction.lean) follows
each accepted command through completion. The `Public` comparison
checks the flattened two-channel, four-bin `ts` against the composed
clocked model at 400 MHz.
[Background.lean](../fpga/lean/TsSpec/Background.lean) constrains concurrent
hardware activity. The combined invariant starts at the first system reset edge.
To check the handwritten proofs and compare initial states, transitions
and outputs with elaborated SystemVerilog, use Python 3.10 or later and
Yosys with the slang plugin alongside Lean. The serial decoder comparison
also requires Verilator and a C++ compiler.

```
fpga/lean/check-rtl.sh
```

The [coverage table](../fpga/lean/microarchitecture.md#proof-scope)
lists the configurations and assumptions for each module.
`fpga/lean/check-rtl.sh --list` checks the Lean proofs and lists the
comparison jobs without running them. Even a named comparison checks
the full job inventory against the SystemVerilog files directly under
`fpga/src/`. The device-specific oscillator in `src/altera/` is a
black box in the wiring check.

### Comparing implementations

Run these from the repository root with Lean, Verilator, a host C and C++ compiler and Python 3.

```
fpga/sim/run-replay.sh
kernel/test/time.py
```

The first test exports the Lean register layout with `Layout.lean`.
`check-offsets.py` compiles assertions against the driver macros, checks
the word indices, read cases and write selects in `ts.sv` and `ts_raw.sv` and emits the
adapter's byte offsets. It expects the existing decoder syntax.
`DriverReplay.lean` scripts driver transactions by offset.
`driver.py` checks the register and timeout of every poll site, then compiles
functions extracted from the production driver with a host shim and Linux
PTP headers. Replay checks lock coverage, MMIO order, selection and cutoff
changes, the drain limit at depths 4 and 4096, reported ticks, missed counts and warnings.
It also exercises periodic output cancellation, interrupts and late retries,
clock adjustments, calibration and reference switching. Replay checks completion status for successful and failed commands, including histograms with empty bins. It retries an enable after a calibration
timeout, first while the hardware is busy and again when it finishes. Capture uses
identity timestamp conversion. The clock adjustment cases check the Q32
mapping separately.

`Replay.lean` emits each offset and word from the proved event transaction.
The production C `mctc_pop` issues AXI reads through Verilated
`ts_axi_lite_regs` to a shim around `ts_fifo`. The shim supplies clock and
fault bits and drives arrivals, resets and lock loss. Replay compares each
accepted address and returned word with Lean, then the driver result, event
latch and FIFO level. It must detect both a substitution of the next head's
high word and a second pop during a stalled EVT response.
`kernel/test/time.py` compares the reference centre calculation and the production skew, event conversion and output-target helpers
with Python integer arithmetic using both PTP event layouts. Kernel division helpers have host equivalents.
These comparisons exercise specific cases. The Lean theorems quantify over the model,
and the SymbiYosys properties apply directly to RTL under their harness assumptions.
These tests do not prove formal equivalence of the implementations to Lean.

### Driver verification

Run the [driver model and proof audit](../fpga/lean/driver.md) with Lean alone.
The check also requires every Lean source under `fpga/lean/TsSpec/` to
be imported, directly or indirectly, by `TsSpec.lean`.

```
fpga/lean/check.sh
```

For the supplementary production checks, use the following command.

```
kernel/verify/run.sh
```

This includes Lean, replay and the arithmetic tests above. It also runs
CBMC on production driver paths and exercises the callbacks with GCC,
sanitizers and a simulated register block. See the
[tools, coverage and assumptions](../kernel/verify/README.md). The enable
contract comes from Lean. A scratch change on channel 31 checks that
symbolic execution detects a missing calibration guard.

## Kernel module

```mermaid
flowchart LR
  k(["de25-nano-debian<br/>kernel build tree"]) --> m["Check build and package<br/>kernel/build.sh"]
  d(["kernel/driver/"]) --> m
  m --> o1[/"ptp_jclark_mctc.ko"/]
  m --> o3[/"ptp_jclark_mctc_core.ko"/]
  m --> o2[/"jclark-mctc-dkms_&lt;version&gt;_all.deb"/]
```

The package holds the sources of both modules, a `dkms.conf` and a udev rule for `/dev/ptp_mctc`.
It depends on dkms, gcc, make and the base's `linux-headers-de25-nano`.
DKMS builds both modules for every installed kernel that has its headers.

`kernel/driver/mctc_platform.c` matches the device tree node, maps the registers
and supplies the interrupt number and module options to the core.
On systems with the Arm architected timer, the platform module also includes
`mctc_smtg.c` for optional Agilex cross-timestamps.
`mctc_core.h` defines the interface between the modules.

`mctc_main.c` implements the common PHC and register access.
`mctc_event.h` reads a complete event and checks STATUS.
`mctc_time.h` contains the timestamp arithmetic.
On a kernel with the [fractional timestamp patch](install.md#reading-timestamps), the same source builds with
`PTP_TIMESTAMP_FRAC` support: the kernel headers select the layout. Set `KDIR` to the build tree of such a kernel to check it here.

### Prerequisites

You need a checkout of de25-nano-debian with Task K (the kernel) built, because the check build uses `work/linux-obj` with the compiler that built the kernel.
The script uses your host compiler if it matches the compiler recorded in the kernel configuration, and de25-nano-debian's kernel container otherwise.
You need nothing beyond what de25-nano-debian's kernel build needed.

### Building

```
BASE=/path/to/de25-nano-debian kernel/build.sh
```

The build takes a few seconds and puts its outputs in `build/kernel/`:

| File | Description |
|---|---|
| `ptp_jclark_mctc.ko` | Platform module for the base kernel, with the device tree alias and module parameters |
| `ptp_jclark_mctc_core.ko` | Common clock module, loaded first |
| `jclark-mctc-dkms_<version>_all.deb` | Sources in `/usr/src/jclark-mctc-<version>/`. DKMS installs the modules in `/lib/modules/<release>/updates/dkms/` |

Before packaging, the script checks both modules against the kernel release.
It also checks the platform alias, the dependency on the core and the types
of `clock` and `ref_rate`.
The package version is in `kernel/VERSION`.

The driver sources are intended for `drivers/ptp/` in a Linux kernel tree, together with the device tree binding in `kernel/binding/`.

## Calibration program

```
calibrate/build.sh
```

This takes a second and needs only Python 3.
It writes `build/calibrate/mctc-skew`, a single file with the whole [skew calibration program](../calibrate/README.md) and the description of every board in `board/*/calibrate/`.
The file is a zip archive that Python 3 runs directly, on any architecture. Copy it to a machine with an MCTC and run it there.

To test the file that was built, run the browser workflow on it. This needs Node 22 or later and Chrome:

```
node calibrate/test_browser.mjs build/calibrate/mctc-skew --dry-run
```

The [README](../calibrate/README.md#tests) lists the other tests.
