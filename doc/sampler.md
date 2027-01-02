# Replacing the timestamp sampler

[`ts`](../fpga/src/ts.sv) owns the counter, calibration input switch,
capture, registers and output. [`ts_multiphase`](../fpga/src/ts_multiphase.sv)
owns the input registers, phase alignment and decoder. The two are
connected in [the board wiring](../board/de25-nano/ext/logic.svh). Neither instantiates
the other. A sampler may have its own clocks and placement parameters.

The board wiring also connects a separate [Agilex 5 ring oscillator](../fpga/src/altera/ts_ring_agilex5.sv)
to the core. The core asserts `cal_run` on the system clock to enable the
source and switches the selected channel to `cal_in`, its asynchronous
output. The sampler sees both real and calibration edges on the same
input. You can replace the source independently of the sampler. Update
the source list, loop timing constraint and synthesis check to match it.
For skew calibration the oscillator also clocks [a divider](../fpga/src/ts_skew_div.sv).
Its output goes to the header and the last channel's normal data input.
A replacement oscillator must meet the divider's clock and pulse width
constraints. A design without this output can leave `HAS_SKEW` clear.

## Board integrations

Both boards instantiate [ts](../fpga/src/ts.sv) and the same
[AXI register adapter](../fpga/src/ts_axi_lite_regs.sv). The
[platform](../kernel/driver/mctc_platform.c) and
[PCI](../kernel/driver/mctc_pci.c) attachments pass their mappings,
interrupts and optional operations to [one PHC driver](../kernel/driver/mctc_main.c).
The [combined guest test](../kernel/verify/README.md) exercises them together.

| Interface | [DE25-Nano](../board/de25-nano/ext/logic.svh) | [Tang Mega 138K](../board/tang-mega/dock_endpoint.sv) |
|---|---|---|
| Sampling | Six phases, both edges, 12 bins at 400 MHz | IDES14, 14 bins at 100 MHz |
| Channels | 16 general, four reference, one feedback | Eight general, two measurement, one feedback |
| Counter clock | Onboard or selectable reference | Onboard only |
| Bin tables | Automatic or manual | Manual, no input switch |
| Register access | SoC bridge and level IRQ | PCIe BAR and MSI |
| System time | Optional SMTG capture | Bracketed reads |

The [IDES14 lane](../board/tang-mega/ides14.sv) aligns two consecutive
words and subtracts its pipeline delay before reporting the tick.
Both samplers feed the same edge selection, prescaling, arbitration,
FIFO and bin lookup. The Linux core reads the counter frequency and
channel capabilities from the register interface. Nominal sampling
intervals of 208 ps and 714 ps describe the two grids. Measuring
relative delay between physical pins still requires a common stimulus.

The optional [mixed Dock image](../board/tang-mega/osides/README.md)
uses four OSIDES64, four IDES8 and three IDES14 lanes. The sampler
maps each physical interval to a 64-entry correction table and
presents events in the same 100 MHz counter domain.

## Signals at the boundary

The core and sampler share `clk_f` and the same channel numbering.
The core supplies the following two signals.

| Core output | Meaning |
|---|---|
| `sample_data[i]` | Asynchronous input after the calibration switch, wired to `sample_in[i]` |
| `cnt_f[63:0]` | Free-running tick, modulo 2⁶⁴. The edge loading t starts tick t |

The core consumes these sampler outputs on each rising edge of `clk_f`.

| Sampler output | Meaning |
|---|---|
| `hit[i]` | One resolved edge on channel i. Consecutive high cycles mean consecutive events |
| `falling[i]` | 1 for falling, 0 for rising |
| `tick[i][63:0]` | The tick containing the edge, corrected for sampler latency |
| `bin[i]` | The interval within that tick, in increasing time order from 0 to BINS − 1 |

Only `hit` matters on a cycle without an event. There is no backpressure.
Emit each resolved edge once, in order within its channel, at most one per
channel per cycle. Emit both directions regardless of enables, dividers
and FIFO space. Capture handles those decisions and accounts for misses.
Calibration counts rising hits using exactly the same tick subdivision.

The core takes one build-time `BINS` for all channels. It uses
`max(1, ceil(log₂ BINS))` bits internally. The shared table unit supports
1–128 bins and converts the FIFO head to a fraction on an EVT read.
The [register interface](interface.md) describes the calibration array
independently for each channel. A different sampler can supply its own
array name, validation and lookup behind that port.

The [board wiring](../board/de25-nano/ext/logic.svh) sets `TS_BINS` to twelve.
The sampler accepts multiples of four, using both edges of half as many clocks.
The 90-degree clock also transfers samples into the counter domain.
After four alignment stages and two window registers, the sampler compares
successive final samples and selects the tick from six or seven clocks ago.
Allow eight full periods from arbitrary state to have a complete previous and current window.
See [timestamp resolution](how-it-works.md#timestamp-resolution) for pulse spacing and ambiguous samples.

For another phase count, match `sampler_clocks` in [the PLL script](../board/de25-nano/tcl/ts_base.tcl)
and the explicit PLL ports in [connections.svh](../board/de25-nano/ext/connections.svh).
Review the clock names in the fitter constraints and the size of the placement regions.
The timing report scripts read `TS_BINS` from the wiring.
The proof and simulation configurations specify the counts they check independently.

## Trying a different sampler

1. Model the sampler in Lean first. Prove the output alignment and tick
   correction, then implement the RTL and add its [module comparison](../fpga/lean/microarchitecture.md).
   The multiphase example is [Sampler.lean](../fpga/lean/TsSpec/Micro/Sampler.lean).
   Define the minimum resolvable pulse and
   spacing, what ambiguous samples mean, and when the pipeline has filled.
   For a delay line, translate raw taps and any bubbles to ordered bins.
   A new sampler may use a different latency. Take the tick from the
   corresponding counter history and account for the boundary between ticks.
   For example, with eight phases the interval ending at phase 0 of tick 101
   has tick 100 and bin 7. This also applies at counter wrap.
2. In `board/de25-nano/ext/logic.svh`, replace `u_sampler` and set `TS_BINS` to match.
   Connect any extra clocks there. Update the source list, PLL configuration,
   placement, sampler timing constraints and post-fit checks for that hardware.
   Preserve the shared input path from the calibration switch.
3. Check the sampler against independent reference samples, including both
   polarities, tick boundaries, counter wrap and channel mapping.
   [decode_fv.sv](../fpga/formal/decode_fv.sv) does this for the multiphase
   sampler with two header groups and an internal group. Its proof compiles no core RTL.
   [Multiphase.lean](../fpga/lean/TsSpec/Multiphase.lean) shows how a sampler
   proof uses the common [captured_timestamp theorem](../fpga/lean/TsSpec/Timestamp.lean).
4. Check the integrated design at the chosen frequency, including simulation,
   a clean fit, timing, placement and calibration. Adapt the physical stimulus
   and expected sampling instants in the integration benches for a new sampler.
   A proof over resolved inputs cannot establish physical resolution.

## Reusable checks

The following checks compile without a sampler. A change confined to the
sampler leaves their logic and assumptions intact.

| Check | Scope |
|---|---|
| `event.sby` | Fast-side capture and held payload on an undivided channel, and separately a two-channel FIFO. All 1–16 bit bin widths, arbitrary data |
| `arbiter.sby` | Round-robin order and bounded waiting for a continuously pending request on the 21-channel FIFO |
| `ts10m.sby` | Event handshakes, accounting and divider with arbitrary hits, plus snapshot and switch checks |
| `cal.sby`, `pout.sby` | Calibration control and periodic output with arbitrary sampler events |
| `fpga/sim/run-bins.sh` | Register discovery, both edge directions, tick and calibrated fraction readout, table replacement and distinct histogram counts for 1, 5, 8, 12 and 128 bins |
| Lean `Path.one_round` | Capture to FIFO with arbitrary four-bin hits and enough successful grants |
| Lean `captured_timestamp` | A selected event with a free slot through arbitration, queuing and a healthy read to a representable calibrated timestamp, given reliable transfer and continued service |

For a new bin count, include it in `tb_bins.sv` and check the resource
cost and paths of the wider capture, FIFO and histogram. The control
proofs use reduced configurations. See [the verification guide](build.md#formal-verification)
for their assumptions.

A change of frequency or latency needs a separate review of physical
bounds. The calibration switch has 16 system clocks at each end of a burst
for settling and pipeline delay. The 19-bit histogram counters must hold
the maximum number of rising hits during 65,536 system clocks. The
four-bit Gray counters require fewer than 16 misses between successive
synchronised observations and a skew constraint below one fast period.
The current 2.4 ns constraint is for 400 MHz. A faster clock requires
revisiting that constraint and its post-fit check. Update `FREQ_HZ` when
changing the counter frequency. Increasing only the bin count leaves
the tick, snapshot, timestamp hub and output units unchanged.
