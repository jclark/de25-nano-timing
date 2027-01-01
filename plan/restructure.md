# Repository restructuring

MCTC started as a design for the DE25-Nano. Ports to the MicroPhase PE300 and
the Sipeed Tang Mega 138K and 60K Docks come next. Keep one repository, so that
one commit can update the core, proofs, driver and every board together.

## Layout

`fpga/` keeps its present directories and has no loose files. A file that is
specific to an FPGA vendor goes in a subdirectory named for the vendor, inside
the directory where it would otherwise be. A file that is specific to a board
goes in that board's directory.

```text
README.md, AGENTS.md, LICENSE, PLAN.md, TODO.md, plan/

doc/                    general documentation

fpga/
  src/                  altera/ for the ring oscillator
  lean/                 altera/ for the HPS assumptions
  formal/
  sim/

board/
  de25-nano/
  microphase-pe300/     with its port
  tang-mega/            with its port

kernel/
calibrate/
```

`xilinx/` and `gowin/` appear beside `altera/` as the ports need them. Scripts
that run a vendor's EDA tool or check its reports go in `fpga/eda-script/`, in
the vendor's subdirectory. Create it with the first such script that is not
specific to a board.

The Tang Mega 138K and 60K Docks share `board/tang-mega/`, since they use the
same Dock design. It has separate pins and device settings for each.

## File moves

| Now | New place |
|---|---|
| `fpga/build.sh`, `check.py`, `build-info.py`, `VERSION`, `core.conf`, `assignments.qsf`, `platform-designer.txt` | `board/de25-nano/` |
| `fpga/ext/`, `tcl/`, `constraints/`, `overlay/`, `test-fourphase/`, `test-refclk/` | `board/de25-nano/`, same names |
| `fpga/sim/run-peripheral.sh`, `peripheral.py`, `peripheral.svh` | `board/de25-nano/sim/` |
| `wiring.md` | `board/de25-nano/doc/` |
| `install.md`, `build.md`, `how-it-works.md`, `interface.md`, `sampler.md`, `NOTES.md` | `doc/` |
| `hps-assumptions.md` | `fpga/lean/altera/` |
| `fpga/src/agilex5/` | `fpga/src/altera/` |

The general documentation keeps its DE25-Nano material until another board
works. Then split it. `check.py`, `build-info.py`, `window6.*` and `ts.sdc` mix
Quartus with the DE25-Nano. They stay whole in the board's directory until
there is another Altera board.

The build of de25-nano-debian takes a derived design from a single directory
and copies its `src/`. `board/de25-nano/build.sh` assembles that directory under
`build/` from the board's files and `fpga/src`. The base needs no change.

Move everything except the ring oscillator in one commit that changes only
paths. The base's build records a checksum of all its source files. The
checksum must be the same before and after, which shows that the Quartus
inputs are unchanged without a new compile. The DKMS package must have the
same contents, the checks must pass and every link in the Markdown files must
resolve. Move the ring oscillator in a second commit, since it changes a path
that Quartus reads, and compile that one.

## Splits for the new boards

These are needed by the PE300, the Tang Mega or both. Make each one in its own
commit, for the first port that needs it, and check the DE25-Nano again.

| Part | DE25-Nano assumption | Split |
|---|---|---|
| `fpga/lean/equiv/axi.py` | It also checks the DE25-Nano's pins, PLL and interrupt | Move the wiring check to `board/de25-nano/`. Each board supplies its own |
| RTL comparison inventory | It covers only the top of `fpga/src/` | Cover the vendor directories, with the ring oscillators as named exceptions, so that no new sampler goes unproved |
| `Micro/Array.lean`, `Delivery.lean` | `board` is the DE25-Nano, with 21 channels and twelve bins | Name it for the DE25-Nano and add an instance for each board |
| `kernel/driver/mctc_main.c` | The device comes from the device tree, with a level interrupt | Separate the clock from finding the device and add a PCI driver. Model first how a message interrupt is sent again while events wait |
| `kernel/build.sh` | The package depends on the DE25-Nano's kernel headers | Accept the headers of the other hosts' kernels |
| `ts_perout.sv`, `ts_skew_div.sv` | Registers are protected by Quartus attributes | Add the Vivado and Gowin attributes |
| `ts.sv` | The calibration switch feeds the sampler from fabric | Allow a sampler that takes its input only from the pin, as the Tang's input cells may |
| `tsclk.sv`, `Window.lean` | The clock controller runs at 50 MHz | None if the board supplies 50 MHz. Otherwise make the rate a parameter and prove the bounds again |
| Build output | `build/quartus/` and `build/fpga/` do not say which board they are for | Put them in `build/de25-nano/`, and give each other board its own directory |

A new sampler needs its own Lean model, proof and RTL comparison. It then uses
the shared delivery proofs through the sampler interface.

## Renaming

Rename the repository to `ptp-mctc` on GitHub after the file moves. GitHub
redirects the old address. The driver, packages, core and device tree binding
keep their names. Update the repository's name and address in `README.md`,
`kernel/build.sh`, `NOTES.md` and the two review skills.
