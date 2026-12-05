# Sub-nanosecond timing

The task: timestamps finer than a nanosecond, from the FPGA design through the driver to
user space. Four-phase capture already has 625 ps steps, but they reach user space rounded
to whole nanoseconds; a TDC would make that loss worse.

The driver part needs the PTP core part, and a TDC is of use only once both are done.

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

A delay line (such as a carry chain) on a few channels, for a step well under 625 ps. It
needs its own calibration, by code density: edges unrelated to the clock land in each
step in proportion to its width, so a few thousand of them give the widths.
