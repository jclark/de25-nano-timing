# How it works

## Overview

```mermaid
flowchart LR
  pins(["16 header pins<br/>and the PHC's PPS output"]) --> s["Samplers<br/>4 per channel"]
  pll["PLL<br/>400 MHz from the<br/>board's 50 MHz"] --> s
  pll --> c["64-bit counter"]
  s --> t["Timestamp<br/>per channel"]
  c --> t
  t --> f["FIFO<br/>64 events"]
  f --> r["Registers<br/>and interrupt"]
  r --> d(["Linux driver<br/>ptp_de25_tic"])
  c --> h["Timestamp hub<br/>in the SoC"]
  h --> d
```

One 64-bit counter runs freely on a 400 MHz clock, made by a PLL in the FPGA from the
board's 50 MHz oscillator. It starts at zero when the core image is loaded and is never
written. A rising edge on an input copies the counter into that channel's timestamp
register; the timestamps go through a FIFO to registers that the SoC reads, with an
interrupt while the FIFO holds anything.

The Linux driver turns this into a PTP hardware clock. The clock's time is kept in
software: a counter value, the time at that value, and a rate. Setting or adjusting the
clock changes those three numbers and nothing in the FPGA, so the timestamps of all
channels always come from one undisturbed counter.

The source is `fpga/src/tic.sv`; its header comment is the reference for what follows.

## Timestamps in 625 ps units

Each input is sampled four times in every 2.5 ns clock period, by four flip-flops clocked
a quarter period apart. Which of the four first sees the input high gives the quarter of
the period in which the edge arrived. A timestamp is

    4 x counter + quarter

so it counts quarter periods: 625 ps units, 1.6 thousand million a second. The counter
snapshot (`NOW`) and the value given to the timestamp hub are in the same units, with the
low two bits zero.

A sample taken just as the input changes may go either way. The design is arranged so that
this moves a timestamp by one quarter at most and never produces two edges or none.

A timestamp is 16 to 17 units (10.0 to 10.6 ns) later than the edge's arrival at the
samplers, the same on every channel. The driver subtracts 17.

Each channel holds one timestamp until the SoC side has moved it into the FIFO, which
takes a few periods of the 100 MHz system clock. An edge that arrives while its channel is
still held, or while the FIFO is full, is counted as missed and not timestamped. Nothing
is ever lost without being counted. Inputs are meant for pulse-per-second signals and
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

The counter's rate is the board's 50 MHz oscillator's: a few parts per million from
nominal, and moving with temperature. That is why the clock is compared with a reference
(a GNSS PPS on one channel) and why the cross-timestamp below matters.

## Registers

On the lightweight HPS-to-FPGA bridge at `0x2001_1000`, 256 bytes. 32-bit registers,
little endian. **Every access must be a single 32-bit read or write**: reading `EVT` takes
an event off the FIFO, and reading `NOW_LO` takes a snapshot.

| Offset | Name | | Meaning |
|---|---|---|---|
| 0x00 | ID | ro | `0x54494300` ("TIC\0") |
| 0x04 | INFO | ro | [7:0] number of channels (17), [15:8] log2 of the FIFO depth (6); other bits 0 |
| 0x08 | FREQ | ro | timestamp units per second (1600000000) |
| 0x0C | STATUS | ro | [0] counter PLL locked, [15:8] FIFO level |
| 0x10 | CTRL | rw | [0] interrupt enable; 0 after reset |
| 0x14 | CLEAR | wo | writing 1 in [0] empties the FIFO and zeroes every missed count; reads 0 |
| 0x18 | ENABLE | rw | bit n enables channel n; 0 after reset |
| 0x1C | INTERNAL | ro | bit n set: channel n is inside the FPGA, not on a header (`0x10000`) |
| 0x20 | NOW_LO | ro | reading takes a snapshot of the counter (the read waits for it) and returns bits 31:0 |
| 0x24 | NOW_HI | ro | bits 63:32 of that snapshot |
| 0x28 | EVT | ro | reading takes the oldest event off the FIFO: [31] valid (0: the FIFO was empty), [7:0] channel |
| 0x2C | EVT_LO | ro | that event's timestamp, bits 31:0 |
| 0x30 | EVT_HI | ro | bits 63:32 |
| 0x40 + 4k | MISSED[k] | ro | missed-edge counts of channels 4k to 4k+3, 8 bits each, lowest channel in [7:0]; they wrap |

Other offsets read 0. The layout has room for 32 channels.

The interrupt is a level: high while `CTRL[0]` is set and the FIFO holds an event. It is
the first of the FPGA-to-SoC interrupt lines, GIC SPI 49. Reading `EVT` until it returns
not valid lowers it. The bridge posts writes, so read a register back before relying on a
write.

The register map has no version field, on purpose: until a first release, it may change
without older maps being told apart.

The device tree node, in the core's overlay (`fpga/overlay/tic.dtso`; the binding is
`kernel/binding/jclark,de25-nano-tic.yaml`):

```
tic@20011000 {
	compatible = "jclark,de25-nano-tic";
	reg = <0x20011000 0x100>;
	interrupts = <GIC_SPI 49 IRQ_TYPE_LEVEL_HIGH>;
	jclark,smtg-mac = <&gmac1>;
};
```

## The cross-timestamp

To discipline the system clock from the TIC, or to compare them, Linux needs pairs of
readings of the two clocks taken at the same moment. Reading one and then the other in
software leaves an uncertainty of tens to hundreds of microseconds.

The SoC has hardware for this. Each of its three Ethernet MACs has a timestamp hub
(Altera's name: SMTG, Synchronized Multidrop Timestamp Gathering) which, on one trigger,
captures the SoC's system counter (the one behind Linux's clock) and a 64-bit counter
supplied by the FPGA. The TIC feeds its counter into that input.

The driver uses the hub of the second MAC, EMAC1, which the board does not use for
Ethernet (the base design routes it to the FPGA and ties it off, which is what makes the
SoC offer the counter input at all). The first MAC, the board's Ethernet port and its PHC,
is never touched. To take a cross-timestamp the driver toggles EMAC1's general-purpose
output, which is the trigger, and reads the two captured values through EMAC1's MDIO
registers. It checks that each lies between readings taken just before and just after,
and returns the pair through `PTP_SYS_OFFSET_PRECISE`. One call takes about 0.4 ms, nearly
all of it MDIO.

The TIC's counter and the SoC's system counter run from the same 50 MHz oscillator, so
their difference stays constant: successive cross-timestamps agree to a count or two.

Because this does not go through the Ethernet PHC's own timestamp input, it works while
the TIC's inputs are enabled. (The Ethernet PHC's cross-timestamp shares hardware with its
external timestamp input and refuses to run while that is on.)

The device tree property `jclark,smtg-mac` names the MAC. The driver takes that MAC's
clocks and resets from its node, and insists that the node is disabled for Ethernet.
Without the property the clock works but has no cross-timestamp.

Not yet measured: the hub's own fixed delay between its two captures (a few counts at
most).

## The driver

`kernel/driver/ptp_de25_tic.c` registers a PTP clock named "DE25-Nano TIC" with:

- one `extts` channel per TIC channel, rising edges only, delivered from the interrupt;
- `gettimex64` (`PTP_SYS_OFFSET_EXTENDED`) from a counter snapshot between two system
  clock readings;
- `getcrosststamp` (`PTP_SYS_OFFSET_PRECISE`) from the hub;
- `settime`, `adjtime`, `adjfine`, all in software as described above. The clock's time
  starts as the system's time when the driver loads.

It has no periodic outputs and no programmable pins: the channel number in an `extts`
request is the TIC channel.

It reads the number of channels, the internal channels and the units from `INFO`,
`INTERNAL` and `FREQ`. The delay of 17 units is a constant in the driver.

Do not read or write the TIC's registers or EMAC1's through `/dev/mem` while the driver is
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
with the same settings. The TIC changes none of them: the base already routes EMAC1 to the
FPGA and gives a derived design the hub's counter input and the interrupt lines to drive.
The base's build checks this and fails if a derived design changes the settings. That is
why the TIC installs as a core package beside the base core, with no flash write.

See "Building on this design" in the base's
[fpga/README.md](https://github.com/jclark/de25-nano-debian/blob/main/fpga/README.md).
