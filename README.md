# A multi-channel timestamping clock (MCTC) for the Terasic DE25-Nano

This repository adds timing hardware to the
[Terasic DE25-Nano](https://www.terasic.com.tw/) (Altera Agilex 5 SoC FPGA) running
[de25-nano-debian](https://github.com/jclark/de25-nano-debian). It is an FPGA core image,
`timing`, and a Linux driver. It needs nothing but the DE25-Nano itself: everything below is
on the board's own header pins, and with nothing connected to them the clock still runs.

- **16 timestamping inputs** on the two 40-pin GPIO headers. A rising edge on any of them
  is timestamped against one free-running counter, in units of 625 ps.
- **A periodic output** (a PPS, or any period from 1 ms) on JP2 pin 6, at times of the
  MCTC's clock, with the pulse width of your choice. It and the Ethernet PHC's periodic
  output (JP1 pin 6) are also timestamped inside the FPGA, on two internal channels.
- **Four 10 MHz inputs**, on pins 1 and 3 of each header: the counter's clock can run from
  any of them, in place of the board's own oscillator, and each is a channel of its own
  that timestamps every Nth edge. (The base can also run the Ethernet PHC from one: a
  setting of its own, `de25-fpga set eth0-clock`.)
- **A PTP hardware clock** (`/dev/ptpN`, "jclark MCTC") with no network interface. Each
  input is an external timestamp (`extts`) channel and the output a periodic output
  (`perout`), so chrony, SatPulse, `ts2phc` and `testptp` use it as they use any PHC.
- **A hardware cross-timestamp** against the system clock (`PTP_SYS_OFFSET_PRECISE`), which
  works while the inputs are in use.
- **Three more serial ports** on the headers, for GNSS receivers, beside the base's one.

The use it was made for: connect the PPS outputs of several GNSS receivers, or of other
clocks, and compare them with each other and with the system clock to about a nanosecond.
Used this way it is a multi-channel time interval counter.

It is built on de25-nano-debian's base FPGA design and keeps everything the base has
(Ethernet with its PTP clock, HDMI, the fan, UART, I2C and SPI on the headers). It is
installed as a package beside the base core and selected with `de25-fpga select timing`; the
board's flash is not written.

## Status: prototype

This is a working prototype, not a release.

| | |
|---|---|
| FPGA design | Builds on de25-nano-debian v0.3.1 or later (its main branch) with Quartus 26.3, timing met. It runs on a board on the base's HPS image, selected with `de25-fpga select timing` and no reflash. |
| Driver `ptp_jclark_mctc` | Tested on a board: external timestamps from a GNSS PPS, `PTP_SYS_OFFSET_PRECISE`, chrony with `refclock PHC ... extpps` holding the system clock within a few hundred nanoseconds of the PPS. Out of tree, packaged for one kernel at a time. |
| Not yet tested | Inputs other than channel 0, the internal channels (20 and 21), the periodic output, the 10 MHz inputs (on no board yet), and the three added serial ports beyond their appearing in Linux. |
| Checks | Simulation benches (`fpga/sim/`) and formal proofs with SymbiYosys (`fpga/formal/`) of the clock control and its crossings. |
| Calibration | None. Inputs differ from each other by fixed delays of up to about 0.9 ns, and the four 625 ps steps of a clock period are not equally wide (see [how-it-works.md](how-it-works.md)). |
| Interfaces | The register map, the device tree binding and the names may still change. |

## Pages

- **[wiring.md](wiring.md)**: the header pins, and how to connect GNSS receivers.
- **[install.md](install.md)**: install it on a board running de25-nano-debian, and use it.
- **[build.md](build.md)**: build the core image and the driver from source.
- **[how-it-works.md](how-it-works.md)**: the design, the registers, the cross-timestamp,
  and what limits the accuracy.
- **[NOTES.md](NOTES.md)**: why the design is as it is.
- **[PLAN.md](PLAN.md)**: the larger pieces of work, in order, with their plans in `plan/`.
- **[TODO.md](TODO.md)**: simple jobs.

## What is here

| | |
|---|---|
| `fpga/` | The FPGA design: a directory built by de25-nano-debian's FPGA build, through its hooks for derived designs |
| `fpga/src/ts.sv` | The counter, the samplers and the registers |
| `fpga/sim/` | A test bench for it (Verilator) |
| `fpga/test-fourphase/`, `fpga/test-refclk/` | Experiments behind the design: sampler placement, and a header pin as a PLL reference |
| `kernel/driver/` | The Linux driver, `ptp_jclark_mctc` |
| `kernel/binding/` | Its device tree binding |

## Licence

The files in this repository are under the MIT licence ([LICENSE](LICENSE)), except where a
file says otherwise. In particular the kernel driver, `kernel/driver/ptp_jclark_mctc.c`, is
under the GNU General Public License version 2.
