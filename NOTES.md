# Notes

What was measured, tried and found out while this was developed, and what is planned. The
other pages describe the design as it is; this one is the background. Measurements "on a
board" were made with earlier builds of the same design, before it was moved onto
de25-nano-debian v0.2, unless they say otherwise.

## Versions

| | What it added |
|---|---|
| v1 | The counter at 400 MHz, 4 channels, a FIFO, registers read by polling |
| v3 | The counter fed to the SoC's timestamp hubs, for a hardware cross-timestamp |
| v4 | The interrupt |
| v5 | 17 channels, the present register map, fake grounds, three soft UARTs |
| v6 | Four-phase capture (625 ps units) and the present header layout |
| now | v6's design on de25-nano-debian v0.2's hooks, compiled with Quartus 26.3 |

## Measurements on a board

### The counter against a GNSS-disciplined PHC (v1)

A GNSS PPS on one channel and the Ethernet PHC's PPS output on another, with SatPulse
disciplining the PHC to the same GNSS receiver, for 599 seconds:

| | |
|---|---|
| Seconds compared | 599 of 599, no missed edges |
| TIC difference plus SatPulse's own offset | constant, +7.17 ns, the same in both halves of the run |
| Residual about it | sd 1.78 ns |
| Correlation of the second-to-second changes | +0.976 |

So the TIC and the PHC's own timestamps saw the same thing second by second. The residual
is what the two step sizes predict: the TIC's 2.5 ns then, and 5 ns in the PHC (in fine
update mode the stmmac driver advances the PHC by two clock periods at a time).

The constant is the Ethernet MAC's output and input latency plus the difference of the
routes inside the FPGA. A jumper from the PHC's PPS output back to its input read 15 to
17 ns, so about 7 ns is inside the MAC and its connections and the rest is pins and jumper.

The board's 50 MHz oscillator ran 3 to 4.5 ppm slow against GNSS, drifting slowly.

### The timestamp hub (v3)

- 120 captures over 10 minutes: system counter minus TIC counter was the same number
  every time. The two counters run from one oscillator, so a TIC timestamp is a system
  counter value minus a constant fixed at each boot.
- Every capture of the TIC counter lay between counter snapshots taken just before and
  just after the trigger.
- Reading the two clocks in software instead leaves a bracket of 200 to 250 µs: that is
  what the hardware capture removes.

### The driver (v5 and v6)

- `PTP_SYS_OFFSET_PRECISE`: 500 calls with no error, 0.39 ms a call (the MDIO reads at
  1.6 MHz); 25,000 calls with external timestamps enabled on a channel at the same time,
  no error.
- chrony with `refclock PHC ...:extpps` on a GNSS PPS: selected after about a minute,
  standard deviation 6 ns.
- A GNSS PPS on channel 0, v6: successive edges 1,599,995,336 units apart, so the
  oscillator was 2.9 ppm slow.

### On de25-nano-debian v0.2 (cores 0.1 and 0.2, Quartus 26.3)

- The core loads on the base's HPS image; selecting it needed no reflash.
- `PTP_SYS_OFFSET_PRECISE`: 12 calls, no error, each within 0.1 to 0.8 µs of a bracketed
  software read taken just after, which is that read's own noise.
- The clock ran in a straight line against the system clock, within ±0.45 µs by software
  reads over 21 s.
- chrony with the TIC selected: the TIC's PPS, the same PPS without the hardware
  cross-timestamp, and SatPulse's measurement of that PPS through the Ethernet PHC agreed
  within about 100 ns.
- A lesson about chrony: with a LAN NTP server also selectable and nothing preferred,
  chrony combined the server with the TIC and held the system clock 35 µs from the PPS.
  Making the server `noselect` cured that, but left chrony waiting two minutes for an
  internet server before it would use the pulses. `prefer` on the TIC's source, or locking
  it to a time-of-day source, avoids both ([install.md](install.md)).

### Extra edges on a PPS line

Seen while testing, and worth knowing about when wiring:

- With the first wiring, bursts of extra rising edges at multiples of 20 ms (the mains
  period), on a floating board whose GNSS antenna network was shared with earthed
  equipment. Both the TIC and the Ethernet PHC saw them, so they were on the wire.
- With the PPS beside a ground pin (the present layout) the bursts went. What remained:
  now and then one extra edge 100 ms after the PPS, at the falling edge of the receiver's
  100 ms pulse. chrony rejects it.

## Four-phase capture: what was tried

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

### The builds so far

From the timing model, slow corner at 0 °C. "Spread" is the spread of the four sampling
instants within a channel: 0 would be four equal quarters.

| Build | Most channels | Channels out of line | TIC clock setup slack |
|---|---|---|---|
| Quartus 26.1.1 (v6) | 66 to 211 ps | 9: 348 ps | +0.133 ns |
| Quartus 26.3, core 0.1 | 56 to 173 ps | 2: 316, 11: 371, 15: 301 ps | +0.016 ns |
| Quartus 26.3, core 0.2 | 40 to 161 ps | 2: 299, 6: 265, 7: 339, 9: 388 ps | +0.150 ns |

- The source is the same in all three: which channels come out worst, and how many, is
  decided anew by each compile's routing.
- At the fast corner the spreads are about half.
- Offset of each channel from channel 0, core 0.2: −679 to +33 ps. Mostly the routes from
  the pins to the samplers, 3.1 to 3.9 ns.
- All 64 header samplers are in their reserved regions in each build. Channel 16, which
  comes from inside the SoC, is not in this analysis.

## How the hub's counter input was found

The SoC's timestamp hubs (SMTG) are described in Altera's HPS manual, but the input that
takes a counter from the FPGA is not in the HPS component's user guide. It is one bus for
all three hubs, a clock and 64 bits, and the HPS component offers it only when at least
one Ethernet MAC is routed to the FPGA; with none routed it is tied to zero. That is why
the base design routes the unused second MAC to the FPGA.

Other things found on the way:

- Routing a MAC to the FPGA switches on, by default, an option that takes the PTP
  reference clock of all three MACs from the FPGA. It has to be switched off, or the
  Ethernet port's PHC loses its clock.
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
- **The name.** "Time interval counter" undersells it: it is a clock with many
  timestamping inputs and a hardware cross-timestamp. No better name has been chosen. The
  name, the register map, the device tree binding and the driver's name are free to change
  until a first release.

## Ideas for a receiver board

A board on a ribbon cable to one header, carrying several GNSS receivers:

- Per receiver: PPS to a channel, serial lines to a UART. Receiver PPS outputs are 3.3 V,
  so no level shifting; a series resistor of about 33 Ω and an ESD diode at each input.
- One ground plane for all receivers, joined to the header's grounds. The receivers' PPS
  edges arrive within nanoseconds of each other, so disturbance through shared return
  paths is largest exactly when measuring; hence a ground conductor beside every PPS
  conductor in the layout.
- Power: receiver modules take 20 to 100 mA each at 5 V (estimates). Eight multi-band
  modules come near the header's 1 A limit; a separate 5 V input would be safer.
- An SMA input for 10 MHz on pin 1 or 3, and an SMA output or two for testing other
  equipment.
