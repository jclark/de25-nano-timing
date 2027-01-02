# Tang Mega 138K serial sampler

This is the sampler for the [138K port](../../plan/tang-mega.md).
The clock and lane modules can be simulated together. There is no pin
assignment or loadable image here.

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
| 0x000–0x0ff | [MCTC 0.3](../../doc/interface.md) |
| 0x100 | Transport signature `MSI1` (0x4d534931) |
| 0x104 | Transport revision 1 |
| 0x108 | Write bit 0 to arm or clear it to mask. Read bit 0 for armed and bit 1 for busy |

Each message consumes one arm. Acknowledgement releases the busy flag.
A rearm during transmission remains effective when acknowledgement
arrives. The host must flush posted control writes with a read before
leaving the interrupt lock. The register clock must continue to run if the
sampler stops. The prototype PCI ID is shared with unrelated images
and cannot identify this function for automatic binding.

## Linux attachment

Use `make -C kernel/driver MCTC_PCI=y` with matching kernel headers.
This builds `ptp_jclark_mctc_core` and `ptp_jclark_mctc_pci` under
`build/kernel/obj`. The default build still selects the platform driver.
The PCI module requires the full domain, bus, slot and function in
`pci_bdf`. There is no automatic module alias. The shared ID 22c2:1100
also identifies unrelated images. Confirm the loaded bitstream and
wiring before loading the driver. The two register signatures alone
cannot distinguish fixtures that drive the inputs.

The attachment requires an assigned, non-prefetchable 1 MiB memory
BAR0, bus mastering off, MCT1 version 0.2 or 0.3 and MSI1 revision 1.
It uses one MSI vector and flushes masking and rearming with a read
at 0x108. The core supplies bracketed system offsets. The PCI attachment
has no hardware cross-timestamp provider.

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

The bench uses 17 channels including one internal channel. It feeds the
output pulse back through simulated inputs. The digital calibration
switch ahead of IDES14 is a simulation assumption. Its physical routing
and the calibration source remain open.

The physical input count, reset distribution, sampling phase and timing
margins still require a fit and board measurements. The benches use
resolved digital inputs and ideal clocks.
