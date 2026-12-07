# How it works

## Overview

```mermaid
flowchart LR
  pins(["16 header pins, 4 10 MHz inputs<br/>and the PHC's PPS output"]) --> s["Samplers<br/>4 per channel"]
  refs(["10 MHz: a TCXO, an SMA input,<br/>or the board's 50 MHz / 5"]) --> pll
  pll["PLL<br/>400 MHz"] --> s
  pll --> c["64-bit counter"]
  s --> t["Timestamp<br/>per channel"]
  c --> t
  t --> f["FIFO<br/>64 events"]
  f --> r["Registers<br/>and interrupt"]
  r --> d(["Linux driver<br/>ptp_jclark_mctc"])
  c --> h["Timestamp hub<br/>in the SoC"]
  h --> d
```

One 64-bit counter runs freely on a 400 MHz clock, made by a PLL in the FPGA from a 10 MHz
reference: a timing board's TCXO or SMA input, or the board's 50 MHz oscillator divided by
5 (see "The clocks" below). It starts at zero when the core image is loaded and is never
written. A rising edge on an input copies the counter into that channel's timestamp
register; the timestamps go through a FIFO to registers that the SoC reads, with an
interrupt while the FIFO holds anything.

The Linux driver turns this into a PTP hardware clock. The clock's time is kept in
software: a counter value, the time at that value, and a rate. Setting or adjusting the
clock changes those three numbers and nothing in the FPGA, so the timestamps of all
channels always come from one undisturbed counter.

The source is `fpga/src/ts.sv`; its header comment is the reference for what follows.

## Timestamps in 625 ps units

Each input is sampled four times in every 2.5 ns clock period, by four flip-flops clocked
a quarter period apart. Which of the four first sees the input high gives the quarter of
the period in which the edge arrived. A timestamp is

    4 x counter + quarter

so it counts quarter periods: 625 ps units, 1.6 thousand million a second. The counter
snapshot (`NOW`) and the value given to the timestamp hub are in the same units, with the
low two bits zero.

A sample taken just as the input changes may go either way. The design is arranged so that
this moves a timestamp by one quarter at most and never produces two edges or none. This is
proved, for every input, in `fpga/lean/TsSpec/Edge.lean`: when the input's changes are at
least four quarters (2.5 ns) apart, each rising edge gives exactly one timestamp, exact to
the quarter; when the sample nearest an edge goes the wrong way, there is still exactly one,
moved by one quarter at most, provided the changes are at least six quarters (3.75 ns)
apart. An edge is seen by the last of a period's four samples, so a pulse shorter than a
period can be missed altogether.

A timestamp is 16 to 17 units (10.0 to 10.6 ns) later than the edge's arrival at the
samplers, the same on every channel. The driver subtracts 17.

Each channel holds one timestamp until the SoC side has moved it into the FIFO, which
takes a few periods of the 100 MHz system clock. An edge that arrives while its channel is
still held, or while the FIFO is full, is counted as missed and not timestamped. Nothing
is lost without being counted, except what CLEAR discards. Inputs are meant for pulse-per-second signals and
other slow ones: a few thousand edges a second in total is fine, megahertz signals are
not.

## Accuracy: what is and is not calibrated

Nothing is calibrated yet. From the timing model of one compile (not measured on a board):

- **Between channels** there are fixed offsets of up to about 0.9 ns, mostly the
  different lengths of the routes from the pins to the samplers.
- **Within a channel**, the four sampling instants are not exactly a quarter period apart:
  they are off by 70 to 210 ps on most channels, and by about 350 ps on one. So the four
  625 ps steps are unequal in width.
- Both change with every compile of the design, and both scale with the chip's speed, which
  varies with temperature, voltage and from chip to chip.

The plan is a table of four values per channel, measured on the board and given to the
driver, not compiled in. Until then, treat differences between two channels as good to
about a nanosecond, and differences between timestamps on one channel as good to a few
hundred picoseconds, plus the noise of the signals themselves.

The counter's rate is its reference's: the board's 50 MHz oscillator is a few parts per
million from nominal and moves with temperature; a timing board's TCXO is within about
1 ppm and far steadier. Either way the clock is compared with a reference (a GNSS PPS on
one channel), and the cross-timestamp below matters.

## The clocks

Pins 1 and 3 of each header are the timing board's 10 MHz inputs: pin 1 its SMA input
(through a comparator that drives the pin whether or not anything is connected), pin 3 its
TCXO. They are the references 1 to 4 of `fpga/src/tsclk.sv`: JP1 pin 1, JP1 pin 3, JP2
pin 1, JP2 pin 3. Reference 0 is the board's 50 MHz divided by 5.

None of these pins reaches a PLL directly (pin 3 has no route to any PLL; JP1 pin 1's only
PLL is the base's system PLL), so the counter's PLL takes its reference through a clock mux
in the fabric, on ordinary routing. That adds a little jitter, probably tens of picoseconds
(not measured), small next to the timestamps' 625 ps steps.

`tsclk` runs on the board's 50 MHz, held in reset by the base's system reset until the
device has fully started. It counts each input's rising edges over 10 ms: an input is present
when it was within 0.24% of 10 MHz in the last two counts: proved in
`fpga/lean/TsSpec/Window.lean`, an input between 9.97572 and 10.02436 MHz is always present
and one outside 9.97553 to 10.02455 MHz never is, and the count cannot overflow. That tests
the rate of edges only
(a 40 or 60 MHz signal can pass, through aliasing at the 50 MHz sampling); the PLL's lock is
the real test. With no board fitted the pins are held high by weak pull-ups and are not
present.

The PLL's lock is believed only some time after its reset is released, and must then hold for
about 20 us without a break; a lock that comes and goes counts as none. Waiting and holding
together have 10 ms; then the attempt has failed.

The counter's PLL takes one of them. It starts on reference 0. The driver chooses its
reference once, when it loads, before it registers the clock: by default the first timing
board TCXO that is present, else reference 0 (module parameter `clock`). A switch holds the
PLL in reset while the mux changes, so the counter clock stops for a moment and then runs at
the same rate from the new reference. A reference that is not present is refused at once;
one that does not lock is followed by a try on reference 0; if even that does not lock, the
switch ends as failed with the PLL left running unlocked. The driver puts the counter on
reference 0 whenever the reference it asked for cannot be used.

eth0's PHC is not part of the MCTC. The base can run it from a 10 MHz on the same header
pins, or from its own board clock, with a PLL and a setting of its own (`de25-fpga set
eth0-clock`; off by default; a pin is checked once at boot: de25-nano-debian's
how-it-works.md, "eth0's PTP clock from the FPGA"). The pins are the base's inputs, and this
design reads them too.

A reference that goes away after it was chosen is not replaced: the PLL records a lost lock
(STATUS[3]), and the driver stops giving the FPGA PHC's time (see "The
driver"). A read of the counter (NOW_LO) never holds the bus for long: if the counter clock
does not answer within 2.56 us it returns all ones, a value the counter never reaches.

The four inputs are also channels 17 to 20, each with a divider: it timestamps the first
edge after the channel is enabled, then every Nth (`DIV`, N - 1; module parameter
`ref_rate`, default 1 a second). A write to `DIV` while the channel is enabled is ignored. Such a channel measures its input against the counter; on
the input the counter itself runs from, it shows nothing, since it always comes out exact.

## Registers

On the lightweight HPS-to-FPGA bridge at `0x2001_1000`, 256 bytes. 32-bit registers,
little endian. **Every access must be a single 32-bit read or write**: reading `EVT` takes
an event off the FIFO, and reading `NOW_LO` takes a snapshot.

| Offset | Name | | Meaning |
|---|---|---|---|
| 0x00 | ID | ro | `0x4D435443` ("MCTC") |
| 0x04 | INFO | ro | [7:0] number of channels (21), [15:8] log2 of the FIFO depth (6), [19:16] number of 10 MHz references (4); other bits 0 |
| 0x08 | FREQ | ro | timestamp units per second (1600000000), whatever the reference |
| 0x0C | STATUS | ro | [0] counter PLL locked, [1] counter clock switch under way, [2] the last switch failed, [3] the counter PLL has lost its lock since the last switch, [6:4] the reference the counter clock is on, [7] a NOW_LO read has failed since the last CLEAR, [15:8] FIFO level, [16] the references have been measured; [2] and [6:4] are those of the last switch to end |
| 0x10 | CTRL | rw | [0] interrupt enable; 0 after reset |
| 0x14 | CLEAR | wo | writing 1 in [0] empties the FIFO, zeroes every missed count and clears STATUS[7]; a timestamp moved into the FIFO in the same clock goes too, and is not counted as missed; reads 0 |
| 0x18 | ENABLE | rw | bit n enables channel n; 0 after reset |
| 0x1C | INTERNAL | ro | bit n set: channel n is inside the FPGA, not on a header (`0x10000`) |
| 0x20 | NOW_LO | ro | reading takes a snapshot of the counter (the read waits for it, 2.56 us at most) and returns bits 31:0; all ones (NOW_HI too) when there was no snapshot: the counter clock stopped, or a switch under way |
| 0x24 | NOW_HI | ro | bits 63:32 of that snapshot |
| 0x28 | EVT | ro | reading takes the oldest event off the FIFO: [31] valid (0: the FIFO was empty), [7:0] channel |
| 0x2C | EVT_LO | ro | that event's timestamp, bits 31:0 |
| 0x30 | EVT_HI | ro | bits 63:32 |
| 0x34 | CLKSEL | rw | writing [2:0] switches the counter clock to that reference (ignored while a switch is under way); reads the last written. Switch before using the counter: it stops while the PLL relocks |
| 0x38 | REFOK | ro | bit k-1: reference k is present (a steady 10 MHz) |
| 0x3C | | | reserved, reads 0 |
| 0x40 + 4k | MISSED[k] | ro | missed-edge counts of channels 4k to 4k+3, 8 bits each, lowest channel in [7:0]; they wrap |
| 0x60 | REFINFO | ro | byte k-1 for reference k: [4:0] its channel, [7:6] its kind (1 external input, 2 oscillator); `0x94539251` |
| 0x64 | REFFREQ | ro | the references' nominal frequency in Hz (10000000) |
| 0x68 | DIVMASK | ro | bit n: channel n has a divider (`0x1e0000`) |
| 0x80 + 4n | DIV[n] | rw | channel n's divider, N - 1 (timestamps every Nth edge), 24 bits; a write while the channel is enabled is ignored; 9999999 after reset; 0 on a channel without one |

Other offsets read 0. The layout has room for 32 channels and 4 references (REFINFO has a
byte for each).

The interrupt is a level: high while `CTRL[0]` is set and the FIFO holds an event. It is
the first of the FPGA-to-SoC interrupt lines, GIC SPI 49. Reading `EVT` until it returns
not valid lowers it. The bridge posts writes, so read a register back before relying on a
write.

The register map has no version field, on purpose: until a first release, it may change
without older maps being told apart.

The device tree node, in the core's overlay (`fpga/overlay/mctc.dtso`; the binding is
`kernel/binding/jclark,mctc.yaml`):

```
mctc@20011000 {
	compatible = "jclark,mctc";
	reg = <0x20011000 0x100>;
	interrupts = <GIC_SPI 49 IRQ_TYPE_LEVEL_HIGH>;
	jclark,smtg-mac = <&gmac1>;
};
```

## The cross-timestamp

To discipline the system clock from the MCTC, or to compare them, Linux needs pairs of
readings of the two clocks taken at the same moment. Reading one and then the other in
software leaves an uncertainty of tens to hundreds of microseconds.

The SoC has hardware for this. Each of its three Ethernet MACs has a timestamp hub
(Altera's name: SMTG, Synchronized Multidrop Timestamp Gathering) which, on one trigger,
captures the SoC's system counter (the one behind Linux's clock) and a 64-bit counter
supplied by the FPGA. The MCTC feeds its counter into that input.

The driver uses the hub of the second MAC, EMAC1, which the board does not use for
Ethernet (the base design routes it to the FPGA and ties it off, which is what makes the
SoC offer the counter input at all). The driver never touches the first MAC, the board's
Ethernet port and its PHC (the overlay asks for that PHC's clock to come from the FPGA:
see "The clocks"). To take a cross-timestamp the driver toggles EMAC1's general-purpose
output, which is the trigger, and reads the two captured values through EMAC1's MDIO
registers. It checks that each lies between readings taken just before and just after,
and returns the pair through `PTP_SYS_OFFSET_PRECISE`. One call takes about 0.4 ms, nearly
all of it MDIO.

With the counter on reference 0, the MCTC's counter and the SoC's system counter run from
the same 50 MHz oscillator, so their difference stays constant: successive cross-timestamps
agree to a count or two. On a TCXO or an external input their rates differ, and the
cross-timestamp measures that, as it should.

Because this does not go through the Ethernet PHC's own timestamp input, it works while
the MCTC's inputs are enabled. (The Ethernet PHC's cross-timestamp shares hardware with its
external timestamp input and refuses to run while that is on.)

The device tree property `jclark,smtg-mac` names the MAC. The driver takes that MAC's
clocks and resets from its node, and insists that the node is disabled for Ethernet.
Without the property the clock works but has no cross-timestamp.

Not yet measured: the hub's own fixed delay between its two captures (a few counts at
most).

## The driver

`kernel/driver/ptp_jclark_mctc.c` registers a PTP clock named "jclark MCTC" with:

- one `extts` channel per MCTC channel, rising edges only, delivered from the interrupt;
- `gettimex64` (`PTP_SYS_OFFSET_EXTENDED`) from a counter snapshot between two system
  clock readings;
- `getcrosststamp` (`PTP_SYS_OFFSET_PRECISE`) from the hub;
- `settime`, `adjtime`, `adjfine`, all in software as described above. The clock's time
  starts as the system's time when the driver loads.

It has no periodic outputs and no programmable pins: the channel number in an `extts`
request is the MCTC channel.

It reads the number of channels, the internal channels and the units from `INFO`,
`INTERNAL` and `FREQ`. The delay of 17 units is a constant in the driver.

Before registering the clock it waits for the references to have been measured, chooses
the counter's reference (module parameter `clock`: -1, the default, the first timing board
TCXO present, else 0; or 0 to 4; a reference that cannot be used gives 0; if even 0
does not lock, the driver does not load), sets the dividers of the reference channels
(`ref_rate`, timestamps a second: 1 to 1000, dividing 10 MHz exactly; default 1, and 1 in
place of any other value), and logs which reference the counter is on.

If the counter's clock fails while the driver runs (its PLL loses its lock, or a read of
the counter returns no snapshot), the driver logs it once, disables the channels, and from
then on returns `-EIO` from its time functions, from enabling a channel and from the
cross-timestamp, until it is loaded again: no wrong times. `STATUS` keeps both failures,
and the driver reads it each time it uses the counter and once a second.

Do not read or write the MCTC's registers or EMAC1's through `/dev/mem` while the driver is
loaded.

## The serial ports

Three 16550-compatible UARTs (Altera's, driven by Linux's 8250 driver) are in the same
core, for the receiver blocks on the headers:

| Port | Registers | Interrupt | Pins |
|---|---|---|---|
| `/dev/ttyS2` | `0x2001_2000` | GIC SPI 50 | JP1 32 TX, 34 RX |
| `/dev/ttyS3` | `0x2001_2200` | GIC SPI 51 | JP2 8 TX, 10 RX |
| `/dev/ttyS4` | `0x2001_2400` | GIC SPI 52 | JP2 32 TX, 34 RX |

They have no modem control lines. The kernel allows four 8250 ports unless told otherwise;
de25-nano-debian's image has `8250.nr_uarts=8` on its command line for these.

## How it sits on the base design

de25-nano-debian's FPGA design has hooks for a design built on it: files that add ports,
logic and connections to its top level, Platform Designer scripts run after its own, and
pin assignments, source files, timing constraints and a device tree fragment added to its
own. `fpga/` here is such a directory, and the base's build does the work.

The settings of the SoC (which of its peripherals are routed to the FPGA, among others)
live in the HPS image in the board's flash, and a core image loads only on an HPS image
with the same settings. The timing core changes none of them: the base already routes EMAC1 to the
FPGA and gives a derived design the hub's counter input and the interrupt lines to drive.
The base's build checks this and fails if a derived design changes the settings. That is
why the timing core installs as a core package beside the base core, with no flash write.

See "Building on this design" in the base's
[fpga/README.md](https://github.com/jclark/de25-nano-debian/blob/main/fpga/README.md).
