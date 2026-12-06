# Linux's DPLL subsystem

The task: make the clocks' references visible and controllable through Linux's DPLL
subsystem, the kernel's standard interface for which reference a clock follows and whether
it is locked, in place of the driver's own module parameter (`clock`) and log lines.

## Where it stands

In the reference implementation, the driver chooses the FPGA PHC's reference once, when it
loads, from the module parameter `clock`; it reports what it chose, and what eth0's PHC is
on, in `dmesg`; a lost lock makes the FPGA PHC refuse to give the time until the driver is
loaded again. Nothing about the references is visible to user space otherwise.

## The subsystem

From the kernel's `Documentation/driver-api/dpll.rst` and `include/uapi/linux/dpll.h`:

- Added in v6.7 (`9431063ad323`, 2023-09-13). User space reaches it by generic netlink,
  with events on changes (the spec: `Documentation/netlink/specs/dpll.yaml`, usable with
  the kernel's `ynl` tool). A driver registers its objects with callbacks.
- **A device** is one PLL: a type (PPS, EEC for the SyncE equipment clock, or generic), a
  mode (manual: user space selects the input; automatic: the hardware takes the
  highest-priority valid input), and a lock status (unlocked, locked, locked with holdover
  acquired, holdover).
- **A pin** is an input or output: a type (external input, internal oscillator, GNSS,
  SyncE port, mux, NCO), a frequency, and for each device it feeds a state (manual mode:
  connected or disconnected; automatic: selectable or not), a priority, and an operational
  state (active, standby, no signal, qualification failed). One pin can feed several
  devices. Optional: measured phase offset, fractional frequency offset, measured
  frequency.

Precedents: `ptp_ocp` (the Open Compute Time Card, an FPGA-based PHC) controlled its clock
source through sysfs files of its own from v5.15 (`773bda964921`, `clock_source`,
`available_clock_sources`), and implements DPLL since the subsystem's first release
(`09eeb3aecc6c`); its sysfs files remain. `ice` and `mlx5` use DPLL too.

## How it maps onto the register interface

The driver depends only on the register interface
([register-interface.md](register-interface.md)), so it builds its DPLL objects from what
the registers describe, not from knowledge of a board. The interface would describe:

- **References**: how many, and for each its kind (internal oscillator or external input),
  its nominal frequency and whether a signal is present.
- **PLLs**: how many, and for each what it drives (the counter, or a clock output to
  something outside the design), which references it can use, how its reference is chosen
  (by software through a select register, or by the hardware itself), which one it is using,
  and its lock status and lost-lock indication.

The driver registers one DPLL device per PLL and one DPLL pin per reference, connected as
the registers say:

| The interface | DPLL |
|---|---|
| A PLL chosen by software | a device, manual mode |
| A PLL that chooses for itself | a device, automatic mode |
| A PLL's lock status | the device's lock status: locked, or unlocked (no holdover) |
| A reference | a pin, of the kind and frequency described |
| A reference's presence | the pin's operational state |
| A PLL's selected reference | that pin connected on that device |

A reference that feeds several PLLs is a pin shared between their devices. Names for pins
and devices (what a connector or an output is called on the board) are in neither the
registers nor the driver: DPLL's label fields would come from the device tree.

What the reference implementation has today, in these terms: five references (the board's
50 MHz divided by 5, and on each timing board a TCXO and an SMA input), described by
REFINFO, REFFREQ and REFOK; the counter's PLL, chosen by software (CLKSEL, STATUS); and a
PLL for eth0's PHC, chosen by the hardware, in registers of its own (MACCLK), which the
driver has to know about. In a general interface that second PLL would be one more entry in
a list.

## Open

- **Switching while the clock is in use.** DPLL lets user space select a reference at any
  time; the design so far switches only before the clock is registered ("nothing switches
  under a running Linux"). Either the driver accepts a switch while the PHC is in use and
  deals with the jump (re-anchoring, and saying so), or it refuses one once the clock is
  in use.
- **PLLs that choose for themselves**: report only, or let user space choose their
  reference too (in the reference implementation, the choice for eth0's PHC must be made
  before eth0's MAC leaves reset).
- **The description in the interface**: its layout (a list of PLLs and references in
  place of fixed registers), and whether to include a measured frequency offset per
  reference (the dividers' channels measure each input against the counter).
- **Pin types**: the kinds the interface offers, and their DPLL types (whether a TCXO on
  a plug-in board is an internal oscillator or an external input).
- **The sysfs alternative**, as `ptp_ocp` had before DPLL: whether to offer it at all.
- Which kernel versions to support: DPLL needs v6.7 or later.
