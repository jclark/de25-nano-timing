# TIC: a time interval counter in the DE25-Nano's FPGA

Started 2026-11-14 (`TIMING-IDEAS.md` idea 2). Start here; the other files:

| File | What |
|---|---|
| `RESULTS.md` | Measurements on derby, with commands and numbers |
| `HUB.md` | The SMTG hub: hardware cross-timestamp of the TIC counter and the system counter |
| `DRIVER.md` | The Linux driver: a stand-alone brief for a kernel session on cantal (hardware, registers, hub, measured facts, plan) |
| `PINOUT.md` | The header layout (JP1, JP2), built in v6 |
| `PCB.md` | Ideas for a receiver board on JP2 (pins, power, grounding, UARTs) |
| `data/` | Logs from the runs in `RESULTS.md` |

Explainer page (private, kept in step): https://claude.ai/artifact/XL7sfkm2EMQmbEGjbR7ePh

## What it is

(This section describes the first version, v1. What v6 is: `HANDOFF.md` and `DRIVER.md`, "Next:
v6": 17 channels, four-phase capture in 625 ps units, the `PINOUT.md` layout.)

Rising edges on several inputs are timestamped against one free-running 64-bit counter at
400 MHz (2.5 ns per count; its own fabric PLL from the board's 50 MHz CLOCK0_50). Each channel
has a three-stage synchroniser, an edge detector and a timestamp register handed to the system
clock side by a toggle handshake; a 64-entry FIFO feeds Linux. An edge arriving while its
channel's last timestamp is still held is counted as missed, never silently lost.

| Channel | Signal | Source |
|---|---|---|
| 0 | GNSS PPS | JP1 pin 9, tapped in the fabric (still goes to the MAC's aux timestamp input) |
| 1 | PHC PPS out | the MAC's PPS output, tapped on its way to JP1 pin 7 |
| 2, 3 | spare | JP2 pins 1 and 3 (inputs, weak pull-up, nothing connected) |

Registers on the lightweight HPS-to-FPGA bridge at `0x2001_1000` (bridge `0x2000_0000`, HPS
manual 814346 section 10, plus offset `0x11000`). Map in the header of `fpga/src/tic.sv`:
ID `0x54494331`, INFO (channels, FIFO depth, version), FREQ, CTRL (enables, bit 31 clears),
STATUS (PLL lock, FIFO level), MISSED, NOW_LO/HI (snapshot, the read waits), EVT (pop: valid,
channel), EVT_LO/HI. Every access must be a single 32-bit read or write: reading EVT pops.

## Versions and code

**The code is here, in `fpga/` and `tools/` of this directory** (since 2026-11-15; jjc: the TIC
is its own project, private for now; `de25-nano-debian` stays the base and is not changed).
`fpga/build.sh` checks out `de25-nano-debian` at the tag in `fpga/BASE_TAG` (v0.1) in
`fpga/work/`, applies the base's changes to Altera's design, then the TIC's (`fpga/apply.sh`),
and runs the base build; outputs in `fpga/out/`. Start from clean after a source change:
`rm -rf fpga/work/de25-nano-debian/work/agilex5-ed-hps-baseline`. Simulate with
`fpga/sim/run-tic.sh`. Later this directory can be split off as its own repo (`de25-nano-tic`,
`git subtree split --prefix=tic`).

Earlier versions were local branches of the public repo in checkouts on brie (never pushed):

| | Branch, checkout | What it adds | Flash |
|---|---|---|---|
| v1 | `tic`, `~/src/de25-nano-debian-tic` | the TIC, 4 channels | v0.1's first stage, no flash write |
| v3 | `tic-hub`, `~/src/de25-nano-debian-tichub` | v1 + the counter into the SMTG hubs' fabric counter input; EMAC1 routed to the FPGA (nothing attached) to get that input, with clocks, tie-offs and an MDIO loop; INFO version 2 | its own first stage (HPS configuration changed) |
| v4 | `tic-irq`, `~/src/de25-nano-debian-ticirq` | v3 + an interrupt: level, FIFO not empty and IRQ_CTRL (0x2C) bit 0, on `fpga2hps_interrupt_irq1[0]` = GIC SPI 49; INFO version 3. Built 2026-11-15 (timing met; TIC clock setup +0.41 ns); **on derby since 2026-11-15**, interrupt verified | same HPS configuration as v3; its first stage differs only in a hash block, and v4's flash and fabric were loaded together as a precaution. Not needed: a recompile with unchanged HPS settings and Quartus version loads on the existing first stage (`PROGRESS.md` section 17, 2026-11-12) |

v5 (2026-11-15) is the first version built from here: 17 channels on the header plan, the TIC2
register map, 12 fake grounds, 3 soft UARTs; its own first stage and overlay (see `HANDOFF.md`).

v6 (2026-11-16, on derby): four-phase capture (timestamps in 625 ps units, FREQ 1.6 GHz) and the
`PINOUT.md` layout, base changes included (SPIM1, I2C_EMAC1: a new first stage). See `HANDOFF.md`
and `RESULTS.md`.

(v2 was v3 without EMAC1's clocks and tie-offs; built, never loaded.)

Files: `fpga/src/tic.sv` (the block), `fpga/tcl/tic_fabric.tcl` (register bridge in
`fabric_subsys`), `fpga/tcl/tic_base.tcl` (PLL, export), `fpga/tcl/tic_hub.tcl` and
`fpga/tcl/tic_hub_export.tcl` (EMAC1 and the hub bus), `fpga/tic.patch` (top level, against the
base's patched top level), `fpga/tic.qsf` (pins), `fpga/constraints/tic.sdc`, `fpga/apply.sh`,
`fpga/build.sh`; `fpga/sim/tb_tic.sv` and `fpga/sim/run-tic.sh` (Verilator; set `BRIDGE=` to the
generated `ip/fabric_subsys/tic_bridge` to run through Altera's Avalon bridge); `tools/`
(`tic-read.py` reader, `hub-test.py` hub test, `irq-test.py` interrupt test; v4 register map).

Checks: the Verilator bench gets every timestamp exactly (v4: reading on each interrupt) (expected = fast clock edges before the
edge + 2), FIFO full and missed counts, NOW, clear, (v3) the hub counter copy equal to the
counter on every clock, and (v4) the interrupt equal to enable and FIFO-not-empty of the clock
before, on every clock; a deliberately wrong copy or interrupt fails the checks. v3 timing: TIC clock setup
+0.64 ns at 400 MHz, hold +0.065 ns (the bus into the HPS's capture register).

## The board now

See `HANDOFF.md` ("Where things stand") and `hosts/derby.md` in the lab repo: derby runs v6
(2026-11-16), with the v6 driver. Going back to v5: `sudo flashcp -v ~/tic5/de25-nano.hps.rpd
/dev/mtd0`, copy `~/tic5/fpga.rbf` and `~/tic5/fpga.dtbo` to `/boot/firmware/fpga.rbf` and
`/boot/dtbo/fpga.dtbo`, the v5 driver (`~/tic5/ptp_de25_tic.ko`), move the GNSS PPS back to JP1
pin 9, power cycle (jjc's hands). Back to v0.1: `sudo flashcp -v /usr/lib/de25-nano/hps-first.rpd
/dev/mtd0`, copy `fpga-before-tic.rbf` over `fpga.rbf`, v0.1's overlay (`~/tic4/fpga-v4.dtbo`,
unchanged from v0.1) to `/boot/dtbo/fpga.dtbo`, power cycle.

## Traps

- **Never copy a mapped register page.** Reading the reset manager's 4 KB page with
  `ctypes ... from_buffer_copy` hung derby (power cycle). Read one 32-bit word at a time
  (`rd.py`, `tic-read.py`).
- A read of EVT pops an event, so a byte-wise copy of the TIC's registers loses events.
- The TIC fabric v1 loads on v0.1's flash; v3 needs its own first stage. Flash and fabric go
  together.

## Next

See `HANDOFF.md` ("Next"): calibration of the quarters and channel offsets, a per-build quarter
check, the EVT_DELAY register; later the TDC (`TIMING-IDEAS.md` idea 2) and the dividers.
