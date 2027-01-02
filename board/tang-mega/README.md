# Tang Mega 138K NEO Dock

The 138C build uses the onboard 50 MHz reference. Eight input-only
lanes share a 100 MHz counter and a 64-entry event FIFO. One periodic
output uses the 10 ns counter grid. Each channel supports both edges,
a manual 14-entry bin table and software skew. MCTC 0.3 adds an internal
reference on channel 8.
There is no automatic calibration source or external clock selection.

## Wiring

Keep J9 and J14 clear until the running **and boot** images are known
to be input-only on the eight shared nets. A volatile load leaves flash unchanged.
The diagnostic and pad fixtures can drive these pins. Disconnect any
expansion modules using the same nets. Use 3.3 V logic on Dock 31005.
J9 pins 3 and 4 are grounds. Pins 1 and 2 are power.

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

J13 pin 40 (C18) drives PEROUT. J13 pin 12 is ground.
Leave pin 38 (E19) free for reference experiments. J14 pin 14 (W21)
is a dedicated **output**, even when idle. The ninth sampler reads
that pad. Never connect an external source to it. J14 pin 12 is
ground, pin 11 is **5 V**.

J14 is an unpopulated footprint on the standard Dock. Its pin numbers
identify shared nets. Use the fitted J9 sockets for capture.

The two PMOD connectors each offer eight signals and two grounds.
J8 shares all eight signals with the camera and J14 pins 21–28.
Neither 40-pin footprint adds a second ground beyond pin 12.
J13 has 38 non-supply positions before reserving two for PEROUT
and the reference. J14 has 38 before the eight J9, eight J8 and
one source positions. The configurable links at 29 and 30 can also
tie positions to another signal or a supply. These counts describe
positions, not independent short-return signal paths. The build
keeps the eight J9 lanes. Simultaneous capture on a second PMOD
would need separate qualification with the camera disconnected.

The 138C PLL needs at least 19 MHz at CLKIN and its phase detector
(Gowin DS1239E, table 3-18). The planned 10 MHz, 3.3 V CMOS square
wave therefore cannot drive the PLL directly. The current image uses
only the onboard clock. Leave the proposed reference input disconnected.

## 10 MHz trial

The separate [SRAM trial](test/ref10.py) uses a single 10 MHz, 3.3 V
CMOS square wave. There is no fallback. Run the following in the build
environment from the repository root. Use the printed project path
as an argument to the last command to repeat the checks. The trial has
a separate bench.json and cannot be packaged by the release script.

```sh
fpga/lean/check-rtl.sh DoubleEdge
iverilog -g2012 -s double_tb -o build/double_tb board/tang-mega/test/{dock_double,double_tb}.sv
vvp build/double_tb
python3 -B board/tang-mega/test/ref10.py
```

Use volatile recovery below with the checked trial file. Verify the
build ID in BAR0 before wiring. Face the component side with the PCIe
contacts down and switches on the right. J13 is the lower 40-pin header.
Pin 1 is at its upper right. With the source off, connect ground to
pin 12 (bottom row, sixth from right) then signal to pin 38 (bottom
row, second from left). Pin 11 directly above ground is **5 V**.
Use a short return. Leave J13 pin 40 free unless looping PEROUT
to an input. Turn the source off and disconnect before any reload.

The [doubler](test/dock_double.sv) starts a pulse on each input
transition. A three-stage delay clocked at 100 MHz ends it. Gowin
synthesis can trace the delay clock to CLKIN and warn CK3000. Inspect
the XOR, its direct input, the three delay registers and the routed
20 MHz constraint at CLKIN. The PLL multiplies by 35. The [model](../../fpga/lean/TsSpec/Micro/DoubleEdge.lean)
covers the digital pulses after synchronization. The pulse-width
estimate uses correlated delay corners. Neither establishes input jitter
or metastability margin. Each half-cycle of the source becomes one
PLL period. Unequal high and low times add alternating period error,
even with a perfectly stable input frequency. Check duty, jitter and
the 1 ns maximum PLL input period jitter in DS1239E table 3-18.

With the source enabled, check LOCKED and counter progress before
binding. Use an independent clock to check tracking and stop the
source with clients idle to check loss. For a separate loopback test
jumper J13 pin 40 to J9 pin 11 (channel 0). Run `phc /dev/ptpN single` on the bound idle clock. This tests
channel 0 and both pulse edges. Loopback shares the clock and cannot
establish its absolute rate or jitter.

The separate [input fit](test/fit_input.py) explores a free-running
sampler with an additional lane for the 10 MHz signal. Run
`python3 -B board/tang-mega/test/fit_input.py` in the build environment.
It places the reference at J13 pin 38, PEROUT at pin 40 and skew feedback
at pin 14 on **J13**. It checks routing only. Never load its output.
It contains no time conversion for the reference. The released bench
builds still use W21 for skew and cannot expose that signal on J13.

## Sampler

[The clock module](clock.sv) takes a 50 MHz reference and an independent
system clock. The PLL supplies 700 MHz for double data rate sampling.
CLKDIV divides by seven for the 100 MHz counter. Loss of PLL lock clears
the startup sequence asynchronously. After four system clock edges with
lock, the divider and lanes leave reset. Four more edges enable the PLL
output. All lanes must see reset released before the first sampling edge.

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

For a checked image in SRAM, with the headers clear and the function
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
checks every row and attempts rollback on error. After an interruption
rebind and repeat restore from a known good file. Start clients only
on success and after setting the time.

Before upgrade or removal, stop clients and unload with
`sudo modprobe -r ptp_jclark_mctc_pci`. Check that both modules
are gone. Install a higher revision or use
`sudo apt remove jclark-mctc-pci-dkms`. The package never writes flash.
For an idle test system, [test/restore.sh](test/restore.sh) takes the BDF
in the unpacked release directory and exercises rebind and rollback.

For volatile recovery keep the shared connectors empty. Verify the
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
can bring back an unsafe flash image. Keep the headers clear.

## Guided calibration

Use `./mctc-skew --dry-run tang-mega-138k` with no hardware.
The current physical workflow requires an added J14 header. Skip
this procedure on the standard Dock. With a fitted header, verify
the running and boot images first. Leave J9 and J8 empty. The program guides
a female-to-female jumper from J14 pin 14 to J14 pins 1–8. Pin 11
is **5 V**. Never short the output to a supply or ground. The
corrections include the path from J14. Check delays independently
if moving signals to J9.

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
for comparison with the default variable divider. The offline reader
checks the build and active tables, masks MSI and reads nominal Q16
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

The eight-channel bench checks MCTC 0.2. The nine-channel bench
checks the production MCTC 0.3 capabilities. Both reject START. A separate 17-channel stress
case includes a simulated calibration switch. The benches feed the
output pulse back through simulated inputs. The physical design
connects each pad directly to its IDES14 cell. Gowin rejects a
fabric switch between the buffer and IDES14 (CK0013). The switch
cannot supply automatic bin measurements on these pads.

For a check of one channel, copy [test/bins.py](test/bins.py) into
the unpacked release directory, build the native helper there and run
`sudo python3 bins.py "$BDF"` on an idle card. Channel 8 needs no jumper.
For an external channel, connect pin 14 to its J14 input as above and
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
edges on channel 8 across restarts without a jumper.

Gowin reports the 700 MHz clock and uses general routing from V22 to
the PLL. The timing report omits paths inside IDES14. Digital tests
and routed connectivity cannot establish physical bin widths, absolute
input delays, jitter or PEROUT accuracy. These require an independent
signal and measurement after startup and relock.

For all 28 input pairs use an independent 3.3 V square wave split
eight ways with the calibration jumper removed. Use an idle onboard
build with the same configuration and helper as offline calibration.
Copy [test/pairs.py](test/pairs.py) into the unpacked release. Capture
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
on channel 8 alone, use `capture` with `--internal` and no jumper.
