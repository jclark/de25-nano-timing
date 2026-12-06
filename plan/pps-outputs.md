# The PPS outputs

The task: decide what the timing boards' PPS outputs should carry, and what control there
should be over them, as for the 10 MHz inputs ([10mhz.md](10mhz.md)).

Each timing board has a PPS-out SMA on header pin 6, so with two boards there are two.

## Where it stands

- **JP1 pin 6** carries eth0's PHC's periodic output: EMAC0's PPS, controlled through
  eth0's PHC's standard periodic-output (perout) interface. The pin is the base design's, not this
  design's, so changing what it carries is a change to the base. The same signal is
  timestamped inside the FPGA on channel 16.
- **JP2 pin 6** is not used by this design, so a board on JP2 has a PPS-out SMA with
  nothing on it.
- **The FPGA PHC** has no periodic outputs.

## To decide

- What each output carries: eth0's PHC's PPS, a PPS from the FPGA PHC (new: it has no
  periodic output), something else, or nothing.
- What control there is, and when: at build time, at boot, or while running (as perout
  is for eth0's PHC).
