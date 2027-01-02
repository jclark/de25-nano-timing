# Design notes

This page explains why the design is the way it is, and records hardware findings that are not documented elsewhere.
[how-it-works.md](how-it-works.md) describes the design itself.

## Multiphase capture

Without interpolation, the timestamp resolution is the 400 MHz clock period, 2.5 ns.
The first design used four phases for 625 ps resolution. The current design uses twelve for about 208 ps.
The main difficulty is keeping the sampling instants equally spaced. Both the input and the clock take different routes to each flip-flop.

To compare four-phase variants, we used the centre of each sampler's setup and hold window for a rising edge at the pin, taken from Quartus's timing model (`board/de25-nano/test-fourphase/window6.sh`):

| Variant | Approach | Spread of the four instants in a channel (slow corner) |
|---|---|---|
| Baseline | Four PLL phases, samplers in a two-LAB region | Up to about 300 ps; the 0-degree sampler was late on every channel |
| L | LUT buffer in front of each sampler | No improvement |
| S | Flip-flop direct data input | Quartus 26.3 fitter crashed |
| R | Four dedicated sampler clocks with nothing else on them | 0-degree lateness gone; still up to 310 ps |
| D | Two dedicated sampler clocks, both edges of each | Best result: 44 to 175 ps on the four test channels |

The experiments established four things:

- The 0-degree sampler was late in the baseline because that clock also drove several hundred other registers.
  Giving the samplers dedicated clocks eliminated that skew.
- A LAB (logic array block) accepts at most two clock signals, and rising and falling edges of one clock count as two.
  Even four samplers on a channel therefore cannot sit in one LAB, so the input signal must branch to at least two LABs.
- With variant D, the clock reaches all samplers within about 60 ps.
  The remaining skew comes from the router's choice of paths into and inside each LAB.
  Placement alone bottoms out at roughly 100 to 175 ps. A skew constraint on the routes does better: see [Matching the sampler routes](#matching-the-sampler-routes).
- The fast and slow corners of the timing model differ by about a factor of two, so a static correction derived from the timing model would still leave tens of picoseconds of error.

The design extends variant D to twelve phases: both edges of six sampler clocks.
Each header's samplers are in a reserved region of six LABs, two columns by three rows, near where that header's pins enter the fabric.
A LAB takes at most 20 of these registers, ten channels on both edges of one clock, so a header's eight PPS inputs and two 10 MHz inputs fill the region.
The internal MAC PPS channel is a group of its own without a region. Its bins are uneven.

Which channels end up worst changes with each compile's routing.
That is why [bin calibration](how-it-works.md#bin-calibration) measures bin widths on the board.
A swap of two interior sampling instants leaves the count of samples at the old level unchanged.
The last sample is special because it decides whether an edge occurred. Phase zero also anchors the delay in `build-info.json`.
The build checks those two endpoints before sorting the interior instants to estimate the bins.

The calibration switch must feed all samplers through one common output. If the fitter made a separate switch for each sample, the paths of the oscillator and of the signal could have different skews.
The oscillator loop consists of a gated inverter and 62 delay cells, long enough to aim for several sampling periods per half cycle. The system clock limits how long it runs, independently of PLL lock.
The timing constraints cut the loop at the gate. The build checks that synthesis retained every cell and introduced no other loop.

### Matching the sampler routes

The inputs are asynchronous, so the design marks the paths to the samplers as false paths.
That removes a deadline that means nothing, but it also leaves the router no reason to make an input's routes to its samplers alike.

`set_max_skew` from an input pin to that input's samplers gives it one. Quartus 26.3 applies it to false paths too, and the router acts on it.
In a small test design with four phases in two LABs, a 100 ps target narrowed the modelled bins from 325–908 ps to 508–705 ps at the same fitter seed.
The design uses it, in `ts.sdc`.

- Quartus never reports the target as met. Its skew figure stays around 2 ns or more even when the modelled sampling instants agree closely.
  Left in force for the timing analyser, the constraint fails the build. Apply it only in `quartus_fit`, and judge the result by the sampling instants from `window6.sh`.
- With the routes matched, more phases are worth having. In the same test design, the RMS error of a calibrated timestamp came close to that of equal bins with 6, 8, 10 and 12 phases:

| Phases | Sampler clocks at 400 MHz | LABs per header | Worst channel, RMS error | Equal bins |
|---|---|---|---|---|
| 4 | 2 | 2 | 185 ps | 180 ps |
| 6 | 3 | 3 | 124 ps | 120 ps |
| 8 | 4 | 4 | 97 ps | 90 ps |
| 10 | 5 | 6 | 81 ps | 72 ps |
| 12 | 6 | 6 | 69 ps | 60 ps |

These figures come from the timing model, which leaves out clock jitter and differences between individual flip-flops.
Every sampler clock runs at 400 MHz with both edges in use. An IOPLL has seven outputs, so with one for the counter, twelve phases is the most a single PLL can supply.

### Moving the samples to the counter clock

All the samples of one period must reach the counter clock together.
The timing analysis allows about 0.9 ns for the mismatch between two outputs of the PLL, and the hop itself needs about 0.65 ns, even between neighbouring LABs.
With only the two edges of the counter clock to choose from, the last sample of a period had 1.56 ns. Some fits met that and others missed it by a few picoseconds, after changes in unrelated parts of the design as well as with other seeds.
Better placement cannot help, because the clocks take most of the time.

The design therefore also uses a clock at 90 degrees, which gives an edge every quarter period.
With twelve phases the PLL has no output to spare, so this is the sampler clock at 90 degrees, the one exception to the rule that sampler clocks drive only samplers. The extra registers on it have not made its bins stand out in the timing model.
The first transfer takes each sample to the last quarter edge within one period of sampling it.
In the following period, phases 0–3 transfer at 0 degrees, 4–6 at 90, 7–9 at 180 and 10–11 at 270.
Each later transfer takes three quarters of a period until it reaches the counter clock’s rising edge. Any remaining stages use whole periods.
No hop between two clocks is shorter than 1.875 ns. The samples arrive four periods after the period began, which the tick correction takes into account.

The fitter is also asked for 100 ps more setup margin at 400 MHz than the timing analyser needs. It stops working on a path that meets its target, so without this a passing build can have no margin.

### Temperature sensitivity of bin centres

On the four-phase design, across FPGA die temperatures of about 35–45 °C, the median peak-to-peak
change of a bin centre was about 2 ps. The largest was 6 ps. These figures
compare averages of 16 bursts to reduce the scatter of individual measurements.
The observed change was small compared with the nominal 625 ps bin width of that design.
This is why the driver calibrates once at load and leaves any further bin
calibration to the user.

The measurements cover a limited temperature range. They give no bound on
drift from a cold start outside that range or on the skew between inputs.
The oscillator bypasses the route from the pin to the input switch.

## Timestamp hub's fabric counter input

The SoC's timestamp hubs (SMTG) are described in Altera's HPS manual, but the fabric counter input is not documented in the HPS component user guide.
It is a single bus shared by all three hubs, carrying a clock and a 64-bit counter value.
The HPS component exposes this bus only when at least one Ethernet MAC is routed to the FPGA; with none routed, the input is tied to zero.
That is why the base design routes the unused second MAC (`EMAC1`) to the FPGA.

Other details found during bring-up:

- Routing a MAC to the FPGA enables an option (`FPGA_EMAC_PTP_clk_en`) by default that exposes an FPGA PTP reference clock input to all three MACs.
  Up to de25-nano-debian 0.2, the base design switched this off as a precaution.
  The option only exposes the input; a single bit shared by all three MACs (`ptp_clk_sel` in `TSN_GLOBAL`, cleared only by a cold reset, which an ordinary reboot is on the DE25-Nano) selects it, and a patched `dwmac-socfpga` sets that bit when a MAC's device tree node includes `altr,f2h_ptp_ref_clk`.
  The base design drives that input and requests it only when `emac0-clock` names a header pin that passes its boot check; the `timing` core does neither.
- A MAC routed to the FPGA requires its receive and transmit clocks to be running before leaving reset; the base design supplies the 100 MHz system clock.
- The hub is read over that MAC's MDIO bus at port `0x15` using clause 22: four 16-bit registers for each captured 64-bit value.
- Mainline Linux already uses `EMAC0`'s hub for its PHC (`dwmac-socfpga.c`), reading only the system counter capture.

Two things have not been measured yet: the hub's fixed delay between its two captures, and the highest clock rate its fabric input accepts (400 MHz works).

## Header pins as 10 MHz PLL references

Of the 72 signal pins on the two headers, four were identified as potential PLL reference inputs: pins 1 and 3 of each header.
A standalone test compile (`board/de25-nano/test-refclk/`) drove a 10 MHz reference into pin 1 of each header and generated 400 MHz from it with timing met.
Pins 3 were not tested in that standalone compile.

In the full design built on de25-nano-debian, all four pins are used as the 10 MHz inputs, routed to the counter PLL through a fabric clock multiplexer rather than directly (pin 3 has no direct path to any PLL, and JP1 pin 1 reaches only the base design's system PLL).

## PLL sites for fabric references

Both the counter PLL and the base design's PLL for `EMAC0`'s PHC take their reference from a fabric clock multiplexer rather than a dedicated clock pin.
On the A5EB013B, a PLL fed from the fabric locks only when placed in an HVIO block on the left or right edge of the die.
The chip has five HVIO fabric-feeding PLL sites:

| Site | Banks | Fabric reference |
|---|---|---|
| `IOPLL_X1_Y3` | left edge | Works (used by the counter PLL) |
| `IOPLL_X121_Y6` | 6E/6F, right edge | Used by the base HDMI PLL (from a clock pin) |
| `IOPLL_X121_Y31` | 6G/6H, right edge | Works (used by the base's PLL for `EMAC0`'s PHC) |
| `IOPLL_X106_Y53` | 6C/6D, top middle | Used by the base system PLL (from a clock pin) |
| `IOPLL_X106_Y2` | 6A/6B, bottom middle | Never locks |

The timing analyser's routed paths (`report_path -show_routing`) explain why.
A fabric signal enters the I/O periphery only at the left and right edges of the die.
An edge-block PLL receives its reference right there.
For a PLL in a middle block, Quartus routes the reference from the right edge across another block's I/O wiring into the middle block (a hop to which the timing model assigns zero delay), and the PLL never locks: not on a header pin, not on the onboard clock, not when released from reset immediately, and not when tried minutes after configuration.
Quartus 26.3 emits no error or warning for this placement.

Both fabric-fed PLLs are therefore pinned to edge sites (`board/de25-nano/assignments.qsf`, and in the base design), and `board/de25-nano/check.py` fails any build that places them elsewhere.
A middle-block PLL should still work from a clock pin in its own bank, though this has not been tested.

## Periodic output

Periodic outputs on other PTP hardware clocks fall into three designs, and the choice determines whether the output can drift from the clock:

1. Hardware clock time with hardware comparators (`stmmac`, `ptp_ocp`, `igc` frequency mode): start, period and width registers compare directly against the hardware clock time.
   This is not possible on the MCTC because the PTP clock time is kept in software in the driver.
2. A separate generator alongside the clock (`am65-cpts`): the first edge matches the clock, and after that each edge is spaced by a cycle count using a separate copy of the clock's frequency correction.
   Because the two corrections are rounded separately and written at different times (and in `am65-cpts` not all generators are corrected), the output and the clock are effectively two clocks that can drift apart permanently.
3. Per-edge target comparison armed by the driver (`igb`, `igc`, `mlx5`, and `fec` with a one-deep buffer): each edge fires when the clock reaches a specific target, so the output cannot drift from the clock.
   `mlx5`'s free-running mode matches the MCTC's situation, where clock time lives in software and the driver converts each edge time into a counter value.

The MCTC uses the third design, with two additions over `mlx5`.
First, any rate or time adjustment cancels and re-arms the pending edge (`mlx5` leaves it as armed, so an edge armed one second ahead is off by the full rate change times one second, or 10 us for a 10 ppm servo step).
Second, the output is driven from the same counter that timestamps the inputs, so a jumper from the output to any input measures the agreement between the output and the clock directly rather than assuming it.

The output has an interrupt of its own (`PEROUT`'s `IE` and `PEND`), at which the driver arms the next edge.
An earlier design fed the output into an internal timestamp channel and used that channel's event as the interrupt, because the FIFO was the interrupt's only source.
The driver never used the timestamp: it had computed the target, so it already knew the edge's time.
The channel cost a FIFO entry and an interrupt for every pulse (the FIFO holds 64, shared with the inputs, and the output can make 1000 pulses a second), and what it gave programs was the target plus the delay from the output register to the channel's samplers, which is not the delay to the pin.
`PEND` is separate from `FIRED` because `FIRED` is cleared only by arming again: a level interrupt on `FIRED` would stay high whenever the driver does not arm again (an edge skipped, or the output being turned off).
A write that clears `PEND` changes nothing else in `PEROUT`, so the interrupt handler can clear it without knowing whether the output has been armed again meanwhile.
Channel 20 is a different case and stays: it timestamps the periodic output of `EMAC0`'s PHC on the MCTC's counter, which ties the two clocks together in hardware.

A countdown timer (load a count, fire at zero) was rejected even for a single edge, because it starts when the bus write arrives and turns bus latency into edge error.
Comparing against a target counter value avoids bus latency completely.
The falling edge also uses a target (`target + width`), copied in the counter domain as the pulse starts, so the pulse cannot get stuck high and the driver does not have to wait for it to end.

A free-running generator with a fractional period updated on every `adjfine` would allow rates well above 1 kHz without driver intervention, but nothing requires those rates yet and it behaves like the `am65-cpts` design unless every update is exact and atomic.
A one-deep target buffer (like `fec`) would allow shorter periods with the same drift-free design while giving the driver a full period of slack.

Because the hardware knows nothing about period, phase or pulse width in nanoseconds, supporting standard Linux options such as duty cycle and phase requires no extra FPGA logic.

### 10 MHz output

A 10 MHz output that follows the PTP clock, including its frequency adjustments, would need an external clean-up PLL to be useful as a reference.
The FPGA could generate the right average frequency by placing each edge on the counter tick nearest the clock's time, but the ticks are 2.5 ns apart, so each edge would be up to 1.25 ns early or late.
At small frequency corrections this error repeats only a few times a second, which is too slow for a clean-up PLL to filter unless the FPGA also varies its rounding to turn the error into fast noise.

Shifting the phase of an FPGA PLL would give steps of about 39 ps, but no usable way to do it was found.
Quartus 26.3 finds no route from the fabric to the PLL's phase-shift controls at any of the four sites tried.
Altera's documented procedure for changing the PLL's settings registers ends with a reset, which undoes the shift.

## Naming

Calling the block a "time interval counter" would undersell it, even though it can be used as one.
It is a clock with many timestamping inputs, a periodic output, a hardware cross-timestamp and selectable frequency references, hence "multi-channel timestamping clock" (MCTC).
The repository is `de25-nano-timing` and the FPGA core is `timing` (`de25-fpga select timing`, package `de25-nano-core-timing`).
Inside the FPGA design, the timestamping module is named `ts` rather than `timing`, because "timing" in Quartus refers to static timing analysis.

The Linux names follow the register interface so that other boards can use the same driver.
The platform module is `ptp_jclark_mctc`, the compatible string is `jclark,mctc`, the PHC name is `jclark MCTC` and the Debian package is `jclark-mctc-dkms`.
[Interface 0.1](interface.md) uses `MCT1` in the ID register so that drivers for the earlier `MCTC` prototype reject the new tick units.
The register map, device tree binding and names may still change before a first release.

## Verification workflow

Three tools verify the RTL and its specifications without running Quartus:

- Lean 4 (design-time only, no external packages) checks system-independent specifications, fixed-point counts-to-time arithmetic and unbounded protocol proofs.
  It is not a build dependency of the core image or kernel module.
- SymbiYosys with `yosys-slang` and Bitwuzla runs formal proofs directly on the production SystemVerilog: unbounded k-induction for safety and clock-domain toggle handshakes, multi-clock bounded model checking for asynchronous crossings and mid-run resets, and `cover` checks to catch vacuous assumptions.
- Verilator provides strict `-Wall` linting and full-scale randomized multi-phase simulation with picosecond timing.

Sparkle (a Lean 4 HDL framework, v0.2.x) was also evaluated.
It can prove and emit self-contained single-clock submodules with kernel-checked Source-to-IR theorems (`#ved_*`) and emission checks (`#verify_emit`), and Yosys `equiv_induct` can prove hand-written SystemVerilog equivalent to it.
It was not adopted because it synthesizes single-clock modules only (its CDC layer is a multi-threaded simulator rather than synthesizable hardware CDC), its SystemVerilog parser does not handle general hand-written SystemVerilog, it emits fixed-width modules with generated internal names that do not suit `.sdc` timing constraints, and its multi-output and memory proof features are still experimental.
Plain Lean 4 alongside SymbiYosys gives most of the assurance with far less toolchain coupling.
