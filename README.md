# Multi-channel timestamping clock (MCTC) for the Terasic DE25-Nano

This repository adds hardware timestamping to the [Terasic DE25-Nano](https://www.terasic.com.tw/), an Altera Agilex 5 SoC FPGA running [de25-nano-debian](https://github.com/jclark/de25-nano-debian).
It provides an FPGA core image called `timing` and a Linux kernel driver.
You do not need any external hardware to run it: all signals go to the board's two 40-pin GPIO headers, and the clock runs from the onboard oscillator when nothing is connected.

The `timing` core provides:

- 16 timestamping inputs on the two 40-pin GPIO headers.
  An edge on any input (rising, falling or both, chosen for each input) is timestamped against a single free-running counter in nominal units of 312.5 ps.
  The driver calibrates each input at load and delivers external timestamps to Linux PTP rounded to whole nanoseconds.
- A periodic output on JP2 pin 6, for a PPS signal or any period of 1 ms or more, with configurable pulse width.
  The periodic output of the Ethernet PHC (the PTP hardware clock of the board's Ethernet port, `EMAC0`'s PHC) on JP1 pin 6 is also timestamped inside the FPGA, on an internal channel.
- Four 10 MHz inputs on pins 1 and 3 of each header.
  Any of these can clock the counter instead of the onboard oscillator, and each is also a timestamping channel that timestamps every Nth edge.
  The base design can also clock the Ethernet PHC from one of these pins using `de25-fpga set emac0-clock`.
- A Linux PTP hardware clock (`/dev/ptpN`, named `jclark MCTC`) with no associated network interface.
  Each input appears as an external timestamp (`extts`) channel and the output as a periodic output (`perout`), so chrony, SatPulse, `ts2phc` and `testptp` can use it like any other PHC.
- Hardware cross-timestamping against the Linux system clock (`PTP_SYS_OFFSET_PRECISE`), which works even while the timestamping inputs are enabled.
- Three additional serial ports on the GPIO headers for GNSS receivers, in addition to the single serial port provided by the base design.

The main use case is connecting PPS outputs from several GNSS receivers or other clocks and comparing them with each other and with the system clock to about a nanosecond.
Used this way, the board works as a multi-channel time interval counter.

The design is built on de25-nano-debian's base FPGA design and keeps everything the base design provides: Ethernet with its PHC, HDMI, the fan controller, and the header UART and I2C interfaces.
It installs as a separate package alongside the base core and is selected with `de25-fpga select timing`.
Selecting it does not write to the board's flash.

## Status

This is a working prototype, not a release.

| Area | Current state |
|---|---|
| FPGA design | Builds on de25-nano-debian v0.3.1 or later (its `main` branch) with Quartus 26.3, with timing met. It runs on the base HPS image using `de25-fpga select timing` without reflashing. |
| Driver (`ptp_jclark_mctc`) | Tested on a board with external timestamps from a GNSS PPS, `PTP_SYS_OFFSET_PRECISE`, and chrony using `refclock PHC ... extpps` holding the system clock within a few hundred nanoseconds of the PPS. Built out of tree and packaged for one kernel release at a time. |
| Remaining hardware tests | See [TODO.md](TODO.md) for the inputs, periodic output and serial ports. |
| Verification | Verilator simulation testbenches (`fpga/sim/`), SymbiYosys formal proofs (`fpga/formal/`) covering the clock controller, clock-domain crossings, calibration control and periodic output, and Lean 4 proofs (`fpga/lean/`). |
| Calibration | The driver measures the unequal steps on all 21 channels once at load. You can [recalibrate an idle channel](install.md#calibrating-an-input) before a measurement. Absolute accuracy and drift during warm-up still need measurement. Fixed offsets between channels remain uncorrected (see [Accuracy and calibration](how-it-works.md#accuracy-and-calibration)). |
| Interfaces | The register map, device tree binding and names may still change. |

## Documentation

- [wiring.md](wiring.md): GPIO header pinouts and how to connect GNSS receivers
- [install.md](install.md): installing the packages on a board running de25-nano-debian and using the clock
- [build.md](build.md): building the FPGA core image and kernel module from source
- [how-it-works.md](how-it-works.md): hardware architecture, register map, cross-timestamping and accuracy limits
- [NOTES.md](NOTES.md): design notes and rationale

## Repository layout

| Path | Description |
|---|---|
| `fpga/` | FPGA design directory, built through de25-nano-debian's hooks for derived designs |
| `fpga/src/ts.sv` | Counter, eight-phase capture, FIFO, periodic output and registers |
| `fpga/src/tsclk.sv` | 10 MHz reference detector and counter clock controller |
| `fpga/sim/` | Verilator simulation testbenches |
| `fpga/formal/` | SymbiYosys formal verification harnesses |
| `fpga/lean/` | Lean 4 proofs for edge detection, frequency window and target calculation |
| `fpga/test-fourphase/`, `fpga/test-refclk/` | Experiments behind the design: sampler placement and using a header pin as a PLL reference |
| `kernel/driver/` | Linux PTP clock driver (`ptp_jclark_mctc`) |
| `kernel/binding/` | Device tree binding for the driver |

## Licence

The files in this repository are under the MIT licence ([LICENSE](LICENSE)), except where a file specifies otherwise.
In particular, the kernel driver (`kernel/driver/ptp_jclark_mctc.c`) is under the GNU General Public License version 2.
