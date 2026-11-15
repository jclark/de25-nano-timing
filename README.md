# TIC: a time interval counter in the DE25-Nano's FPGA

Started 2026-11-14 (`TIMING-IDEAS.md` idea 2). Start here; the other files:

| File | What |
|---|---|
| `RESULTS.md` | Measurements on derby, with commands and numbers |
| `HUB.md` | The SMTG hub: hardware cross-timestamp of the TIC counter and the system counter |
| `DRIVER.md` | The Linux driver: a stand-alone brief for a kernel session on cantal (hardware, registers, hub, measured facts, plan) |
| `PINOUT.md` | The agreed header layout for the next build (JP1, JP2), not built yet |
| `PCB.md` | Ideas for a receiver board on JP2 (pins, power, grounding, UARTs) |
| `data/` | Logs from the runs in `RESULTS.md` |

Explainer page (private, kept in step): https://claude.ai/artifact/XL7sfkm2EMQmbEGjbR7ePh

## What it is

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
| v4 | `tic-irq`, `~/src/de25-nano-debian-ticirq` | v3 + an interrupt: level, FIFO not empty and IRQ_CTRL (0x2C) bit 0, on `fpga2hps_interrupt_irq1[0]` = GIC SPI 49; INFO version 3. Built 2026-11-15 (timing met; TIC clock setup +0.41 ns); **on derby since 2026-11-15**, interrupt verified | its own first stage: same HPS configuration as v3, but the image differs in a hash block tied to the compile; load flash and fabric together |

v5 (2026-11-15) is the first version built from here: 17 channels on the header plan, the TIC2
register map, 12 fake grounds, 3 soft UARTs; its own first stage and overlay (see `HANDOFF.md`).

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

## The board now (2026-11-15)

- **Flash:** the v4 first stage (sha256 9abc2982831d..., first 2,527,232 bytes; the rest FF),
  written from Linux with `sudo flashcp -v` (`de25-fpga restore` refuses an image of that size).
- **Card:** `/boot/firmware/fpga.rbf` = `fpga-tic4.rbf` (65d5ac110cf6...); beside it
  `fpga-tic3.rbf` (2a2a1429f6c2...), `fpga-tic1.rbf` (63dc579b...) and `fpga-before-tic.rbf` (v0.1,
  d0f8c153...), which do not match this first stage. Back to v3: flash `out/fpga/de25-nano.hps.rpd`
  of the `tic-hub` worktree and copy `fpga-tic3.rbf` over `fpga.rbf`, power cycle.
- **Interrupt verified** on derby: GIC SPI 49 follows the TIC's line (`DRIVER.md`).
- **Running:** nothing TIC-related. After each boot EMAC1 is in reset; `hub-test.py --release`
  releases it until the next reboot. satpulse is not started at boot on purpose (jjc): start it
  with `sudo systemctl start satpulse@ttyS1`; the PHC's PPS output with
  `sudo satpulsetool sdp -o --chan 1 eth0`.
- **Tools on derby:** `~/tic3/` (`tic-read.py`, `hub-test.py`, the v3 files), `~/tic4/` (the v4
  images, `irq-test.py`); `~/rd.py` reads
  single registers (`rd.py BASE OFFSET...`).
- **Going back to v0.1:** `sudo flashcp -v /usr/lib/de25-nano/hps-first.rpd /dev/mtd0`, copy
  `fpga-before-tic.rbf` over `fpga.rbf`, power cycle (jjc's hands). Also in `hosts/derby.md`.
- **ssh:** `derby.lan` (the short name `derby` has no known_hosts entry).

## Traps

- **Never copy a mapped register page.** Reading the reset manager's 4 KB page with
  `ctypes ... from_buffer_copy` hung derby (power cycle). Read one 32-bit word at a time
  (`rd.py`, `tic-read.py`).
- A read of EVT pops an event, so a byte-wise copy of the TIC's registers loses events.
- The TIC fabric v1 loads on v0.1's flash; v3 needs its own first stage. Flash and fabric go
  together.

## Next

1. The driver (`DRIVER.md`), interrupt-driven (v4). Decisions for jjc: a driver of its own in
   his kernel branch or an out-of-tree module; how EMAC1 is described in the device tree.
   v4 is on derby.
2. More channels: the register map's enables and missed counts become arrays (simple; Verilator
   first). Pins and grounding as in `PCB.md`.
3. Four-phase capture (about 0.6 ns steps), then the TDC (`TIMING-IDEAS.md` idea 2).
4. Later (jjc): a jumper from JP1 pin 7 to a JP2 channel to measure the output path (`TODO.md` 24).
