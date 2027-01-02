# Tang Mega 138K NEO Dock

The 138C build uses the onboard 50 MHz reference. Eight input-only
lanes share a 100 MHz counter and a 64-entry event FIFO. One periodic
output uses the 10 ns counter grid. Each channel supports both edges,
a manual 14-entry bin table and software skew. The image uses MCTC 0.2.
There is no automatic calibration source or external clock selection.

## Wiring

Keep J9 and J14 clear until the running **and boot** images are known
to be input-only on these nets. A volatile load leaves flash unchanged.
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
Leave pin 38 (E19) free for reference experiments.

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
sampler stops. The prototype PCI ID is shared with unrelated images
and cannot identify this function for automatic binding.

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
`pci_bdf` and the manifest’s 32 lower-case hex digits in `image_id`. There is no automatic module alias. The shared ID 22c2:1100
also identifies unrelated images. Confirm the loaded bitstream and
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

The eight-channel bench checks the production capabilities. The
nine-channel variant adds an internal channel and a simulated skew
source for MCTC 0.3. Both reject START. A separate 17-channel stress
case includes a simulated calibration switch. The benches feed the
output pulse back through simulated inputs. The physical design
connects each pad directly to its IDES14 cell.

Gowin reports the 700 MHz clock and uses general routing from V22 to
the PLL. The timing report omits paths inside IDES14. Digital tests
and routed connectivity cannot establish physical bin widths, absolute
input delays, jitter or PEROUT accuracy. These require an independent
signal and measurement after startup and relock.
