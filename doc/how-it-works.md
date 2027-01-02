# How it works

## Overview

```mermaid
flowchart LR
  pins(["16 header pins, 4 10 MHz inputs<br/>and the Ethernet PHC output"]) --> s["Six sampler clocks<br/>12 samples per channel"]
  refs(["10 MHz reference:<br/>header pin or 50 MHz / 5"]) --> pll
  pll["PLL<br/>400 MHz"] --> s
  pll --> c["64-bit counter"]
  ring["Gated ring oscillator"] -->|During bin calibration| s
  ring -->|During skew calibration| divider["Ring divider"]
  divider -->|Channel 20| s
  divider -->|JP2 pin 40 and jumper| pins
  s --> bins["Bin counts"]
  bins --> lookup["Active calibration table<br/>100 MHz"]
  s --> t["Per-channel<br/>timestamp"]
  c --> t
  t --> f["64-entry<br/>FIFO"]
  f --> lookup
  lookup --> r["Registers<br/>and IRQ"]
  r --> d(["Linux driver<br/>ptp_jclark_mctc<br/>ptp_jclark_mctc_core"])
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

The [0.3 register specification](interface.md) defines the hardware/software interface.
[`ts.sv`](../fpga/src/ts.sv) supplies the counter and switched inputs to
[`ts_multiphase`](../fpga/src/ts_multiphase.sv). The [sampler interface](sampler.md)
returns a hit, direction, tick and bin per channel to capture and calibration.

## Timestamp resolution

One tick is one cycle of the 400 MHz counter, or 2.5 ns.
Six clocks spaced 30 degrees apart sample each input on both edges.
This gives twelve samples per tick, nominally 208⅓ ps apart.
Inside the FPGA, an event contains a 64-bit tick and a bin numbered 0 to 11.
Reading the event replaces the bin with a calibrated fraction in units of 2⁻¹⁶ tick.
`NOW`, the timestamp hub, output targets and widths all use whole ticks.

The sampler [aligns the samples](NOTES.md#moving-the-samples-to-the-counter-clock)
and compares the last sample with the last one of the previous tick.
If they differ, the previous level gives the direction.
The number of samples still at that level gives the position of the first sample at the new level.
The edge belongs to the interval ending at that sample.
For example, if the first high sample is at phase 3 of tick 101, the edge is in bin 2 of tick 101.
If it is at phase 0 of tick 101, the edge is in bin 11 of tick 100.
The sampler takes the counter value from six ticks earlier in the first case and seven in the second.
The subtraction wraps modulo 2⁶⁴. Falling edges use the same numbering.

[The edge proof](../fpga/lean/TsSpec/Edge.lean) works in sample intervals.
With transitions at least twelve intervals apart there is at most one change in a window.
Each rising transition gives one hit in the correct bin. The window argument covers both directions.
A sample taken just as the input changes may resolve either way.
For this case the proof assumes that the input starts low for at least two samples,
transitions are at least fourteen intervals apart and at most one sample next to each transition
is wrong. The rising hit then moves by at most one sample, even across a tick boundary.
These bounds assume ordered samples. Actual bin widths vary.

A pulse shorter than one tick can fall between successive final samples and be missed altogether.

`ts_capture` holds one complete record per channel until the 100 MHz side accepts it.
`ts_fifo` accepts at most one record per system clock. It starts at channel 0 and
searches in round-robin order, starting just after the last channel it accepted.
The starting point holds while idle or full. Reset, CLEAR and clock resynchronisation restart the search at 0.
Once the system side sees a request, at most 20 other records can enter the FIFO
before it in uninterrupted service, even if those channels keep requesting.
At insertion there can be at most 63 older records ahead of it.
These bounds count insertions and pops. A full FIFO can stall indefinitely if the reader stops.
A further selected edge on a busy channel increments its missed count.
Allow several 10 ns system clocks between selected edges for the round trip, and longer if other inputs are busy.
These inputs are meant for PPS and other slow signals.

A four-bit Gray counter crosses each channel’s misses to the system side.
It advances at most once per 400 MHz clock. The system side samples every 10 ns and adds the difference modulo 16 to the byte in `MISSED`.
The timing constraints bound the Gray bit delays to less than one fast period.
This leaves room for synchroniser latency and several increments between samples.
The count still wraps after 256 misses. A zero difference cannot exclude a wrap.

## Accuracy and calibration

Each channel samples the input twelve times per 2.5 ns period. The intervals
between consecutive sampling instants are **bins**. Their nominal width is
about 208 ps. Different routes to the samplers make the bins unequal.
A delay common to all samplers shifts the whole set of bins together.
A difference in that delay between two inputs contributes to **skew**.

### Bin calibration

The FPGA uses one table per channel to correct for unequal bin widths.
The table in `channelN/bin_centers` gives the centre of each bin in decimal nanoseconds from the start of the 2.5 ns period.
The driver discovers each array's name, length and support for automatic calibration.
Once the counter clock has locked, the driver restores the defaults of every channel and then calibrates each in turn before registering the PTP clock.
If a burst fails or never ends, the driver warns and the FPGA keeps equal bins (`2.5 × (k + ½) / B` ns for bin k of B). The clock is still registered.
Loss of the counter clock prevents registration.
After that first pass the driver requests calibration only on demand.

[Requesting bin calibration](install.md#bin-calibration) switches a gated ring oscillator onto the selected channel just before its input branches to the samplers.
Only a disabled channel can be selected.
The oscillator feeds the same samplers as the input, including on channel 20 and on channels 16–19.
The reference pins continue to feed the clock controller and PLL throughout.
Other channels keep timestamping.

The edges of the oscillator drift through the phases of the counter clock.
Assuming that they sample all phases uniformly, the number of rising edges in each bin is proportional to its width (code density).
The FPGA counts them for 65536 system clocks (655.36 µs), before the channel divider, without using the event FIFO.
It allows time for the samplers to settle at each change of input and stops the oscillator even if the counter clock stops.
The FPGA rejects a failed burst or a total outside 4096–524287 edges.
A failure leaves the old table in place.
If calibration times out while the hardware is still busy, enabling that channel returns `-EBUSY` until the hardware releases it.
For a bin containing `n` of `N` edges, with `s` edges in all preceding bins, its centre is `2.5 × (s + n/2) / N` ns.
An empty bin has zero measured width, so its centre is the boundary after the preceding bins.
Consecutive empty bins share that boundary. If a centre rounds to the end of the tick,
the FPGA uses the last representable value inside it, 2.5 ns minus 2⁻³² ns.
Readback preserves these Q32 positions. Ten decimal places suffice to recover every value on writeback.

On the 100 MHz system clock, [the table unit](../fpga/src/ts_centers.sv)
calculates the positions and their unsigned Q16 fractions with a shared
divider. It writes a private bank, then switches the channel to that bank
in one cycle. Reset and DEFAULT select the equal positions in ROM.
Reading EVT looks up the raw FIFO head in the bank active just before
the read, even for an observation pending when capture stopped. A table
switch on that edge affects the next read. The lookup rounds the
fraction to nearest, ties up, saturating at 65535 to keep the original tick.

The driver applies the clock's current rate to the tick and fraction, subtracts the scaled skew, then rounds to the nearest nanosecond for Linux PTP.

A tie rounds to the later nanosecond. With the [fractional PTP patch](install.md#reading-timestamps),
`PTP_TIMESTAMP_FRAC` gives a signed correction in units of 2⁻³² ns to add to that same rounded value.
The driver preserves the fractional part of the anchor when changing the rate.
An event waiting in the FIFO uses the table, rate and anchor current when the driver processes it.
Counter snapshots, cross-timestamps and the periodic output use no bin correction.
On the earlier four-phase design, [temperature sensitivity](NOTES.md#temperature-sensitivity-of-bin-centres) was small
over the range measured. This establishes repeatability over that range.
Absolute accuracy requires an independent reference.

### Skew calibration

Skew is the systematic difference between the times two inputs report for the same edge.
It depends on routing and can change when the FPGA image is rebuilt.
Differences in the routes to the phase-0 samplers can amount to several nanoseconds.
The internal oscillator enters after the signal has travelled from the pin to the calibration switch.
Bin calibration therefore cannot measure the skew caused by that part of the input path.

Quartus's timing models give an earliest and a latest delay for each input, which
`build-info.json` lists for each model. The two are often a nanosecond or more apart, so
they give only a rough idea of the skew between two inputs. They also exclude external
circuitry, board traces and cables. An accurate correction has to be measured.

The [calibration program](../calibrate/README.md) sends the oscillator through a divider.
One register drives JP2 pin 40 and the internal input of channel 20.
The jumper returns that edge to each input in turn. Subtracting the mean
delay for a reference input cancels the delay through the output and jumper
and the internal delay to channel 20. Neither the system nor the counter
clock retimes the edge, so the measurement works with the onboard reference.

The divider toggles after 65536 ring cycles, then preloads an eight-bit
pseudorandom value from 1 to 255 into the counter for each half-period.
Varying the interval reduces the risk of sampling the same few phases.
Fixed mode always counts 65536 cycles per half-period for comparison.
The [source control](interface.md#skew-source) reserves the oscillator
until released. With the output off, channel 20 again observes the Ethernet PHC.

The driver [accepts a skew per channel](install.md#input-skew), initially zero.
For both edge directions it adds the fraction times the current tick period
divided by 65536 and subtracts the skew scaled by the current period
divided by the nominal period. It rounds each signed contribution down
in units of 2⁻³² ns. The signed offset can extend beyond either end of
the tick. Only the final timestamp is rounded to whole nanoseconds.
To find it, [measure the relative delays](../plan/skew-calibration.md#measuring-skew)
using an edge common to the inputs.

## Clocking and 10 MHz references

Pins 1 and 3 of each header are 10 MHz reference inputs.
The hardware gives them two types in `REFINFO`: pin 1 is an external input, for a reference that may come and go, and pin 3 is an oscillator input, for an oscillator that runs whenever it is fitted.
In `fpga/src/tsclk.sv`, these four pins are references 1 to 4: JP1 pin 1, JP1 pin 3, JP2 pin 1 and JP2 pin 3.
Reference 0 is the onboard 50 MHz oscillator divided by 5, which is always there so nothing needs to be connected to the headers.

None of these pins reaches the counter PLL directly: pin 3 has no route to any PLL, and JP1 pin 1 reaches only the base design's system PLL.
The counter PLL therefore takes its reference through a clock multiplexer in the FPGA fabric over ordinary routing.
Jitter on this path contributes to timestamp uncertainty. Bin calibration cannot remove it.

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
During normal operation the 100 MHz system domain and the 50 MHz controller both sample the PLL lock signal through two registers.
A loss seen by either monitor sets the sticky `STATUS[3]` bit, even if lock returns before the [driver](#linux-driver) reads it.
A low pulse between sampling edges can escape both monitors.
The checks depend on the PLL indicating loss soon enough for a status read to catch it before software accepts an affected timestamp.
Neither the lock bit nor the presence measurement guarantees that the reference frequency is accurate.
Reads of `NOW_LO` cannot stall the bus for long: if the counter clock domain does not answer within 2.56 us, `ts_snapshot` returns zero in both words and sets `STATUS.NOW_FAILED`. Every tick value is valid on success.

The four 10 MHz inputs also feed channels 16 to 19, each through a divider.
Each divider selects the first matching edge and then every Nth matching edge, with both directions sharing the same count.
The driver writes `CHSEL` then `DIV` with N − 1 while the channel is idle.
The `ref_rate` parameter defaults to 1 Hz.

These channels measure each 10 MHz input against the counter; on whichever input is currently clocking the counter, the intervals come out exact.

## Register map

The registers sit on the lightweight HPS-to-FPGA bridge at `0x2001_1000` and span 256 bytes.
All registers are 32-bit little-endian.
Every access must be a single 32-bit read or write, because reading `EVT` pops an event from the FIFO and reading `NOW_LO` takes a counter snapshot.

Platform Designer exports an AXI4-Lite port with local byte addresses.
The adapter holds one read and one write. It can accept write data or
address first. A complete pair goes before a waiting read unless that
read has already started. A stalled NOW_LO keeps the port until the
snapshot arrives or times out. The adapter saves the registered reply,
so delaying its delivery cannot pop a second event or restart a snapshot.

Offsets below are hexadecimal bytes. The [interface specification](interface.md) gives the access, reset and timing rules.

| Offset | Register | Access | Fields |
|---|---|---|---|
| 00 | ID | R | 0x4D435431 (MCT1) |
| 04 | INFO | R | 7:0 channels, 15:8 log₂ FIFO depth, 19:16 external reference count, 20 falling edges, 21 periodic output, 22 calibration, 23 skew source |
| 08 | FREQ | R | Nominal counter frequency in Hz, 1 to 2³² − 1 |
| 0C | STATUS | R | 0 LOCKED, 1 SWITCHING, 2 SWITCH_FAIL, 3 LOCK_LOST, 6:4 active reference, 7 NOW_FAILED, 8 MEASURED, 9 RESET, 28:16 FIFO level |
| 10 | CTRL | RW | 0 interrupt enable |
| 14 | CLEAR | W | 0 clear queue, accounting and sticky faults |
| 18 | ENABLE | RW | Rising edge mask |
| 1C | INTERNAL | R | Mask of channels internal to the device |
| 20 | NOW_LO | R | Take snapshot, return low word |
| 24 | NOW_HI | R | High word of that snapshot |
| 28 | EVT | R | 31 valid, 30 falling, 23:16 channel, 15:0 unsigned Q16 fraction of tick |
| 2C | EVT_LO | R | Low word of popped tick |
| 30 | EVT_HI | R | High word of popped tick |
| 34 | CLKSEL | RW | 2:0 requested reference |
| 38 | REFOK | R | Bit k − 1 indicates reference k present |
| 3C | FALLING | RW | Falling edge mask |
| 40–5C | MISSED | R | Eight words, four wrapping byte counters per word |
| 60 | REFINFO | R | One byte per external reference |
| 64 | REFFREQ | R | Common nominal external reference frequency in Hz |
| 68 | DIVMASK | R | Mask of channels with a divider |
| 6C | PEROUT | RW | Output control and status |
| 70, 74 | TARGET_LO, TARGET_HI | RW | Output target, low word first |
| 78, 7C | WIDTH_LO, WIDTH_HI | RW | Pulse width, low word first |
| 80 | VERSION | R | 31:16 major, 15:0 minor, 0x00000003 with skew source, otherwise 0x00000002 |
| 84 | IDLE | R | Mask of channels acknowledged disabled |
| 88 | UNCERTAIN | R | Mask of channels whose missed counts may be incomplete |
| 8C | CHSEL | RW | 4:0 channel for CHINFO, DIV and calibration array |
| 90 | CHINFO | R | 15:0 array length, 16 automatic calibration |
| 94 | DIV | RW | 23:0 divisor minus one for CHSEL |
| 98 | CAL | RW | 4:0 channel, 8 START, 9 BUSY, 10 DONE, 11 DEFAULT, 12 REPLACE |
| 9C | CALBIN | RW | 15:0 array index for CAL_LO, CAL_HI and CAL_COUNT |
| A0 | CAL_COUNT | R | Number of calibration edges in the selected bin |
| A4, A8 | CAL_LO, CAL_HI | RW | Active value on read, staging on write, Q32 ns |
| AC–B8 | CAL_NAME0..3 | R | Calibration name, NUL padded, low byte first |
| BC | SKEW | RW | 0 enable skew source on the last channel, 1 fixed divider |

On this board `INFO` describes 21 channels, a 64-entry FIFO and four external references.
All channels support falling edges and twelve-bin calibration. Channel 20 is internal.
Channels 16 through 19 have dividers. The reference frequency is 10 MHz.
`PEROUT` controls one pulse at a time. See [the control bits](interface.md#periodic-output).

A change of edge selection clears both masks for the channel first. The driver waits for `IDLE`,
reads `MISSED`, snapshots `NOW` and then enables the requested edges.
It filters disabled channels, unselected directions and ticks earlier than this snapshot.
The driver holds a lock across `EVT`, both halves of the latched tick and the final `STATUS` check.
An empty `EVT` leaves the latch alone. A reset invalidates the entire operation.

The interrupt is level-triggered on GIC SPI 49, the first FPGA-to-SoC interrupt line.
It stays high while `CTRL[0]` is set and either the FIFO holds an event or the periodic output's interrupt is pending (`PEROUT`'s `IE` and `PEND` both set).
Reading `EVT` until bit 31 is `0`, and clearing `PEND`, lowers the interrupt.
The driver reads at most twice the FIFO depth per interrupt, capped at 128 records. Any remaining records keep the interrupt asserted.
Because the bridge posts writes, read `STATUS` back before relying on a write having taken effect.

The device tree node in `board/de25-nano/overlay/mctc.dtso` (with binding `kernel/binding/jclark,mctc.yaml`) is:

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
   It writes the target (`TARGET`) and pulse width (`WIDTH`), and arms the output.
2. When the counter reaches the target, the output goes high.
   It goes low when the counter reaches `target + width`.
   Each arming produces one pulse and disarms itself when it fires.
3. The start of the pulse sets `PEND`, which raises the interrupt.
   The driver clears `PEND` and then arms the next edge.
   The output uses no timestamp channel and no FIFO entry.

Every edge is computed from the MCTC clock's time, never from the previous edge.
Edges therefore fall at `start + k * period` in clock time: rounding error on one edge does not carry into the next, and the output cannot drift from the clock.
On a time step the driver cancels the old edge before taking the new anchor.
On a rate change it leaves an already armed edge alone if it is less than 100 µs away.
A 100 ppm frequency change over 100 µs corresponds to 10 ns.

The periodic output has the following limits and properties:

- The output changes only on the 400 MHz counter clock, so edges lie on a 2.5 ns grid.
  The driver rounds to the nearest grid point, within 1.25 ns of the requested time.
  Comparisons are pipelined against a second counter running three clocks ahead, so the output register changes on the exact clock edge that loads the target into the main counter.
- Periods start at 1 ms, and both the pulse width and the gap after it must be at least 100 ns.
  Without a width in the request, the pulse is half the period.
- The driver arms an edge only if it is at least 100 us in the future.
  If the driver is too late for an edge, it skips and logs that edge and arms the next one; a late edge is never emitted.
  The driver arms the next edge according to the output's state (`ARM` clear), which it checks on the output's interrupt and once per second on a timer, so the timer alone would keep the output going.
- A start time in the past is not an error: the first pulse is the next future edge on the same period grid.
- The output's edges are not timestamped inside the FPGA.
  To see them on the same scale as the external inputs, connect JP2 pin 6 to an input (see [Measuring outputs against inputs](../board/de25-nano/doc/wiring.md#measuring-outputs-against-inputs)).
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
It checks each captured value against readings taken just before and just after the trigger.
The driver reads each counter's four words from high to low. If the [hub updates a snapshot](../fpga/lean/altera/hps-assumptions.md#cross-timestamps) during readout, the last word contains the new low 16 bits.
Those bits identify at most one value in a range spanning fewer than 65,536 ticks.
Both cross-timestamp operations can return `-EAGAIN` if a delay stretches either bracket to 65,536 ticks or more (about 164 µs at 400 MHz).

`PTP_SYS_OFFSET_PRECISE` returns the pair using the PHC mapping.
If the PHC mapping changes during capture, the driver retries up to twice, then returns `-EAGAIN`.
`PTP_SYS_OFFSET_PRECISE_CYCLES` returns the same pair with the counter in cycles, so a mapping change requires no retry.
One call takes about 0.4 ms, almost all of it spent on MDIO reads.

When the counter runs on reference 0, the MCTC counter and the SoC system counter run from the same onboard 50 MHz oscillator, so their difference stays constant and successive cross-timestamps agree to a count or two.
On a 10 MHz reference input, the two clocks have different rates and cross-timestamping measures that difference.

Because this uses `EMAC1`'s hub instead of the Ethernet PHC's timestamp input, it works while the MCTC's inputs are enabled.
By contrast, the Ethernet PHC shares hardware between its cross-timestamp and its external timestamp input, and refuses to cross-timestamp while external timestamping is on.

The `jclark,smtg-mac` device tree property names the MAC to use.
The driver takes that MAC's clocks and resets from its device tree node, and refuses to use a node that is enabled for Ethernet.
Without this property, the MCTC clock still works but has no cross-timestamp support.

The two captures share a trigger. The [hub interface](../fpga/lean/altera/hps-assumptions.md#cross-timestamps) gives no bound on their relative delay.

## Linux driver

The platform module maps the registers and passes its options to `mctc_setup`.
The core checks the register layout, selects the clock and calibrates the inputs
before the platform driver sets up the optional SMTG hub.
The platform module then calls `mctc_register` with its IRQ number and capture provider.
The core registers the clock before requesting the interrupt so that unbind
stops the worker and drains the IRQ before unregistering the clock.
The hub and register mappings stay live until the clock callbacks have finished.

The core in `kernel/driver/mctc_main.c` registers the `jclark MCTC` PTP hardware clock. It supports the following operations.

- one `extts` channel per MCTC channel, delivered from the interrupt handler: rising edges, falling edges or both (`PTP_RISING_EDGE`, `PTP_FALLING_EDGE`; falling only when the hardware says in `INFO[20]` that it can), rising when a request names no edge.
  Linux's event does not say which edge it is, so on a channel that timestamps both a program tells them apart by their times
- one periodic output (`perout`), supporting `PTP_PEROUT_DUTY_CYCLE` and `PTP_PEROUT_PHASE`, when the hardware advertises one in `INFO[21]` (see [Periodic output](#periodic-output))
- `gettimex64` (`PTP_SYS_OFFSET_EXTENDED`) from a `NOW` snapshot bracketed by two system clock readings
- `getcrosststamp` (`PTP_SYS_OFFSET_PRECISE`) via the `EMAC1` SMTG hub
- `getcyclesx64` (`PTP_SYS_OFFSET_EXTENDED_CYCLES`) and `getcrosscycles` (`PTP_SYS_OFFSET_PRECISE_CYCLES`), the same two reads of the counter converted at the nominal rate from `FREQ`, truncated to whole nanoseconds, with no anchor or rate adjustment.
  These are the clock's free-running cycles: no `settime`, `adjtime` or `adjfine` changes them.
  Linux builds virtual clocks on them, so the MCTC clock stays adjustable while virtual clocks exist.
  Cycles count from zero when the core image loads
- software `settime`, `adjtime` and `adjfine`, initialized to the Linux system time when the driver loads

The two precise operations are available only with a capture provider.
It can sleep while acquiring a pair of readings. The core checks the clock
mapping on return and retries a time capture if the mapping changed.
Optional interrupt masking and rearming run under the IRQ lock. The
DE25-Nano uses a level interrupt and needs neither operation.

The driver has no programmable pins: the channel number in an `extts` request is the MCTC channel, and periodic output 0 is JP2 pin 6.

It reads the channel count, internal channel mask and tick frequency from `INFO`, `INTERNAL` and `FREQ`.
It requires a 256-byte mapping, ID `MCT1` and interface version 0.2 or 0.3.
The driver supports counter rates from 1 MHz through 1 GHz and up to 128 signed Q32 values per channel.
These limits bound the Q32 arithmetic and keep each sysfs table within a page.

Before registering the PTP clock, the driver waits for the initial 10 MHz presence measurement to finish and selects the counter reference according to the `clock` module parameter.
With the default `clock=-1`, it picks the first present oscillator input or falls back to reference 0.
With `clock` set to `0` through `4`, it requests that reference and falls back to reference 0 if it cannot be used.
If even reference 0 does not lock, the driver refuses to load.
It then sets the reference channel dividers from `ref_rate` (1 to 1000 Hz dividing 10 MHz exactly, defaulting to 1) and logs which reference the counter is using.

Reset, unexpected switching, loss of lock or snapshot failure invalidates the clock.
The driver checks status after each snapshot and popped event, and once per second.
On failure it disables the channels and output, drops events and returns `-EIO` on time and enable calls until reloaded.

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
