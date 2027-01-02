# Tang Mega 138K NEO Dock

For the [OSIDES64 image](osides/README.md), use its separate wiring
and calibration instructions. It uses pins 5, 7, 9 and 11 on both
PMOD sockets and J13 pins 2, 4, 6 and 8. The early loopback image
drives J9 pin 5.
The wiring below applies to the regular 14-bin image.

The 138C uses its onboard 50 MHz oscillator for continuous 700 MHz
DDR sampling and a common 100 MHz counter. Eight J9 inputs and two
prescaled J13 inputs share a 64-entry FIFO. A dedicated calibration
output feeds channel 10 through the same pad. Each lane has a manual
14-entry bin table and software skew. PEROUT uses a 10 ns grid.

## Wiring

Keep J9, J13 and J14 clear until you identify both the running and
boot images. The diagnostic and pad fixtures can drive timestamp pins.
Older images can drive J14 pin 14. Disconnect expansion modules using
the same nets. For a powered SRAM reload, check the current,
replacement and boot images against the wiring. A 10 MHz source on
pin 38 and a jumper from 40 to 16 can stay connected if 38 and 16
remain inputs and 40 remains PEROUT. These are ordinary GPIOs.
During normal programming their outputs are high impedance (Gowin
UG704, Edit Mode). Disconnect conflicting sources before changing
pin functions.
Use 3.3 V CMOS signals on Dock 31005.

J9 is PMOD0, the left of the two black horizontal sockets along the
top edge with the PCIe contacts down. Pins 11 and 12 are at the
LAN end. J9 pins 3 and 4 are grounds. Pins 1 and 2 are power. J14 is an
unpopulated footprint sharing the eight J9 signals. Use the fitted
J9 sockets. Channels 0–7 support rising, falling or both edges.

| Channel | J9 pin | FPGA pin | Shared J14 pin |
|---|---|---|---|
| 0 | 11 | P19 | 2 |
| 1 | 12 | R19 | 1 |
| 2 | 9 | T21 | 4 |
| 3 | 10 | U21 | 3 |
| 4 | 7 | P16 | 6 |
| 5 | 8 | R17 | 5 |
| 6 | 5 | R18 | 8 |
| 7 | 6 | T18 | 7 |

With the PCIe contacts down and switches on the right, J13 is the
lower double row. Pin 1 is at the upper right. The bottom row has
even numbers increasing to the left. **Never drive pins 14 or 40.**
Pin 11 directly above ground is **5 V**.

| J13 pin | FPGA pin | Direction | Function |
|---|---|---|---|
| 12 | — | Ground | Signal return |
| 14 | A15 | Output | Calibration source with channel 10 readback |
| 16 | B20 | Input | 10 MHz channel 9 |
| 38 | E19 | Input | 10 MHz channel 8 |
| 40 | C18 | Output | PEROUT |

Connect ground first with the source off. Keep the return short.
J13 has only one ground. For two sources use a common low-impedance
return and check ringing at both pins. Pin 16 adds a second sampler
close to the return. Further J13 pins would share that return.
J8 shares its signals with the camera and J14 pins 21–28.
The fit covers two oscillator channels. Electrical performance with
both sources connected requires separate measurement.

## 10 MHz measurements

The PHC stays on the local timebase. A 10 MHz square wave on either
oscillator input supplies events only. NREF, REFINFO and REFFREQ are
zero and DIVMASK is 0x300. Both inputs default to one timestamp per
10,000,000 rising edges. The following sets channel 8 to 1 kHz and
channel 9 to 1 Hz on the bound, idle device.

```sh
dev=/sys/bus/pci/devices/$BDF
echo 10000 | sudo tee "$dev/channel8/prescaler"
echo 10000000 | sudo tee "$dev/channel9/prescaler"
cat "$dev"/channel{8,9}/prescaler
```

Request rising edges through PTP_EXTTS_REQUEST2. Each stream retains
the original tick and calibrated fraction of the first rising edge
after enable and every Nth rising edge thereafter. A stopped source
pauses its countdown. Disable and re-enable to restart the phase.
Disable before changing N. Reserve N = 1 for a slow calibration or loopback source
with the 10 MHz source disconnected. A rebind restores both defaults.
Phase starts independently of GPS. Compare changes in phase against
simultaneous PPS and use the PPS interval to estimate local rate error.
The missed counters cover selected events only.

On an idle PHC, run [measure.py](test/measure.py) with the first
oscillator on pin 38. Add `--pps 0` for GPS PPS on J9 pin 11 and
`--b 1` or `--b 1000` for a second oscillator on J13 pin 16.
Use `--fractional` with a fractional PTP kernel. Stop PHC discipline
during the run. Each example restores the previous divisors on exit.

```sh
sudo python3 measure.py "$BDF" --a 1 --seconds 30 --save slow.json
sudo python3 measure.py "$BDF" --a 1000 --seconds 30 --save fast.json
sudo python3 measure.py "$BDF" --pps 0 --a 1 --b 1000 --seconds 30
sudo python3 measure.py "$BDF" --pps 0 --a 1000 --b 1 --seconds 30
```

The file retains integer Q32 nanoseconds, including on failure of
an interval check. Without fractional support the low 32 bits are
zero. The reference is PPS when present and channel 8 otherwise.
Phase is event time minus reference time, sampled once per reference
second using a fixed number of edges after the initial pairing.
Positive drift means progressively later edges. The reference interval
sets the nanosecond scale. With PPS, subtract the two reported drifts
to compare the oscillators. Inspect the kernel log for missed events.

The sample count allows for a 0.2% difference from the host clock and
one partial period. The check rejects deviations of 50 ns or more
from the median interval.
A missing or extra 10 MHz edge changes a divided interval by about
100 ns. Noise or a change of frequency can also trip the check, and
compensating errors can escape it. Verify counts against independent
stimulus. During a separate stop and return trial, save the raw events
and check continuity on the unaffected channels. Expect the gap to
fail the interval check on the stopped channel.

Run `phc /dev/ptpN pps` with an external instrument on J13 pin 40
to measure 1 PPS with 100 ms high time under register load. The test
sets the PHC and exercises its rate controls before starting PEROUT.
For a simultaneous test leave the 10 MHz source on J13 pins 38 and 12.
Remove any source from pin 16. Connect one jumper from J13 pin 40
to J13 pin 16 on the same row. Pin 40 is next to 38 and pin 16 is two
places left of ground. Leave the output on pin 14 clear.

```sh
sudo python3 measure.py "$BDF" --a 1 --loopback --seconds 10
sudo python3 measure.py "$BDF" --a 1000 --loopback --seconds 10
```

This drives 1 PPS with 100 ms high time and temporarily bypasses
division on channel 9. It checks the number of rising edges, their
timestamps within 30 ns of the PHC targets and silence at the next
target after cancellation. Channel 8 remains the phase reference
unless GPS PPS is connected and selected. Remove the jumper before
reconnecting a second oscillator.

To capture both polarities instead, disconnect the other signals and
move the jumper to J13 pin 40 and J9 pin 11 (channel 0). Run
`phc /dev/ptpN single` on the bound idle clock. Loopback shares the
oscillator. Use a separate time interval counter for absolute rate
and jitter.

## Sampler

[The clock module](clock.sv) takes a 50 MHz reference and an independent
system clock. The PLL supplies 700 MHz for double data rate sampling.
CLKDIV divides by seven for the 100 MHz counter. The PLL uses the
largest internal loop filter capacitor (C2, `LPF_CAP=2'b10`, Gowin
UG306). The default C0 setting can produce a repeating variation in
sampling time across four counter ticks. The netlist check requires
C2. The divider ratios and nominal sample spacing stay the same.

Loss of PLL lock clears the startup sequence asynchronously. After
four system clock edges with lock, the divider and lanes leave reset.
Four more edges enable the PLL output. All lanes must see reset
released before the first sampling edge.

[Each lane](ides14.sv) uses IDES14 with CALIB low. The last four samples
of one word and the first ten of the next form one counter tick. At the
receiving edge the counter still holds that tick plus two. The decoder
needs the following tick's first sample to close bin 13. One transition
produces a hit. Multiple transitions flag ambiguity and produce no hit.
For one timestamp per edge, allow at least a full tick between resolved
transitions. The nominal sample spacing is 714 ps.

A lane discards its first five words after reset. The next two words
can produce the first hit. A stopped clock can leave a hit registered.
Reset masks it until the pipeline has refilled, including the first
counter edge after relock.

## PCIe register access

Gowin's controller presents PCIe packets to the [endpoint](dock_endpoint.sv).
[The bridge generator](bridge.py) uses Migen, LitePCIe and LiteX to
produce Verilog that translates requests into AXI4-Lite transfers and
constructs read completions. Linux accesses the clock directly through
BAR0 and one MSI vector. There is no DMA engine or dependency on the
LitePCIe Linux driver.

Use aligned 32-bit reads and writes. A request must fit in one beat with
a three- or four-word memory header, one data word for writes, no errors
and both packet boundaries. The receiver rejects malformed framing,
other lengths, poison, digests, tags wider than eight bits, processing
hints and address translation. These requests can time out. The hard controller
must report the matching BAR and the host must use a 1 MiB BAR0.
Partial accesses, misaligned addresses, other BARs and high offsets go
to an inert page. Such writes have no effect and reads return zero.
The bridge keeps the low address bits needed for the completion.

| BAR0 offset | Register |
|---|---|
| 0x000–0x0ff | [MCTC 0.2 or 0.3](../../doc/interface.md) |
| 0x100 | Transport signature `MSI1` (0x4d534931) |
| 0x104 | Transport revision 1 |
| 0x108 | Write bit 0 to arm or clear it to mask. Read bit 0 for armed and bit 1 for busy |
| 0x110–0x11c | Four read-only words of the build ID, most significant word first |

Each message consumes one arm. Acknowledgement releases the busy flag.
A rearm during transmission remains effective when acknowledgement
arrives. The host must flush posted control writes with a read before
leaving the interrupt lock. The register clock must continue to run if the
sampler stops. The controller uses Gowin’s default
vendor ID with a local development device number, `22c2:4d43`.
Both initialization sequences use this value. The number distinguishes
this design from the `22c2:1100` example and old fixtures on the bench.
It has no allocation. Do not use it for automatic binding or distribution.

## Building the image

Use Gowin 1.9.12.04 with `GOWIN_IDE` set to the IDE directory and
`GOWIN` set to an executable that runs its arguments in the licensed
environment. Set `SIPEED_138K` to the external 138K example directory
with `pcie_gen2(5G)`, late reference replay and `tools/csr_rom.py`.
Set `LITEX_PYTHON` as described under [Verification](#verification).

Run `board/tang-mega/build.sh` from the repository root. The build
creates a fresh project in `build/tang-mega/138c`. It verifies the SerDes
ROM, regenerates the sources and checks the silicon revision, pin
directions, clocks and timing. The routed SDF checks cover reset release,
clock and data wiring, held transfers, Gray skew and the relative
PEROUT notification delay at three correlated corners.

Use only the file named alongside the final SHA-256 on successful exit.
Keep `manifest.json` with it. Each build generates a new ID even with
unchanged sources, since routing affects calibration. A failed run may
still have a bitstream. Do not use it. The ID distinguishes builds but
does not authenticate the file. Verify its digest separately.

## Linux attachment

Use `make -C kernel/driver MCTC_PCI=y` with matching kernel headers.
This builds `ptp_jclark_mctc_core` and `ptp_jclark_mctc_pci` under
`build/kernel/obj`. The default build still selects the platform driver.
The PCI module requires the full domain, bus, slot and function in
`pci_bdf` and the manifest’s 32 lower-case hex digits in `image_id`. There is no
automatic module alias. The module rejects the original demo ID. Confirm the loaded bitstream and
wiring before loading the driver. The two register signatures alone
cannot distinguish fixtures that drive the inputs.

The attachment requires an assigned, non-prefetchable 1 MiB memory
BAR0, bus mastering off, MCT1 version 0.2 or 0.3 and MSI1 revision 1.
It uses one MSI vector and flushes masking and rearming with a read
at 0x108. The core supplies bracketed system offsets. The PCI attachment
has no hardware cross-timestamp provider.

For a checked image in SRAM, with the wiring verified and the function
idle, put the two modules, [test/run.sh](test/run.sh) and the binaries
from `test/bar.c` and `test/phc.c` in one directory. Compile each with
`cc -O2 -Wall -Wextra`, naming the programs `bar` and `phc`. Run
`sudo bash run.sh "$BDF" "$IMAGE_ID"` in that directory. It verifies
the link and identity, changes tables and skew, rebinds, adjusts the PHC,
drives PEROUT while reading the clock, counts MSIs and unloads both
modules. Use only on an idle card without other BAR or PHC users.

## Installation and recovery

Run `board/tang-mega/package.sh PROJECT` with the build environment
above. Use the project directory containing the original manifest.
The command repeats the fit checks, rejects a changed manifest and
prints the local archive name and digest. Keep the digest separately.
Check it before unpacking, then run `sha256sum -c SHA256SUMS` inside
the release. Keep the licensed IP and image local.

Install matching kernel headers, then install the included PCI DKMS
package with `sudo apt install ./jclark-mctc-pci-dkms_*.deb`. It contains
the common and PCI modules. It conflicts with the platform package.
Installation leaves the card unbound. With the verified image running,
set BDF to the full PCI address and IMAGE_ID to the manifest value.

```sh
sudo modprobe ptp_jclark_mctc_pci pci_bdf="$BDF" image_id="$IMAGE_ID"
sudo udevadm settle
readlink -f /dev/ptp_mctc
sudo python3 dock.py restore "$BDF" manifest.json corrections.json
```

On first use, omit restore. Set the tables and skew, then run the same
command with `save` in place of `restore`. Use a separate file for each
physical card, slot, build and wiring. The slot and manifest cannot
detect a card exchanged for another with identical firmware. Stop all
clients before changes. Each rebind starts a new PHC epoch. Restore
checks every row, including the two prescalers, and attempts rollback on error. After an interruption
rebind and repeat restore from a known good file. Start clients only
on success and after setting the time.

Before upgrade or removal, stop clients and unload with
`sudo modprobe -r ptp_jclark_mctc_pci`. Check that both modules
are gone. Install a higher revision or use
`sudo apt remove jclark-mctc-pci-dkms`. The package never writes flash.
For an idle test system, [test/restore.sh](test/restore.sh) takes the BDF
in the unpacked release directory and exercises rebind and rollback.

For volatile recovery check the pin directions as above. Verify the
archive and check the JTAG target with
`openFPGALoader -b tangmega138k --detect`. On a Pi with a dedicated
PCIe controller check the function is its only endpoint, the driver
is absent, the enable count is zero and PCI COMMAND is zero. Remove
the function through its sysfs `remove` file and unbind the dedicated
platform controller from `brcm-pcie`. Load the checked file with
`openFPGALoader -b tangmega138k --write-sram pcie_dma_demo.fs`.
If the load fails leave the controller offline and retry with a
known good release. Rebind the controller, check Gen2 ×1, confirm
the BDF and repeat the module and correction steps. A power cycle
reloads the image from flash. Check that image’s pin directions
before cycling power.

## Guided calibration

Use `./mctc-skew --dry-run tang-mega-138k` with no hardware.
For this build leave J14 empty. Verify the running and boot images.
Disconnect all signals, including both oscillators. Keep one end of
the jumper on J13 pin 14 and move the other to each indicated J9
socket or J13 input. Use a male plug for J9. Use a mating jumper or
adapter for J13. Keep the same wire length and measure any added
adapter delay. Avoid J13 pin 11 (**5 V**), pin 40 and the J9 supplies.

Install the matching manifest and a unique label for this physical
card. Replace `dock1` when exchanging cards. Use the same label
across sessions on the same card.

```sh
python3 -c 'import json; print(json.dumps(dict(unit="dock1", manifest=json.load(open("manifest.json")))))' >dock.json
sudo install -Dm600 dock.json /etc/mctc/dock.json
```

Prefer `sudo ./mctc-skew --bind 127.0.0.1` with fractional PTP.
On a stock kernel, install Python 3, psmisc and a C compiler. Stop
all PHC clients. Use the explicit offline mode only on an idle card
with no other BAR users. Do not reconfigure or remove it during use.

```sh
cc -O2 -Wall -Wextra -shared -fPIC -o mctc-bar.so bar.c
sudo install -Dm755 mctc-bar.so /usr/local/lib/mctc-bar.so
sudo ./mctc-skew --offline-pci --bind 127.0.0.1
```

Open the address printed by the program. Use `--source pcie-fixed`
for comparison with the default variable divider. Both readers bypass the input
prescalers while sampling the slow calibration signal and restore
the previous settings when finished. A forced termination of the
online reader can leave bypass selected. Disable all inputs and
restore both prescalers before reconnecting a 10 MHz source.
The offline reader checks the build and active tables, masks MSI and reads nominal Q16
tick fractions before software skew. PTP provides corrected time
with signed fractional nanoseconds. Both use integer Q32 nanoseconds
for pairing. Stop the program with Ctrl-C after saving. Closing the
browser leaves the card offline. Wait for verified rebind and restore,
then run `sudo ./mctc-skew load FILE`. The Dock checks the card label,
slot, signal path, build and bin tables even with `--force`. Save the
complete set with `dock.py` and reset the PHC time before restarting
clients.

If the UI exits unexpectedly, its parent disables both edges, waits
for idle, turns off the source and restores the driver. If that fails
or the parent also dies, keep clients stopped. Preserve
`/run/mctc-dock-recovery.json` before reboot. With all readers gone,
clear a leftover `mctc-offline` driver override by writing a newline to
`driver_override`. Restore the same verified image and driver using
the recovery procedure. Use the recovery file as the input to
`dock.py restore` and move it aside after successful readback.

## Verification

Run from the repository root. The first command uses Lean, Yosys with
slang and Verilator. The second uses Icarus Verilog and the GW5A models
under `$GOWIN_IDE/simlib/gw5a`. Set `GOWIN_IDE` to the IDE directory.

```sh
fpga/lean/check-rtl.sh SerialStart IdesAlign Serial
board/tang-mega/sim/run.sh
```

The [clocked models](../../fpga/lean/microarchitecture.md#proof-scope)
cover the digital logic. The vendor simulation checks both polarities in
every bin, wraparound and restart. A second bench drives sixteen simulated
lanes with different reset delays. It interrupts a pending hit between
system clock edges and checks alignment again after relock.

For the PCIe checks, set `LITEX_PYTHON` to a Python interpreter with
Migen 0.9.2, LiteX 2026.8 and LitePCIe 2026.8. The bridge uses BSD
2-Clause components. Keep their notices with redistributed builds.
The Gowin tools, simulation models and device IP are external inputs.

```sh
fpga/lean/check-rtl.sh PcieRx PcieRegs Msi
board/tang-mega/sim/pcie.sh
board/tang-mega/sim/prescale.sh
```

The bench sends packets through the generated bridge, the AXI adapter
and the clock core. It checks completion headers and stalls, address
aliasing, table replacement, skew control, a stopped counter, simultaneous
edges, MSI rearm and link reset. Verilator runs the generated RTL with
a digital sampler. That run also injects known bin counts while another
channel captures and checks delivery and miss accounting under FIFO
saturation. Icarus runs the vendor lanes before and after generic
Yosys synthesis. The first Icarus run lowers the generated bridge's
combinational processes to avoid repeated scheduling in zero time.

The eight-channel bench checks MCTC 0.2. The eleven-channel bench
checks MCTC 0.3 with two independent dividers, a signal gap and a
restart. The accelerated capture bench checks the full 10,000 and
10,000,000 counts, retained tick and bin and a forced miss. Both reject START. A separate 17-channel stress
case includes a simulated calibration switch. The benches feed the
output pulse back through simulated inputs. The physical design
connects each pad directly to its IDES14 cell. Gowin rejects a
fabric switch between the buffer and IDES14 (CK0013). The switch
cannot supply automatic bin measurements on these pads.

For unrounded intervals on a stock kernel, stop all clients and build
the native helper in the unpacked release directory. With 10 MHz on
pin 38 and J13 pin 14 clear, run
`sudo python3 intervals.py "$BDF" --save intervals.json`. This uses
exclusive offline access, sets both dividers to 10,000 and records
channel 8 alongside fixed-divider feedback on channel 10. The program
reports the standard deviation of single intervals and of nonoverlapping
four-interval spans on channel 8. Periodic timing error can cancel over
some spans. The report also groups events by counter tick modulo four.
If the source sweeps uniformly through all phases, each group's share
of 40 ns estimates the duration of that tick. Compare the two channels
within a capture. The first event sets the common tick origin, so the
order may rotate between captures. A synchronous source can give uneven
counts even with a uniform clock. These statistics include oscillator
noise. They do not establish precision between channels. Reset the PHC
time after rebind.

For a check of one channel with [bins.py](test/bins.py), build the native
helper in the unpacked release directory and run
`sudo python3 bins.py "$BDF"` on an idle card. Channel 10 needs no jumper.
For an external channel, connect J13 pin 14 to its input as above and
add `--channel N`. The test requires distinct active fractions. It
uses two separate fixed-divider captures. Add `--compare-variable`
to train with varying division and validate with fixed division. It prints a candidate
table without applying it. A good histogram does not establish input
accuracy. [test/offline.py](test/offline.py) exercises interruption
and correction restore from the same directory without a jumper.

The [divider](../../fpga/src/ts_skew_div.sv) uses the PCIe reference,
independent of the onboard oscillator. The sysfs name `ring` selects
varying division and `fixed` selects 65536 source cycles per half
period. Both feed the same I/O buffer. A stopped clock cannot prevent
asynchronous shutdown. With the card idle and bound, run
`sudo python3 board/tang-mega/test/source.py "$BDF"` to check both
edges on channel 10 across restarts without a jumper.

Gowin reports the 700 MHz clock and uses general routing from V22 to
the PLL. The timing report omits paths inside IDES14. Digital tests
and routed connectivity cannot establish physical bin widths, absolute
input delays, jitter or PEROUT accuracy. These require an independent
signal and measurement after startup and relock.

For all 28 input pairs use an independent 3.3 V square wave split
eight ways with the calibration jumper removed. Use an idle onboard
build with the same configuration and helper as offline calibration.
Use [pairs.py](test/pairs.py) in the unpacked release to capture
twice with the same wiring and active corrections.

```sh
sudo python3 pairs.py capture "$BDF" train.json --hz 997
sudo python3 pairs.py capture "$BDF" validate.json --hz 997
sudo python3 pairs.py compare train.json validate.json
```

Set the actual source frequency with `--hz`. The reader rejects lost,
duplicate and incomplete groups. Applied errors use the saved software
skew. Residuals use the mean pair delay for that polarity from training.
Repeat with interchanged cables and after relock. For a reader check
on channel 10 alone, use `capture` with `--internal` and no jumper.
