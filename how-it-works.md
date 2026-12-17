# How it works

## Overview

```mermaid
flowchart LR
  pins(["16 header pins, 4 10 MHz inputs<br/>and the Ethernet PHC output"]) --> s["Four-phase samplers<br/>(4 per channel)"]
  refs(["10 MHz reference:<br/>header pin or 50 MHz / 5"]) --> pll
  pll["PLL<br/>400 MHz"] --> s
  pll --> c["64-bit counter"]
  ring["Gated ring oscillator"] -->|During bin calibration| s
  s --> bins["Bin counts"]
  bins --> r
  s --> t["Per-channel<br/>timestamp"]
  c --> t
  t --> f["64-entry<br/>FIFO"]
  f --> r["Registers<br/>and IRQ"]
  r --> d(["Linux driver<br/>ptp_jclark_mctc"])
  c --> h["SoC timestamp hub<br/>(SMTG)"]
  h --> d
  c --> o["Target<br/>comparator"]
  r --> o
  o --> out(["Periodic output<br/>JP2 pin 6"])
```

The MCTC is built around a single free-running 64-bit counter clocked at 400 MHz.
An FPGA PLL generates this 400 MHz clock from a 10 MHz reference: either the onboard 50 MHz oscillator divided by 5, or a 10 MHz signal on one of four header pins (see [Clocking and 10 MHz references](#clocking-and-10-mhz-references)).
The counter starts at zero when the core image is loaded and is never written.
An edge on an enabled input latches the counter value into that channel's timestamp register.
Each channel timestamps rising edges, falling edges or both, as its two enable bits say.
Timestamps then move through a 64-entry FIFO to memory-mapped registers read by the SoC, with an interrupt raised while the FIFO holds anything.

The Linux driver turns this into a PTP hardware clock.
The clock's time is kept in software as a counter value, the time at that counter value, and a rate.
Setting or adjusting the clock changes only those three numbers and nothing in the FPGA, so timestamps from all channels always come from one undisturbed counter.

The RTL source is `fpga/src/ts.sv`; its header comment is the reference for what follows.

## Timestamps and 625 ps resolution

Each input is sampled four times per 2.5 ns clock cycle by four flip-flops clocked a quarter period apart.
Which of the four flip-flops first sees the input high gives the quarter of the cycle in which the edge arrived.
A timestamp is encoded as:

    4 * counter + quarter

Timestamps therefore count quarter periods: 625 ps units, or 1,600,000,000 units per second (1.6 GHz).
Counter snapshots read from `NOW` and counter values sent to the SoC timestamp hub use the same units, with their low two bits zero.

A sample taken just as the input changes may resolve either way.
The edge detector is arranged so that this moves a timestamp by at most one quarter period and never produces two edges or drops one.
This is proved for all inputs in `fpga/lean/TsSpec/Edge.lean`:

- When input transitions are at least four quarters (2.5 ns) apart, each rising edge gives one timestamp, exact to the quarter period.
- When input transitions are at least six quarters (3.75 ns) apart and the sample nearest an edge goes the wrong way, there is still one timestamp, shifted by at most one quarter period.

A falling edge is found the same way with the samples inverted, and gets the same resolution and the same delay; `Edge.lean` proves the one-period case for it.

Because edge detection looks at the last of a period's four samples, a pulse shorter than one 2.5 ns period can be missed altogether.
A channel holds one timestamp at a time, of either edge, until the system side has taken it, which takes a few 10 ns system clock cycles (longer if many channels have timestamps waiting at once).
An edge that arrives in that time is counted as missed, so on a channel that timestamps both edges a pulse must be longer than that for both of its edges to be timestamped; a pulse of 1 us is.

Every timestamp is 16 to 17 units (10.0 to 10.6 ns) later than the edge's arrival at the samplers.
The driver subtracts 17 to identify the last sampling instant before the edge.
The low two bits **after** this subtraction select the bin in the table of bin centres.
For example, if the first high sample is at 0 degrees, the rising edge belongs to bin 3 of the preceding period.

Each channel holds one timestamp until logic in the 100 MHz system clock domain moves it into the FIFO, which takes a few system clock cycles.
An edge that arrives while its channel is still held, or while the FIFO is full, is counted as missed and not timestamped.
Nothing is lost without being counted, except what `CLEAR` discards.
The inputs are meant for PPS signals and other slow signals: a few thousand edges per second in total is fine, whereas megahertz signals are not.

## Accuracy and calibration

Each channel samples the input four times per 2.5 ns period. The intervals
between consecutive sampling instants are **bins**. Their nominal width is
625 ps. Different routes to the four samplers make the bins unequal.
A delay common to all four samplers shifts the whole set of bins together.
A difference in that delay between two inputs contributes to **skew**.

### Bin calibration

The driver uses one table per channel to correct for unequal bin widths.
The table in `bin_centers/channelN` gives the centre of each bin in decimal nanoseconds from the start of the 2.5 ns period.
Once the counter clock has locked, the driver measures each channel in turn before registering the PTP clock.
If a burst fails, the driver warns and keeps the centres of four equal bins (`0.3125 0.9375 1.5625 2.1875`) for that channel.
Loss of the counter clock still prevents registration.
After that first pass the driver measures a channel only on request.
Cores without the bin calibration registers retain their original timestamp conversion.
When the hardware advertises bin calibration, the driver requires four bins per 2.5 ns
period. The pipeline delay and periodic output grid both depend on this geometry.

[Requesting bin calibration](install.md#bin-calibration) switches a gated ring oscillator onto the selected channel just before its input branches to the four samplers.
Only a disabled channel can be selected.
The oscillator feeds the same samplers as the input, including on channel 20 and on channels 16–19.
The reference pins continue to feed the clock controller and PLL throughout.
Other channels keep timestamping.

The edges of the oscillator drift through the phases of the counter clock.
Assuming that they sample all phases uniformly, the number of rising edges in each bin is proportional to its width (code density).
The FPGA counts them for 65536 system clocks (655.36 µs), before the channel divider, without using the event FIFO.
It allows time for the samplers to settle at each change of input and stops the oscillator even if the counter clock stops.
The driver rejects a failed burst, fewer than 4096 edges in total, an empty bin or centres that cannot be represented in order.
A failure leaves the old table in place.
For a bin containing `n` of `N` edges, with `s` edges in all preceding bins, its centre is `2.5 × (s + n/2) / N` ns.
The driver stores the result as a signed 64-bit integer in units of 2⁻³² ns. Ten decimal places suffice to recover every stored value on writeback.

For both rising and falling events the driver replaces the nominal position within the period with this centre.
It applies the clock's current rate to the whole interval, including the fraction, then rounds to the nearest nanosecond for Linux PTP.
Counter snapshots, cross-timestamps and the periodic output are unchanged.
[Temperature sensitivity](NOTES.md#temperature-sensitivity-of-bin-centres) was small
over the range measured. This establishes repeatability over that range.
Absolute accuracy requires an independent reference.

### Skew calibration

Skew is the systematic difference between the times two inputs report for the same edge.
It depends on routing and can change when the FPGA image is rebuilt.
The timing model for the four-phase design estimates up to about 3 ns between
the earliest and latest phase-0 samplers across the 16 PPS inputs at a slow corner.
The internal oscillator enters after the signal has travelled from the pin to the calibration switch.
Bin calibration therefore cannot measure the skew caused by that part of the input path.
The current driver leaves skew uncorrected. See [skew calibration](plan/calibration.md#skew-calibration).

## Clocking and 10 MHz references

Pins 1 and 3 of each header are 10 MHz reference inputs.
The hardware gives them two types in `REFINFO`: pin 1 is an external input, for a reference that may come and go, and pin 3 is an oscillator input, for an oscillator that runs whenever it is fitted.
In `fpga/src/tsclk.sv`, these four pins are references 1 to 4: JP1 pin 1, JP1 pin 3, JP2 pin 1 and JP2 pin 3.
Reference 0 is the onboard 50 MHz oscillator divided by 5, which is always there so nothing needs to be connected to the headers.

None of these pins reaches the counter PLL directly: pin 3 has no route to any PLL, and JP1 pin 1 reaches only the base design's system PLL.
The counter PLL therefore takes its reference through a clock multiplexer in the FPGA fabric over ordinary routing.
This adds some jitter, likely tens of picoseconds (not measured), which is small compared to the 625 ps timestamp resolution.

The clock controller (`tsclk`) runs on the onboard 50 MHz clock and is held in reset by the base system reset until the device has started.
It counts rising edges on each 10 MHz input over 10 ms windows and marks an input present when the last two counts were within 0.24% of 10 MHz.
As proved in `fpga/lean/TsSpec/Window.lean`, an input between 9.97572 MHz and 10.02436 MHz is always reported present, an input outside 9.97553 MHz to 10.02455 MHz never is, and the count cannot overflow.
This tests the edge rate only: a 40 MHz or 60 MHz signal can pass by aliasing against the 50 MHz sampling clock.
PLL lock is the real test.
Unconnected pins are held high by weak pull-ups and are reported not present.

After a clock switch releases the PLL reset, the controller waits for a blanking interval and then requires PLL lock to hold for about 20 us without a break.
A lock that comes and goes does not count.
Waiting and holding together have a 10 ms timeout; if that expires, the switch fails.

When the core image loads, the counter PLL starts on reference 0.
The driver chooses the reference once when it loads, before registering the PTP clock.
By default it picks the first present oscillator input (pin 3), falling back to reference 0; the `clock` module parameter overrides this.
During a switch, `tsclk` holds the PLL in reset while changing the multiplexer, so the counter clock stops briefly and then restarts at 400 MHz from the new reference.
A reference that is not present is refused at once.
If a present reference fails to lock, the controller tries reference 0 instead; if even reference 0 does not lock, the switch ends as failed with the PLL left running unlocked.
Whenever the requested reference cannot be used, the driver leaves the counter on reference 0.

The Ethernet PHC (`EMAC0`'s PHC, the PTP hardware clock of the board's Ethernet port) is not part of the MCTC.
The base design can clock the Ethernet PHC from one of the same 10 MHz header pins using its own PLL and the `de25-fpga set emac0-clock` setting, which is off by default and checked once at boot (see "EMAC0's PTP clock from the FPGA" in de25-nano-debian's `how-it-works.md`).
Those pins are inputs of the base design, and the `timing` core reads them too.

If the active reference fails after it was selected, the hardware does not switch away from it.
It records the lost lock in `STATUS[3]`, and the driver stops returning times (see [Linux driver](#linux-driver)).
Reads of `NOW_LO` cannot stall the bus for long: if the counter clock domain does not answer within 2.56 us, `NOW_LO` and `NOW_HI` return all ones, a value the counter never reaches.

The four 10 MHz inputs also feed channels 16 to 19, each through a divider.
Each channel timestamps the first rising edge after it is enabled, then every Nth rising edge, where `N = DIV[n] + 1` (set by the `ref_rate` module parameter, 1 Hz by default).
Writes to `DIV[n]` while the channel is enabled are ignored.
These channels measure each 10 MHz input against the counter; on whichever input is currently clocking the counter, the intervals come out exact.

## Register map

The registers sit on the lightweight HPS-to-FPGA bridge at `0x2001_1000` and span 256 bytes.
All registers are 32-bit little-endian.
Every access must be a single 32-bit read or write, because reading `EVT` pops an event from the FIFO and reading `NOW_LO` takes a counter snapshot.

| Offset | Name | Access | Description |
|---|---|---|---|
| `0x00` | `ID` | ro | `0x4D435443` (`"MCTC"`) |
| `0x04` | `INFO` | ro | `[7:0]` number of channels (`21`), `[15:8]` log2 of FIFO depth (`6`), `[19:16]` number of 10 MHz references (`4`), `[20]` `1` if falling edges can be timestamped (`FALLING` and `EVT[8]` exist); other bits 0 |
| `0x08` | `FREQ` | ro | Timestamp units per second (`1600000000`), regardless of reference |
| `0x0C` | `STATUS` | ro | `[0]` counter PLL locked, `[1]` clock switch in progress, `[2]` last switch failed, `[3]` counter PLL lost lock since last switch, `[6:4]` active counter reference, `[7]` a `NOW_LO` read failed since last `CLEAR`, `[15:8]` FIFO level, `[16]` reference measurement complete; `[2]` and `[6:4]` reflect the last completed switch |
| `0x10` | `CTRL` | rw | `[0]` interrupt enable (`0` after reset) |
| `0x14` | `CLEAR` | wo | Writing `1` to `[0]` empties the FIFO, zeroes all missed counts and clears `STATUS[7]`; an event entering the FIFO on the same cycle is also discarded and not counted as missed; reads `0` |
| `0x18` | `ENABLE` | rw | Bit `n` set: channel `n` timestamps rising edges (`0` after reset) |
| `0x1C` | `INTERNAL` | ro | Bit `n` set if channel `n` is internal to the FPGA (`0x100000`) |
| `0x20` | `NOW_LO` | ro | Reading latches a counter snapshot (waiting up to 2.56 us) and returns bits `31:0`; returns all ones, and sets `NOW_HI` to all ones, if no snapshot could be taken |
| `0x24` | `NOW_HI` | ro | Bits `63:32` of that snapshot |
| `0x28` | `EVT` | ro | Reading pops the oldest event from the FIFO: `[31]` valid (`0` if empty), `[8]` `1` for a falling edge, `[7:0]` channel |
| `0x2C` | `EVT_LO` | ro | Bits `31:0` of that event's timestamp |
| `0x30` | `EVT_HI` | ro | Bits `63:32` of that event's timestamp |
| `0x34` | `CLKSEL` | rw | Writing `[2:0]` requests a switch to that reference (ignored while a switch is in progress); reads the last value written; switch before using the counter, as it stops while the PLL relocks |
| `0x38` | `REFOK` | ro | Bit `k - 1` set when reference `k` is present (steady 10 MHz) |
| `0x3C` | `FALLING` | rw | Bit `n` set: channel `n` timestamps falling edges (`0` after reset); with its `ENABLE` bit set too, the channel timestamps every edge |
| `0x40 + 4k` | `MISSED[k]` | ro | Missed-edge counts for channels `4k` to `4k + 3`, 8 bits each, lowest channel in `[7:0]`; counts wrap |
| `0x60` | `REFINFO` | ro | Byte `k - 1` for reference `k`: `[4:0]` channel, `[7:6]` type (`1` external input, `2` oscillator input); `0x93529150` |
| `0x64` | `REFFREQ` | ro | Nominal reference frequency in Hz (`10000000`) |
| `0x68` | `DIVMASK` | ro | Bit `n` set if channel `n` has a divider (`0xf0000`) |
| `0x6C` | `PEROUT` | rw | Periodic output control and status; see bit breakdown below |
| `0x70` | `PEROUT_T_LO` | rw | Rising-edge target counter value in timestamp units, bits `31:0`; writes ignored while `ARM` or `BUSY` is set |
| `0x74` | `PEROUT_T_HI` | rw | Target counter value, bits `63:32`; same write rule |
| `0x78` | `PEROUT_W_LO` | rw | Pulse width in timestamp units, bits `31:0`; same write rule |
| `0x7C` | `PEROUT_W_HI` | rw | Pulse width, bits `63:32`; same write rule |
| `0x80 + 4n` | `DIV[n]` | rw | Channel `n` divider for `0 ≤ n < 21`, `N - 1` (every Nth edge), 24 bits; writes ignored while enabled; `9999999` after reset; `0` on channels without a divider |
| `0xD4` | `CAL` | rw | Write `[8]` START with channel in `[4:0]` (both low bytes enabled). Read `[4:0]` selected channel, `[9]` BUSY, `[10]` DONE, `[19:16]` bins per period (4) |
| `0xD8 + 4k` | `CAL_COUNT[k]` | ro | Rising edges in bin `k` (0–3) of the last completed burst, valid while DONE is set |

`CAL` accepts START only for an existing, disabled channel while idle, with the PLL locked and no clock switch in progress.
An accepted start clears DONE and sets BUSY. The selected channel's rising and falling enables stay clear until BUSY clears.
Completion sets DONE until the next accepted start or reset. A clock switch or lost lock during the burst clears BUSY without setting DONE.
Bin calibration raises no interrupt.

`PEROUT` (`0x6C`) bits:

- On write: `[0]` is `ARM` (`1` arms the output, accepted only when `EN` is set, neither `ARM` nor `BUSY` is set, and no clock switch is in progress; `0` disarms); `[1]` is `EN` (`0` forces the output low and disarms it); `[5]` is `IE` (`1` enables the output's interrupt).
  A write with `[6]` set clears `PEND` and does nothing else: `[0]`, `[1]` and `[5]` of that write are ignored.
- On read: `[0]` `ARM`, `[1]` `EN`, `[2]` `BUSY` (disarmed, waiting for the counter domain to follow), `[3]` `FIRED` (a pulse has started since `ARM` was last set), `[4]` current output level, `[5]` `IE`, `[6]` `PEND` (a pulse has started since `PEND` was last cleared), `[12:8]` `0`, `[23:16]` `COUNT` (wrapping count of pulses started), `[31]` `1` indicating that periodic output hardware is present.
  A pulse that starts on the clock cycle that clears `PEND` sets it again, so no pulse is lost.
  `PEND` is also clear whenever `EN` is clear, which includes after a counter clock switch.

Other offsets read as `0`.
The layout has room for 32 channels (dividers on channels 0–20 only) and 4 references (`REFINFO` has one byte per reference).

The interrupt is level-triggered on GIC SPI 49, the first FPGA-to-SoC interrupt line.
It stays high while `CTRL[0]` is set and either the FIFO holds an event or the periodic output's interrupt is pending (`PEROUT`'s `IE` and `PEND` both set).
Reading `EVT` until bit 31 is `0`, and clearing `PEND`, lowers the interrupt.
Because the bridge posts writes, read a register back before relying on a write having taken effect.

The register map has no version field on purpose: until a first release, it may change without distinguishing older maps.

The device tree node in `fpga/overlay/mctc.dtso` (with binding `kernel/binding/jclark,mctc.yaml`) is:

```
mctc@20011000 {
	compatible = "jclark,mctc";
	reg = <0x20011000 0x100>;
	interrupts = <GIC_SPI 49 IRQ_TYPE_LEVEL_HIGH>;
	jclark,smtg-mac = <&gmac1>;
};
```

## Periodic output

The MCTC has one periodic output on JP2 pin 6, driven from a flip-flop on the 400 MHz counter clock.
Because the clock's time lives in the driver rather than in the FPGA, the hardware does not know when a second begins.
Instead, the driver schedules one edge at a time:

1. For the next rising edge, the driver calculates the counter value at which the MCTC clock will read that edge's time, using the current software anchor and rate.
   It writes the target (`PEROUT_T`) and pulse width (`PEROUT_W`), and arms the output.
2. When the counter reaches the target, the output goes high.
   It goes low when the counter reaches `target + width`.
   Each arming produces one pulse and disarms itself when it fires.
3. The start of the pulse sets `PEND`, which raises the interrupt.
   The driver clears `PEND` and then arms the next edge.
   The output uses no timestamp channel and no FIFO entry.

Every edge is computed from the MCTC clock's time, never from the previous edge.
Edges therefore fall at `start + k * period` in clock time: rounding error on one edge does not carry into the next, and the output cannot drift from the clock.
When the clock's rate or time changes (`adjfine`, `adjtime` or `settime`), the driver cancels the pending edge and arms it again from the new parameters, unless it is less than 100 us away.
In that last 100 us, the edge fires as armed and is off by at most the rate change times 100 us (10 ps for a 100 ppm change).

The periodic output has the following limits and properties:

- The output changes only on the 400 MHz counter clock, so edges lie on a 2.5 ns (4-unit) grid.
  The driver rounds to the nearest grid point, within 1.25 ns of the requested time.
  Comparisons are pipelined against a second counter running three clocks ahead, so the output register changes on the exact clock edge that loads the target into the main counter.
- Periods start at 1 ms, and both the pulse width and the gap after it must be at least 100 ns.
  Without a width in the request, the pulse is half the period.
- The driver arms an edge only if it is at least 100 us in the future.
  If the driver is too late for an edge, it skips and logs that edge and arms the next one; a late edge is never emitted.
  The driver arms the next edge according to the output's state (`ARM` clear), which it checks on the output's interrupt and once per second on a timer, so the timer alone would keep the output going.
- A start time in the past is not an error: the first pulse is the next future edge on the same period grid.
- The output's edges are not timestamped inside the FPGA.
  To see them on the same scale as the external inputs, connect JP2 pin 6 to an input (see [Measuring outputs against inputs](wiring.md#measuring-outputs-against-inputs)).
- The output stays low while disabled, during a counter clock switch, and whenever the counter PLL is not locked.

As a pulse starts, the counter domain latches `target + width` internally for the falling edge, so the driver can write the next target while the output is still high.
Disarming cancels a pulse that has not begun and leaves one that has.
`BUSY` stays set until the counter domain has followed the disarm; once `BUSY` clears, no pulse can begin, which lets the driver check `FIRED` and `COUNT` to know whether the cancelled edge fired.

## Cross-timestamping

To discipline the system clock from the MCTC, or to compare the two clocks, Linux needs pairs of readings taken at the same moment.
Reading one clock and then the other in software leaves tens to hundreds of microseconds of uncertainty.

The Agilex 5 SoC has hardware for this.
Each of its three HPS Ethernet MACs includes a timestamp hub (Altera calls this SMTG, Synchronized Multidrop Timestamp Gathering).
On a single trigger, a hub captures both the SoC system counter that backs the Linux clock and a 64-bit counter supplied by the FPGA.
The MCTC feeds its counter into that fabric input.

The driver uses the hub of the second MAC (`EMAC1`), which is not used for Ethernet on the DE25-Nano.
The base design routes `EMAC1` to the FPGA and ties it off, which makes the SoC expose the hub's fabric counter input.
The driver never touches `EMAC0` (the board's Ethernet port) or the Ethernet PHC.
To take a cross-timestamp, the driver toggles `EMAC1`'s general-purpose output to trigger the hub and reads the two captured values through `EMAC1`'s MDIO registers.
It checks that each captured value lies between readings taken just before and just after the trigger, and returns the pair through `PTP_SYS_OFFSET_PRECISE`.
One call takes about 0.4 ms, almost all of it spent on MDIO reads.

When the counter runs on reference 0, the MCTC counter and the SoC system counter run from the same onboard 50 MHz oscillator, so their difference stays constant and successive cross-timestamps agree to a count or two.
On a 10 MHz reference input, the two clocks have different rates and cross-timestamping measures that difference.

Because this uses `EMAC1`'s hub instead of the Ethernet PHC's timestamp input, it works while the MCTC's inputs are enabled.
By contrast, the Ethernet PHC shares hardware between its cross-timestamp and its external timestamp input, and refuses to cross-timestamp while external timestamping is on.

The `jclark,smtg-mac` device tree property names the MAC to use.
The driver takes that MAC's clocks and resets from its device tree node, and refuses to use a node that is enabled for Ethernet.
Without this property, the MCTC clock still works but has no cross-timestamp support.

The hub's own fixed delay between its two captures (at most a few counts) has not yet been measured.

## Linux driver

`kernel/driver/ptp_jclark_mctc.c` registers a PTP hardware clock named `jclark MCTC` with:

- one `extts` channel per MCTC channel, delivered from the interrupt handler: rising edges, falling edges or both (`PTP_RISING_EDGE`, `PTP_FALLING_EDGE`; falling only when the hardware says in `INFO[20]` that it can), rising when a request names no edge.
  Linux's event does not say which edge it is, so on a channel that timestamps both a program tells them apart by their times
- one periodic output (`perout`), supporting `PTP_PEROUT_DUTY_CYCLE` and `PTP_PEROUT_PHASE`, when the hardware advertises one in `PEROUT[31]` (see [Periodic output](#periodic-output))
- `gettimex64` (`PTP_SYS_OFFSET_EXTENDED`) from a `NOW` snapshot bracketed by two system clock readings
- `getcrosststamp` (`PTP_SYS_OFFSET_PRECISE`) via the `EMAC1` SMTG hub
- software `settime`, `adjtime` and `adjfine`, initialized to the Linux system time when the driver loads

The driver has no programmable pins: the channel number in an `extts` request is the MCTC channel, and periodic output 0 is JP2 pin 6.

It reads the channel count, internal channel mask and tick frequency from `INFO`, `INTERNAL` and `FREQ`.
The 17-unit capture delay is a constant in the driver.

Before registering the PTP clock, the driver waits for the initial 10 MHz presence measurement to finish and selects the counter reference according to the `clock` module parameter.
With the default `clock=-1`, it picks the first present oscillator input or falls back to reference 0.
With `clock` set to `0` through `4`, it requests that reference and falls back to reference 0 if it cannot be used.
If even reference 0 does not lock, the driver refuses to load.
It then sets the reference channel dividers from `ref_rate` (1 to 1000 Hz dividing 10 MHz exactly, defaulting to 1) and logs which reference the counter is using.

If the counter clock fails while the driver is running (either its PLL loses lock or a `NOW_LO` read returns no snapshot), the driver logs the failure once and disables all channels.
From then on, all time, cross-timestamp and channel-enable calls return `-EIO` until the driver is reloaded, so it never returns wrong times.
Both failure flags stay latched in `STATUS`, which the driver checks on every counter access and once per second.

Do not read or write the MCTC registers or `EMAC1`'s registers through `/dev/mem` while the driver is loaded.

## Serial ports

Three Altera 16550-compatible UARTs (driven by Linux's `8250` driver) are included in the `timing` core for the receiver blocks on the headers:

| Port | Base address | Interrupt | Header pins |
|---|---|---|---|
| `/dev/ttyS2` | `0x2001_2000` | GIC SPI 50 | JP1 pin 32 (TX), pin 34 (RX) |
| `/dev/ttyS3` | `0x2001_2200` | GIC SPI 51 | JP2 pin 8 (TX), pin 10 (RX) |
| `/dev/ttyS4` | `0x2001_2400` | GIC SPI 52 | JP2 pin 32 (TX), pin 34 (RX) |

They have no modem control lines.
The kernel defaults to four `8250` ports, so de25-nano-debian passes `8250.nr_uarts=8` on its kernel command line.

## Relationship to the base design

de25-nano-debian's FPGA build provides hooks for derived designs: files that add ports, logic and connections to its top level, Platform Designer scripts run after its own, plus pin assignments, source files, timing constraints and a device tree overlay fragment.
`fpga/` in this repository uses these hooks, and the base project's build compiles the design.

The SoC's settings (such as which peripherals are routed to the FPGA) live in the HPS image in the board's flash, and a core image loads only on an HPS image with matching settings.
The `timing` core changes none of them: the base design already routes `EMAC1` to the FPGA and gives a derived design the hub's counter input and interrupt lines to drive.
The base build checks this and fails if a derived design changes any SoC settings.
That is why the `timing` core installs as a core package alongside the base core without writing to flash.

See "Building on this design" in de25-nano-debian's [fpga/README.md](https://github.com/jclark/de25-nano-debian/blob/main/fpga/README.md).
