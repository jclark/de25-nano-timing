# Design notes

Why the design is as it is, what was found out that is not documented elsewhere, and what
is planned. [how-it-works.md](how-it-works.md) describes the design itself.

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
not the same ones. Hence the plan for a per-board calibration, below.

## How the hub's counter input was found

The SoC's timestamp hubs (SMTG) are described in Altera's HPS manual, but the input that
takes a counter from the FPGA is not in the HPS component's user guide. It is one bus for
all three hubs, a clock and 64 bits, and the HPS component offers it only when at least
one Ethernet MAC is routed to the FPGA; with none routed it is tied to zero. That is why
the base design routes the unused second MAC to the FPGA.

Other things found on the way:

- Routing a MAC to the FPGA switches on, by default, an option that offers all three MACs
  a PTP reference clock from the FPGA (`FPGA_EMAC_PTP_clk_en`). Up to de25-nano-debian 0.2
  the base switched it off as a precaution. It only offers the input: Linux's dwmac-socfpga
  selects the FPGA clock for a MAC only when its device tree node has
  `altr,f2h_ptp_ref_clk` (or the MAC is MII, GMII or SGMII; ptp0 is RGMII). From 0.3 the
  base has it on, with the input as a hook (`emac_ptp_ref_clk`); this design gives it the
  system clock and does not set the property, so ptp0 keeps its internal clock.
- A MAC routed to the FPGA wants its receive and transmit clocks running before it leaves
  reset; the design gives it the 100 MHz system clock.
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

## Planned

- **The timing board** (r0.3, one per header, the same pins on both): a 10 MHz TCXO
  (±0.1 ppm, control voltage fixed, so its offset of up to about 1 ppm is corrected in the
  servo) on pin 3, always running; an SMA 10 MHz input on pin 1, through a comparator that
  drives the pin whether or not anything is connected; a TMP117 temperature sensor beside
  the TCXO at 0x48 on the header's I2C (pins 36, 38); a PPS-out SMA on pin 6. Pins 1 and 3
  must never be outputs. The SMA 10 MHz is not to be used. Bring `wiring.md` and the pin
  comments up to date with this.
- **The TCXO as a clock reference**: pin 3 of each header to its own IOPLL (pin 1 to
  400 MHz from 10 MHz was test-compiled, timing met; pin 3 not yet). A clock whose TCXO is
  missing falls back to one made from the board's 50 MHz, or reports itself absent, so one
  core works with no board, one or two.
- **Several clocks.** Which clocks there are (the 50 MHz, each header's TCXO, ptp0), each a
  PHC; which of them the four-phase counter runs from; and how they are compared: each
  clock's PPS on an internal channel, as ptp0's is on channel 16. A TCXO-driven PHC gives
  much better holdover than the 50 MHz.
- **ptp0 from a TCXO**: through the base's `emac_ptp_ref_clk` hook, with the overlay setting
  `altr,f2h_ptp_ref_clk` on `&gmac0`. At 400 MHz the kernel's rate for ptp0 is unchanged.
  Open: what ptp0 does if its clock stops while Linux runs (it stops too); whether the SPL
  or U-Boot select the FPGA clock before Linux does.
- **The TMP117s**: device tree nodes on both I2C buses, whether the base's kernel has the
  driver, and what the temperature is used for (logging, or correcting the TCXO).
- **JP2 pin 6**: the board has a PPS-out SMA there; decide which clock's PPS it carries.
- **Testing what is untested**: channels 1 to 15, the internal channel 16 and the three
  added serial ports. The board's SMAs and receiver sockets make this easy.

- **Calibration.** Four values per channel (the three quarter positions and the channel's
  offset), used as a table: corrected time = 4 × count + table[channel][quarter]. Measured
  on the board and given to the driver through sysfs at boot, not compiled in, since they
  change with every compile and from board to board. The quarter widths can be measured by
  code density: a PPS unrelated to the 400 MHz clock lands in each quarter in proportion to
  its width, so a few thousand edges give the widths. The channel offsets need one signal
  on several channels.
- **A check in the build**: run the sampling-instant analysis after each compile and report
  channels over a limit.
- **A register for the fixed delay** (17 units), so that the driver reads it and does not
  carry a constant that must match the design.
- **Frequency dividers**: a counter in front of a channel's edge detector, so that every
  Nth edge of a 10 MHz signal is timestamped. chrony can then use such a channel as a
  `local` reference beside GNSS on another.
- **The hub's delay** between its two captures: measure it.
- **A TDC on a few channels**: a delay line (such as a carry chain) for a step well under
  the 625 ps of four-phase capture, on a couple of pins only. It needs its own calibration
  (code density, as for the quarter widths). Getting the precision to user space means
  extending the PTP core's extts interface: the third field of `struct ptp_clock_time`
  (`reserved`, after `sec` and `nsec`) carrying a 32-bit unsigned binary fraction of a
  nanosecond, with an extts request flag to turn it on. The kernel's internal event, which
  carries whole nanoseconds, needs extending too, and chrony and linuxptp need to read the
  fraction. Four-phase capture needs this already: its 625 ps steps reach user space
  rounded to whole nanoseconds. The uapi header already says the field "is included for
  sub-nanosecond resolution, should the demand for this ever appear"; it came with Richard
  Cochran's first PHC series (2010), and in 2011 he wrote that people from test and
  measurement had asked him for sub-nanosecond time from the kernel. A later discussion of
  using it for extts is remembered but not yet found.
- **A specified register interface**: one that any FPGA design can implement, so that the
  same driver serves them all. It is specified in its own document, not only in the header
  of `tic.sv`. The hardware describes itself, so nothing is a constant in the driver: an
  identifier and version, then the number of channels, the counter rate, the step (four-phase
  or TDC), the fixed delay, and which optional parts are there. The parts that depend on one
  SoC, such as the cross-timestamp through the Agilex 5 timestamp hubs, are kept separate
  from the core interface, and so is the device tree binding. This would also make the
  driver fit to be upstreamed.
- **FPGA design suited to AI**: ways of working that suit an AI doing the design better
  than driving tools made for people (a GUI, long reports to read, a compile of many
  minutes as the only check). What helps: checks a machine can run and judge on its own;
  fast feedback before a compile; facts in a form a program can read, not prose;
  properties stated once and proved, not tested case by case. Leads, to be tried:
  - Lean, where a proof is worth more than a test bench: the register interface's
    specification, written so that properties of it can be stated and proved; the
    arithmetic from counts to time (rates, fixed-point scaling, the sub-nanosecond
    fraction); properties of `tic.sv`, such as the event queue never losing or
    reordering an event.
  - Formal checks of the SystemVerilog as it stands (assertions, an open-source checker
    such as SymbiYosys), without changing language.
  - Quartus driven only by scripts, with what it finds (timing, placement, sampling
    instants) written out as data for a program to check, as `window6.sh` began to.
  - For the logic, Sparkle (github.com/Verilean/sparkle): an HDL embedded in Lean 4,
    after Clash, which simulates and generates SystemVerilog from the same code the
    proofs are about, and has a clock-domain-crossing library. It would suit the queue,
    the registers and the crossings to the system clock, not what depends on Quartus: the
    sampler clocks, the PLLs, the placement regions. It is young (0.1).
- **The name.** "Time interval counter" undersells it: it is a clock with many
  timestamping inputs and a hardware cross-timestamp, and with the TCXOs several clocks.
  The new name is `de25-nano-timing`, matching the timing board; the repository has it.
  Still to rename: the core (`NAME` in `fpga/core.conf`, so `de25-fpga select timing`),
  its package and the module package, and the pages. The driver's names (`ptp_de25_tic`,
  `jclark,de25-nano-tic`, the PHC's name) wait for the register interface, since a driver
  for any design that implements it should be named after the interface, not this board.
  Inside the design "tic" stays the name of the timestamping unit. The register map, the
  binding and the driver's name are free to change until a first release.
- **Making the repository public**: before that, check every file and the whole history
  for private details.
