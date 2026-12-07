# The 10 MHz reference of the counter's PLL, on the output of tsclk's reference mux (one kept
# cell, src/tsclk.sv). Read before the PLL's own constraints (a *_in.sdc: the base lists it before
# this design's IPs). The reference comes from that mux in the fabric, not from a pin, so the
# PLL's IP creates no reference clock of its own. Its constraints look back from the PLL's
# reference input for clocks defined on internal nodes: if they find exactly one, they take it
# as the master of the PLL's output clocks. This is that one. Defined on the PLL's input instead,
# the IP would not find it (it looks only at what feeds the input), would take the reference for
# a header pin (the first port it finds behind the mux), and would create none of the PLL's
# output clocks. A clock defined here also stops the header pins' and the 50 MHz's clocks
# (ts.sdc) from going further.
create_clock -name ts_ref_in -period 100.000 [get_pins -compatibility_mode {*u_tsclk|ts_ref_mux*|combout}]
