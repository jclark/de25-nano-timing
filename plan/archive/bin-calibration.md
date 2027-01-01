# Bin calibration

> Archived. The FPGA and driver implement [bin calibration](../../doc/how-it-works.md#bin-calibration).
> The [board checks](../../TODO.md#timestamp-inputs-and-delays) include an
> independent check of the widths.

The sampling instants within a counter tick are unevenly spaced. Their
spacing depends on the routes chosen by the fitter and the individual
FPGA. Measure the widths on each channel and use the centre of the
observed bin to estimate the time of an edge.

The FPGA switches a shared ring oscillator onto one idle channel at a
time. Its rising edges drift through the phases of the counter clock.
With uniform phase coverage, the fraction of edges in each bin gives
the fraction of a tick it spans. Counting edges before the divider
allows the same method on the 10 MHz inputs. No external signal is needed.

The driver discovers the bin count and calibration capability of each
channel. It starts with equal bins and measures the supported channels
once before registering the PTP clock. A failed measurement leaves the
previous table in place. See the [temperature measurements](../../doc/NOTES.md#temperature-sensitivity-of-bin-centres)
for the reason for calibrating once.

The [bin centre table](../../doc/install.md#bin-calibration) can be read,
replaced or recalibrated on request. Its values are in decimal nanoseconds
from the start of the tick. Recalibration preserves the channel's skew
correction. The oscillator bypasses the path from the pin to the input
switch, so [skew between inputs](../skew-calibration.md) needs a separate
measurement.
