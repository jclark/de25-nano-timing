# Linux's DPLL subsystem

Expose the MCTC counter's reference inputs, selected reference and lock
status through Linux's DPLL subsystem. Decide how to let users select a
reference through the same interface.

The driver currently chooses a reference at load time using the
[`clock` module parameter](../doc/install.md#selecting-the-clock-reference)
and logs the choice. After a loss of lock, time reads fail until the
driver is reloaded.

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

## Mapping to the register interface

The [register interface](../doc/interface.md#clock-references) already describes
one counter PLL with manual selection. On the DE25-Nano the available
references are the onboard 50 MHz clock divided by five and the four
10 MHz header inputs.

- `INFO` gives the external reference count. `REFINFO` gives each input's
  kind and timestamp channel. `REFFREQ` gives their common frequency.
- `REFOK` reports presence. `STATUS` reports lock, loss of lock, the active
  reference and the outcome of a switch. `CLKSEL` requests a switch.
- The Ethernet PHC's PLL belongs to the base design. It can use the
  same header pins independently of the MCTC.

Register one DPLL device for the counter PLL and one pin per reference.
The proposed mapping also covers a possible future PLL with automatic
selection.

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

## Open questions

- **Switching while the clock is in use.** [The register interface](../doc/interface.md#initialisation-and-failure)
  requires a new time mapping after a switch and forbids switching under
  a running clock user. Decide how to enforce that restriction, or whether
  to expose status alone initially.
- **PLLs that choose for themselves**: whether the interface needs them at all (the
  reference implementation has none now); if so, report only, or let user space choose their
  reference too.
- **The description in the interface**: its layout (a list of PLLs and references in
  place of fixed registers), and whether to include a measured frequency offset per
  reference (the dividers' channels measure each input against the counter).
- **Pin types**: the kinds the interface offers, and their DPLL types (whether an oscillator on
  a header pin is an internal oscillator or an external input).
- **The sysfs alternative**, as `ptp_ocp` had before DPLL: whether to offer it at all.
- Which kernel versions to support: DPLL needs v6.7 or later.
