# A well-defined register interface

The task: a register interface specified in its own document, which any FPGA design can
implement, and a driver that depends only on it, so that one driver serves every such
design. This would also make the driver fit to be upstreamed.

## Where it stands

The register map is defined only in the header of `fpga/src/ts.sv` (and copied into
`how-it-works.md`). The driver already reads from the hardware the number of channels,
the FIFO depth, the counter rate and which channels are internal. Built into it still:

- the fixed delay from an edge to its timestamp (17 units, `TIC_EVT_DELAY`);
- the ID value, "TIC";
- the cross-timestamp through the Agilex 5 timestamp hubs, read over an Ethernet MAC's
  MDIO.

## What the interface has

- An identifier and a version.
- A description of the hardware, so that nothing is a constant in the driver: the
  number of channels, the counter rate, the step (four-phase capture or a TDC), the fixed
  delay, and which optional parts are there.
- The parts that depend on one SoC, such as the cross-timestamp through the Agilex 5
  timestamp hubs, kept apart from the core interface; the device tree binding kept apart
  too.

## The names

The driver is named after the interface, not this board, so these change with it: the
driver (`ptp_de25_tic`), its compatible (`jclark,de25-nano-tic`), the PHC's name
("DE25-Nano TIC"), the module package (`de25-nano-tic-modules`), the ID register's value
and the overlay. They are free to change until a first release.
