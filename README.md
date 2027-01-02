# Multi-channel timestamping clock for the DE25-Nano

This repository turns the [Terasic DE25-Nano](https://www.terasic.com.tw/), an Altera Agilex 5 SoC FPGA board, into a multi-channel timestamping clock (MCTC).
It timestamps pulses on 16 inputs against a single counter in the FPGA, with a nominal resolution of about 208 ps.

The motivating use case is comparing the pulse-per-second (PPS) signals of multiple GNSS receivers, with the board acting as a multi-channel time interval counter.
But to Linux it is a completely normal PTP hardware clock (PHC), just without an associated network interface.
It supports the standard PHC operations, including setting the time, adjusting the frequency, external timestamps and periodic output, so it works with existing programs such as chrony, [SatPulse](https://satpulse.net/), `ts2phc` and `testptp`.

The project consists of an FPGA design and a Linux driver, packaged for [de25-nano-debian](https://github.com/jclark/de25-nano-debian), a Debian image for the board.
Everything in that image keeps working, including Ethernet with its own PHC, HDMI and fan control.
The timestamping core and the driver themselves are not tied to de25-nano-debian or the DE25-Nano.
They meet at a documented [register interface](doc/interface.md), and the FPGA-specific parts are kept separate so they can be replaced.

The [Tang Mega 138K NEO Dock port](board/tang-mega/README.md) uses PCIe,
eight timestamp inputs and two prescaled 10 MHz inputs. Its guide covers
the separate build, wiring, installation and calibration procedures.

This is a working prototype, and the register interface may still change.
There are no releases yet, so you have to build the FPGA image and the driver package yourself.

This project was developed with AI assistance under my supervision.

## Features

- **16 timestamp inputs** on the board's two 40-pin headers, taking 3.3 V signals.
  Each can timestamp rising edges, falling edges or both.
- **A periodic output** that follows the clock, for a PPS or any other period of 1 ms or more.
- **10 MHz reference inputs** on four header pins.
  The counter can run from any of them, or from the onboard oscillator if none is present.
  The 10 MHz signals can themselves be timestamped.
- **Hardware cross-timestamps** between the clock and the Linux system clock.
- **The Ethernet PHC** timestamped inside the FPGA.
  Its periodic output is measured against the same counter, so it can be compared with the inputs without any wiring.
- **Three extra serial ports** on the headers for GNSS receivers, in addition to the one de25-nano-debian provides.

No external hardware is needed to try it.
A jumper wire from the periodic output to an input is enough to see timestamps.

## Accuracy

The nominal resolution of about 208 ps comes from sampling each input twelve times in every 2.5 ns counter period.
The intervals vary in width. When the driver loads, the FPGA measures them on each channel and uses the measured centres to timestamp edges.
You can [save, restore and repeat the calibration](doc/install.md#bin-calibration) for each channel.

Signals also take different times to reach the counter from different pins.
The difference between two inputs can be several nanoseconds, depending on the FPGA routing.
The [skew calibration program](calibrate/README.md) guides you through measuring all 16 PPS inputs from a phone or computer.
With the FPGA's ring oscillator, all you need is one 10–20 cm female-to-female jumper from JP2 pin 40.
The program saves a file of corrections for you to load into the driver.
Skew matters when comparing the absolute timing of two inputs, but not when watching how they change relative to each other.

Standard Linux reports timestamps in whole nanoseconds.
A [kernel patch](doc/install.md#reading-timestamps) makes the fractional part available too.
See [Accuracy and calibration](doc/how-it-works.md#accuracy-and-calibration) for details.

## Getting started

1. Set up the board with [de25-nano-debian](https://github.com/jclark/de25-nano-debian) v0.5 or later.
2. Build the two packages following [build.md](doc/build.md).
   The FPGA build requires Altera's Quartus Prime Pro 26.3.
3. Install them following [install.md](doc/install.md), which also covers using the clock.
4. Connect your signals using the pinouts in [wiring.md](board/de25-nano/doc/wiring.md).

The FPGA design is installed alongside the base design.
You choose which one loads at boot, and switching between them does not write to the board's flash.

## Verification

The hardware and the driver are modelled in [Lean 4](https://lean-lang.org/), with proofs of properties such as how edges become timestamps.
The SystemVerilog is compared with the model using [Yosys](https://yosyshq.net/yosys/), checked formally using [SymbiYosys](https://symbiyosys.readthedocs.io/) with the [Bitwuzla](https://bitwuzla.github.io/) solver, and simulated with [Verilator](https://www.veripool.org/verilator/).
Parts of the C driver are checked with [CBMC](https://www.cprover.org/cbmc/), a bounded model checker for C.
[build.md](doc/build.md#comparing-implementations) explains how to run the checks and what each one covers.
The [HPS assumptions](fpga/lean/altera/hps-assumptions.md) describe what the design and driver rely on from the SoC, with references to the hardware manual.

Two skills for Codex and Claude Code support manual review without running tests.
[`mctc-review`](.agents/skills/mctc-review/SKILL.md) uses only this repository to trace a change through the affected code and proofs and find correctness problems the checks could miss.
[`mctc-verification-review`](.agents/skills/mctc-verification-review/SKILL.md) reviews the whole verification process, including the change review, and ranks improvements.

## Documentation

- [install.md](doc/install.md): installing and using the clock.
- [wiring.md](board/de25-nano/doc/wiring.md): header pinouts and connecting GNSS receivers.
- [build.md](doc/build.md): building and verifying the FPGA design and driver.
- [how-it-works.md](doc/how-it-works.md): how the hardware and driver work.
- [interface.md](doc/interface.md): the register interface, independent of the board.
- [sampler.md](doc/sampler.md): replacing the part that samples the inputs.
- [NOTES.md](doc/NOTES.md): reasons for design choices and findings about the hardware.
- [TODO.md](TODO.md): what remains to be tested on the board.
- [PLAN.md](PLAN.md): possible future work.

The FPGA design is in `fpga/` and the driver is in `kernel/`.

## Licence

Files in this repository are under the MIT licence ([LICENSE](LICENSE)) unless noted otherwise.
The Linux driver in `kernel/driver/` is under the GNU General Public License, version 2.
