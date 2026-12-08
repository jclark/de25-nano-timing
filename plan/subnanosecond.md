# Sub-nanosecond timing

The task: timestamps finer than a nanosecond, from the FPGA design through the driver to
user space. Four-phase capture already has 625 ps steps, but they reach user space rounded
to whole nanoseconds; a TDC would make that loss worse.

The driver part needs the PTP core part, and a TDC is of use only once both are done.

This comes after calibration ([calibration.md](calibration.md)). Four-phase capture works
without calibration and only gains from it; a TDC's output means nothing without it,
since nothing in the design sets its step. So the calibration is built and tried on
four-phase capture first.

## Linux's PTP core

Extend the extts interface: the third field of `struct ptp_clock_time` (`reserved`, after
`sec` and `nsec`) carries a 32-bit unsigned binary fraction of a nanosecond, turned on by
an extts request flag. The kernel's internal event, which carries whole nanoseconds, is
extended to carry it too.

Background: the uapi header already says the field "is included for sub-nanosecond
resolution, should the demand for this ever appear". It came with Richard Cochran's first
PHC series (2010), and in 2011 he wrote that people from test and measurement had asked
him for sub-nanosecond time from the kernel. A later discussion of using it for extts is
remembered but not yet found.

## The driver

Fill in the fraction: from four-phase capture's quarter period (625 ps), and later from
the TDC.

## A TDC in the FPGA design

A delay line on a few channels, for a step well under 625 ps. It needs its own
calibration, by code density: edges unrelated to the clock land in each step in proportion
to its width, so a few thousand of them give the widths.

Which kind of delay line is to be found by building both and measuring them by code
density:

- A carry chain, the usual choice on older devices. There is no primitive for it as there
  is on Xilinx devices: it is inferred from an adder, or built from the low-level logic
  cell (`tennm_logic_module`), and placed by hand. On Agilex the chain has carry
  lookahead: the carry skips ahead by cells, then half LABs, then whole LABs (said of
  Agilex 5 in
  [one Altera Community thread](https://community.altera.com/discussions/fpga-device/how-to-achieve-independent-control-of-lut-outputs-in-agilex-5-fpgas/311035)).
  Altera's reply in
  [another](https://community.altera.com/discussions/fpga-device/carry-chain-tdc/351924),
  on Agilex 9, says what follows from that: the steps are very uneven, the taps are not
  sure to come in order of delay, each step needs its own calibration, and the steps are
  small enough to be hard to calibrate. It gives about 30 ps as possible, but not
  consistently.
- A chain of LUTs used as wires, each kept from being optimised away, with placement and
  routing fixed by hand. Both threads recommend it as more consistent on Agilex. Its
  step is a LUT and its routing, so coarser than a carry cell's; neither thread gives a
  figure.

The measure of each is its widest step after calibration, not its average step: the
widest step sets the worst error.
