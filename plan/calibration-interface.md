# Calibration interface

The aim is to try different ways of timing an edge without changing the
Linux driver. Userspace must still be able to initiate calibration,
inspect the values the FPGA uses, save them and load them again.

In [interface 0.1](../interface.md#calibration) the FPGA supplies a
histogram and reports a bin number for each event. The driver calculates
the bin centres and looks up the centre for each event. With
[burst averaging](burst-averaging.md), one event can combine several
observations. By the time the driver sees the average, it is too late
to correct the individual observations.

## Events

The FPGA calculates and applies the sampler calibration. For each
resolved input edge it reports the channel, direction, whole tick and
fraction of a tick. The fraction has the same meaning for every channel.
The driver converts the result to PHC time at the current rate and
subtracts the channel's [input skew](skew-calibration.md) as it does
today. The Linux PTP event format stays the same.

One possible encoding uses the existing 16-bit bin field for an unsigned
fraction in units of 2⁻¹⁶ ticks. At 400 MHz the step is about 0.038 ps.
Keep 32 fractional bits in the driver's time arithmetic. Changing the
meaning of the event field requires a new register interface version.

Keep the logic close to the pins for sampling and capturing observations.
The two reserved sampler regions are full. Try a shared unit on the
100 MHz system clock for table lookup and arithmetic. For the present
sampler the FIFO arbiter already selects at most one record per cycle.
For a burst, apply any correction to each observation before averaging.

## Channel files

Give each channel a directory in sysfs. Each file holds a named array
of signed time values. Use decimal nanoseconds in sysfs and signed
64-bit values with 32 fractional bits in units of nanoseconds between
the driver and FPGA. These are nominal nanoseconds, independent of PHC
frequency adjustments.

| Proposed file | Values | Calculation | Application |
|---|---|---|---|
| `channel8/skew` | One signed delay, positive if the input reports late | Userspace | Driver |
| `channel8/bin_centers` | Twelve positions from the start of a tick for the present sampler | FPGA | FPGA |

The driver supplies `skew`. The FPGA advertises the name and length of
each sampler calibration on the channel. Document the meaning and order
of the values under that name. A sampler needing different data can use
a different name. The driver needs no knowledge of bins, taps or turns.

- Read the file to get the values in use. Writing the complete line
  back must restore them exactly.
- Write `calibrate` to a file supporting automatic calibration. The
  driver starts the operation and waits for the FPGA to finish. Read
  the same file for the result.
- Write `default` to restore the initial values. Skew starts at zero
  and the present sampler starts with evenly spaced bin centres.

Change values only while the channel is idle. The driver checks the
number and representation of the values. The FPGA checks the rules
specific to its calibration. Replace the whole array together and keep
the previous values on failure. Recalibrating the sampler leaves skew
alone. Other channels continue timestamping.

## Design and verification

Start with the twelve-phase sampler. Define discovery, readback and
replacement in the register interface and model them in Lean before
changing the RTL. Account for old observations still awaiting processing
when a channel becomes idle. No event should use parts of two tables.

Compare the FPGA's bin centres with the existing driver calculation,
including empty bins. Check save and restore through sysfs, failed
calibration, reset, tick boundaries and counter wrap. Exercise a second
calibration name and length with the same driver. Decide how to migrate
the [existing sysfs paths](../install.md#bin-calibration) before release.
