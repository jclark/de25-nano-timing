# Short delay line

A fallback if [burst averaging](burst-averaging.md) proves too noisy is to
subdivide the intervals between the twelve sampling instants. Try a few
LUT buffers on one or two PPS channels. Feed the undelayed signal and
successive taps to parallel samplers. Each tap delays the same input edge.
At a given clock phase the later taps therefore sample an earlier point
on the input waveform.

First establish how much delay a cell and its routing add relative to the
nominal 208 ps interval. Preserve the buffers through synthesis and control
their placement. Check the fitted sampling instants at every corner and
over several fitter seeds. Look for taps that change order or cross the
tick boundary. If the order is stable, measure the resulting bin widths by
[code density](../doc/how-it-works.md#bin-calibration). Compare the widest bin
and the RMS quantisation error with those of an unmodified channel.

Keep the [sampler interface](../doc/sampler.md). Model the decoder in Lean
before implementing it. Resolve both directions and account for the
reversed tap order, ambiguous samples and counter wrap. Test mixed channel
types through calibration, capture and readout. The core currently has
one `BINS` parameter. The [register interface](../doc/interface.md#access-and-discovery)
allows different counts per channel and the driver accepts up to 128.

For Agilex 5, use LUTs. Carry lookahead can make tap delays uneven and
complicate their ordering. See the
[Agilex 5 discussion of carry lookahead](https://community.altera.com/discussions/fpga-device/how-to-achieve-independent-control-of-lut-outputs-in-agilex-5-fpgas/311035) and the
[Agilex 9 discussion of tap delays](https://community.altera.com/discussions/fpga-device/carry-chain-tdc/351924).
