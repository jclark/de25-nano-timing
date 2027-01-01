# Repository restructuring

MCTC started as a design for the DE25-Nano. The same core and driver are to
run on the MicroPhase PE300 and on the Sipeed Tang Mega 138K and 60K Docks.
Keep one repository, called `ptp-mctc`, with shared code in `fpga/` and
`kernel/` and a directory for each board. The register interface is still
changing, so one commit must be able to update the core, proofs, driver and
every board together.

## Layout

| Path | Contents |
|---|---|
| `fpga/src/` | Shared SystemVerilog: the core, AXI4-Lite adapter, multiphase sampler and clock controller |
| `fpga/src/agilex5/`, `artix7/`, `gowin/` | Parts tied to an FPGA family, such as ring oscillators and samplers in the I/O cells |
| `fpga/lean/`, `fpga/formal/`, `fpga/sim/` | Shared model, proofs and simulations |
| `kernel/` | The driver, its binding, checks and DKMS package |
| `calibrate/` | Skew calibration |
| `boards/de25-nano/` | The existing board design |
| `boards/pe300/` | The PE300 design |
| `boards/tang-mega/` | One design for both Docks, with separate pins and device settings for the 138K and 60K |
| `build/<board>/` | Each board's build tree and packages |

A board directory holds the top level, pins, constraints, vendor scripts,
build and its checks, core version, wiring and installation guide.
The shared code stays where it is. This keeps the move to about 50 of the
308 files and leaves most links and history undisturbed.

## DE25-Nano move

The first commit moves files and corrects paths. It changes no RTL, driver
code or constraint.

| Now | New place in `boards/de25-nano/` |
|---|---|
| `fpga/core.conf`, `platform-designer.txt`, `assignments.qsf`, `VERSION` | Top of the directory |
| `fpga/build.sh`, `check.py`, `build-info.py` | Top of the directory |
| `fpga/ext/`, `tcl/`, `constraints/`, `overlay/` | Same names |
| `fpga/test-fourphase/window6.*` | `timing/`, since every build uses them |
| The rest of `fpga/test-fourphase/`, and `fpga/test-refclk/` | `trials/` |
| `fpga/sim/run-peripheral.sh`, `peripheral.py`, `peripheral.svh` | `sim/` |
| `wiring.md`, `install.md`, `hps-assumptions.md` | Same names |
| The core image sections of `build.md` | `build.md` |

The build hooks of de25-nano-debian take a derived design from a single
directory and copy its `src/`. Have `build.sh` assemble that directory in
`build/de25-nano/core` from the board's files and `fpga/src`. The base
needs no change.

These users of the moved files need new paths:

- `fpga/lean/equiv/axi.py` reads the board's `ext/` to check its wiring.
- `kernel/verify/check.py` compares the overlay with the binding.
- `window6.py` reads the number of phases from `ext/logic.svh`.
- `place-multiphase.sh` copies the sampler from `fpga/src`.
- `AGENTS.md` and the two review skills name the board's files.

### Checks

1. The base's build records a checksum of every source file that it takes
   from the base and the derived design. Compute it for the assembled
   directory, with the same base. It must equal the checksum from before the
   move. The Quartus inputs are then identical, so the move needs no new
   compile and no new version.
2. The driver checks, RTL comparison, simulations and formal proofs pass.
3. The DKMS package has the same contents as before.
4. Every relative link in the Markdown files resolves.

## Renaming

Rename the repository on GitHub straight after the move, before any other
board is added. GitHub redirects the old address. The driver
`ptp_jclark_mctc`, the package `jclark-mctc-dkms`, the core `timing` with its
package `de25-nano-core-timing`, and the device tree binding keep their names.

- Describe the repository on GitHub as "Multi-channel timestamping clock
  (MCTC): an FPGA design and Linux driver that timestamp many PPS and other
  pulse inputs against one counter, as a standard PTP hardware clock".
- Rewrite `README.md` for the clock in general, with a table of boards and
  their state. Move its DE25-Nano details to `boards/de25-nano/README.md`.
- Update the source address in `kernel/build.sh`, the naming section of
  `NOTES.md` and the descriptions of the two review skills.

## Board-specific code

The following shared files still assume the DE25-Nano. Change each one when
the first new board needs it, in its own commit, and check the DE25-Nano
again. These changes do alter the Quartus inputs, so they need a compile
before the next DE25-Nano release.

| Part | Assumption | Change |
|---|---|---|
| `boards/de25-nano/ext/logic.svh` | The core, sampler, ring, skew divider and clock controller are connected inline, among the UARTs and pins | Move the common connections to a shared module with the channel layout as parameters |
| `tsclk.sv` and `Window.lean` | The controller runs at 50 MHz | Make the clock rate a parameter and prove the bounds for each rate used |
| `ts_perout.sv`, `ts_multiphase.sv`, `ts_skew_div.sv` | Registers are protected by Quartus attributes | Add the Vivado and Gowin equivalents |
| `ts.sv` | The calibration switch feeds the sampler from fabric | Let a board put the switch elsewhere or leave calibration out. The input cells on the Tang may accept only a pin |
| `mctc_main.c` | The device comes from the device tree, with a level interrupt | Separate the clock from finding the device, then add a PCI driver. Agree how an MSI is raised again if events are still waiting, and model that in Lean first |
| `kernel/build.sh` | The package depends on the DE25-Nano's kernel headers | Accept the headers of any supported kernel |
| `calibrate/skewcal/layout.py`, `ptp.py` | The header positions and the path of `build-info.json` | Supply them per board |
| `how-it-works.md`, `install.md`, `NOTES.md` | General behaviour and DE25-Nano details share a page | Split a page when a second board needs the general part |

The PCI driver, the message interrupt and the clock rate are needed by both
new boards. Do them once, on whichever board is ready first. Both plans favour
LitePCIe, so also look for a shared bridge from PCIe to the AXI4-Lite port.

## Lean model

Keep one Lean package in `fpga/lean/`. Its `Device` takes the number of
channels, queue depth and bins per channel as parameters, and the delivery
and driver proofs hold for any valid device. The move changes none of the
proofs. Only the script that checks the board's wiring needs a new path.

Four parts are specific to the DE25-Nano:

- **Board instance:** `board` in `Micro/Array.lean` has 21 channels and twelve
  bins, and `board_delivery` applies the general result to it. Rename it
  for the DE25-Nano and add an instance for each new board.
- **Sampler:** the alignment and transition proofs in `Micro/Sampler.lean` are
  for twelve phases. They still serve a board that uses `ts_multiphase` with
  twelve. A new sampler needs its own model, proof and RTL comparison, and
  then uses the shared delivery proofs through the [sampler interface](../sampler.md).
- **Reference detection:** `Window.lean` and `Micro/Reference.lean` assume a
  controller clock of 50 MHz. A board that supplies 50 MHz needs no change.
- **Wiring check:** half of `equiv/axi.py` checks the DE25-Nano's pins, PLL
  and interrupt by name. Separate it from the adapter comparison and move it
  to `boards/de25-nano/`. Each board supplies its own.

The check that every RTL module has a comparison looks only at the top of
`fpga/src/`. Before adding a sampler in a family's directory, extend it to
those directories, with the ring oscillators as named exceptions. Otherwise
a new sampler could be left unproved without any warning.

Interrupts over PCIe need new modelling. The delivery proof shows that the
interrupt line is high and that a pass of the handler then reports the event.
With a level interrupt, a high line is enough for Linux to run the handler.
With a message, the model must also cover when it is sent and sent again, and
show that no event is left waiting.

## New boards

Add a board's directory with its first working MCTC build. General bring-up,
vendor files and other designs for the board stay in their own repositories.

- **PE300:** follow [its plan](pe300.md).
- **Tang Mega:** write `plan/tang-mega.md` from the existing study of the port.
  Copy over only files written for it. Keep out the vendor's files,
  licences and flash images, and the history that contains them.
