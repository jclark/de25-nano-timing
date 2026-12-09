# Design notes

Why the design is as it is, and what was found out that is not documented elsewhere.
[how-it-works.md](how-it-works.md) describes the design itself, [PLAN.md](PLAN.md) what is
to be done.

## Four-phase capture

Without interpolation the step is the clock period, 2.5 ns at 400 MHz. Sampling each input
at four phases of the clock gives a quarter of that. The work was in making the four
sampling instants equally spaced: an input reaches four flip-flops by four routes, and each
flip-flop gets its clock by its own route.

The measure used: for each sampler, the centre of its setup and hold window for a rising
edge at the pin, from the timing model (`fpga/test-fourphase/window6.sh`).

| Variant | What | Spread of the four instants in a channel (slow corner) |
|---|---|---|
| Four PLL phases, samplers in a two-LAB region | the first attempt | up to about 300 ps; the 0-degree sampler late on every channel |
| L | a LUT buffer in front of each sampler | no better |
| S | the flip-flop's direct data input | Quartus 26.3's fitter crashed |
| R | four sampler clocks with nothing else on them | the 0-degree lateness gone; still up to 310 ps |
| D | two sampler clocks, both edges of each | best: 44 to 175 ps on the four test channels |

What was learnt:

- The 0-degree sampler was late because that clock also drove several hundred other
  registers. Sampler clocks with nothing else on them removed that.
- A LAB (a group of logic cells) takes two clock signals at most, and both edges of one
  clock count as two. So a channel's four samplers cannot be in one LAB, and the input must
  branch to two.
- With variant D the clock reaches all samplers within about 60 ps. What is left is the
  router's choice of route into each LAB and inside it, which Quartus gives no control
  over. Placement alone stops at about ±100 to 175 ps.
- The fast and slow corners of the timing model differ by about a factor of two, so a
  correction taken from the model would still leave tens of picoseconds.

The design uses variant D, with each header's samplers in a reserved region of two LABs
where that header's inputs enter the fabric.

Which channels come out worst is decided anew by each compile's routing: in three
compiles of the same source, one, three and four channels had a spread over 250 ps, and
not the same ones. Hence the plan for a per-board calibration (PLAN.md).

## How the hub's counter input was found

The SoC's timestamp hubs (SMTG) are described in Altera's HPS manual, but the input that
takes a counter from the FPGA is not in the HPS component's user guide. It is one bus for
all three hubs, a clock and 64 bits, and the HPS component offers it only when at least
one Ethernet MAC is routed to the FPGA; with none routed it is tied to zero. That is why
the base design routes the unused second MAC to the FPGA.

Other things found on the way:

- Routing a MAC to the FPGA switches on, by default, an option that offers all three MACs
  a PTP reference clock from the FPGA (`FPGA_EMAC_PTP_clk_en`). Up to de25-nano-debian 0.2
  the base switched it off as a precaution. It only offers the input; one bit for all three
  MACs (`ptp_clk_sel` in TSN_GLOBAL, cleared only by a cold reset, which an ordinary reboot
  is on the DE25-Nano) selects it, set by a
  fixed dwmac-socfpga when a MAC's device tree node has `altr,f2h_ptp_ref_clk`. The base
  drives the input itself and asks for it only when its eth0 clock setting names a header
  pin that passes its check at boot; this design does neither.
- A MAC routed to the FPGA wants its receive and transmit clocks running before it leaves
  reset; the base gives it the 100 MHz system clock.
- The hub is read over that MAC's own MDIO, at port 0x15, clause 22: four 16-bit registers
  for each captured value.
- The Linux kernel already uses the first MAC's hub for that MAC's own PHC
  (`dwmac-socfpga.c`), reading only the system counter capture.

Not established: the hub's fixed delay between its two captures, and the highest clock
rate its input accepts (400 MHz works).

## Header pins that can feed a PLL

Of the 72 signal pins on the two headers, four are PLL reference inputs: pins 1 and 3 of
each header. A test compile (`fpga/test-refclk/`) put a 10 MHz reference on pin 1 of each
header and made 400 MHz from it, with timing met. So an external 10 MHz oscillator could
clock the counter directly. Pins 3 were not compiled. The layout keeps all four free.

## Which PLLs a reference from the fabric can feed

The counter's PLL, and the base's PLL for eth0's clock, take their reference from a clock mux
in the fabric, not from a clock pin. Such a PLL works only in an HVIO block on the edge of the
die. The A5EB013B has five HVIO fabric-feeding PLL sites:

| Site | Banks | Reference from the fabric |
|---|---|---|
| `IOPLL_X1_Y3` | left edge | works (the counter's PLL) |
| `IOPLL_X121_Y6` | 6E/6F, right edge | (the base's HDMI PLL, from a clock pin) |
| `IOPLL_X121_Y31` | 6G/6H, right edge | works (the base's eth0 PLL) |
| `IOPLL_X106_Y53` | 6C/6D, top middle | (the base's system PLL, from a clock pin) |
| `IOPLL_X106_Y2` | 6A/6B, bottom middle | never locks |

The timing analyser's routed paths (`report_path -show_routing`) show why. A signal from the
fabric enters the I/O periphery only at the die's left and right edges. A PLL in an edge block
gets its reference there, beside it. For a PLL in a middle block, Quartus carries the reference
from the right edge along another block's I/O wiring into the middle block (a hop the timing
model gives no delay), and the PLL never locks: not on a header pin, not on the board's clock,
not when asked minutes after configuration, not when released from reset from the start.
Quartus 26.3 gives no error or warning for that placement. So both PLLs are pinned to edge
sites (`fpga/assignments.qsf`, and in the base), and `fpga/check.py` fails a build whose PLLs
are anywhere else. A middle block's PLL should still work from a clock pin of its own block
(not tried).

## The timing board

r0.3, one per header, the same pins on both:

- a 10 MHz TCXO on pin 3, always running: ±0.1 ppm, with its control voltage fixed, so its
  offset of up to about 1 ppm is corrected in the servo;
- an SMA 10 MHz input on pin 1, through a comparator that drives the pin whether or not
  anything is connected;
- a TMP117 temperature sensor beside the TCXO, at 0x48 on the header's I2C (pins 36, 38);
- a PPS-out SMA on pin 6.

Pins 1 and 3 must never be outputs. A TCXO-driven PHC gives much better holdover than the
board's 50 MHz.

## The periodic output

Other clocks' periodic outputs are of three kinds, and the kind decides whether the output
can drift from the clock.

- **The clock's time is in hardware, and so is the output** (stmmac, ptp_ocp, igc's
  frequency mode): start, period and width registers compared against the hardware's own
  time. Not possible here: the MCTC's time is in the driver.
- **A generator beside the clock** (am65-cpts): the first edge is compared against the
  clock; after that each edge is the one before plus a length in clock cycles, and the
  generator has its own copy of the clock's frequency correction, written separately. The
  two corrections are rounded apart and written at different moments, and in that driver
  only some generators are corrected at all, so the output and the clock are two clocks
  that are meant to agree. A slip stays for ever.
- **Each edge compared against the clock, and armed by the driver** (igb, igc, mlx5; fec
  with a compare register buffered one deep). The output cannot drift, since each edge is
  the clock reaching a stated time. mlx5's free-running mode is the MCTC's case: the time
  is in software, so the driver turns each edge's time into a counter value.

The MCTC is of the third kind, with two things mlx5 does not do. A change of rate or time
arms the pending edge again (mlx5 leaves it: an edge armed a second ahead is off by the
whole change in rate times that second, 10 us for a servo pulling in 10 ppm). And the
output's own channel timestamps every edge against the same counter as the inputs, so the
output's agreement with the clock can be read, not assumed.

A countdown (load a number, fire at zero) was not used even for one edge: it starts when
the write arrives, so the bus's delay becomes the edge's error. A target is a counter
value and has no such error. The pulse's end is also a target (target + width), copied at
the rise, so it cannot be lost and the driver need not wait for it.

A free-running generator with a fractional period, updated at each `adjfine`, would give
rates far above 1 kHz without the driver's attention; nothing needs them yet, and it is
the am65-cpts kind unless every update is exact and atomic. A target buffered one deep (as
fec's) would give shorter periods the same way as now, with a period of slack for the driver.

The hardware knows nothing of the period: that, the phase and the width in time are the
driver's. So the standard request's options (duty cycle, phase) cost no logic.

## The name

"Time interval counter" undersells it, though it can be used as one: it is a clock with many
timestamping inputs and a hardware cross-timestamp, fed from selectable frequency
references. That clock is the multi-channel timestamping clock, MCTC. The repository is
`de25-nano-timing`, matching the timing board, and the core is `timing` (`de25-fpga select
timing`, package `de25-nano-core-timing`). Inside the design the timestamping unit is the
timestamper, `ts` (not `timing`, which in Quartus means timing analysis).

The driver and everything Linux sees are named after the MCTC, not this board, since a
driver for any design that implements the register interface should not carry this
board's name: the driver `ptp_jclark_mctc`, its compatible `jclark,mctc`, the PHC's name
"jclark MCTC", the module package `jclark-mctc-modules`, and the ID register ("MCTC"). The
register map, the binding and the names are free to change until a first release (see
[plan/register-interface.md](plan/register-interface.md)).

## Verification workflow

For verifying SystemVerilog and its specifications without running Quartus, three tools
split the work cleanly:

- **Plain Lean 4** (design-time dependency only, zero external packages): system-independent
  specifications, fixed-point counts-to-time and calibration arithmetic, and unbounded
  queue/protocol proofs. Not a build dependency of the core image or kernel module.
- **SymbiYosys + `yosys-slang` + Bitwuzla**: formal proofs directly on the production
  SystemVerilog (unbounded induction for safety and CDC toggle-handshake ring stability,
  multiclock BMC for async crossings and mid-run resets, and mandatory `cover` checks to
  prevent vacuous assumptions).
- **Verilator**: strict `-Wall` linting and full-scale randomized multi-phase simulation
  (including picosecond timing and vendor bridge IP).

**Sparkle** (Lean 4 HDL, v0.2.x) was evaluated: it can prove and emit self-contained
single-clock submodules with kernel-checked Source → IR theorems (`#ved_*`) and emission
checks (`#verify_emit`), and Yosys `equiv_induct` can prove hand-written SystemVerilog
equivalent to it. It was not adopted as a dependency because it synthesises single-clock
modules only (its CDC layer is a multi-threaded simulator, not synthesizable hardware
CDC), its built-in SV parser does not accept general hand-written SystemVerilog, it emits
fixed-width modules with generated internal names that do not suit `.sdc` constraints,
and its multi-output/memory proof entries are still experimental. Plain Lean 4 plus
SymbiYosys gives most of the assurance with far less toolchain coupling.
