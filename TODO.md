# To do

Jobs that only need doing. Work that needs designing is in [PLAN.md](PLAN.md).

## Testing on a board

- **Testing the 10 MHz inputs**: what [plan/10mhz.md](plan/10mhz.md), "Testing", lists has
  been done (the counter and EMAC0's PHC on a pin 1 and on a pin 3 input, at the same rate;
  the inputs on their channels at 1 Hz; nothing connected; the `clock` parameter). Still
  to do:
  - many power cycles;
  - channels 16-19 at other values of `ref_rate`, ones that divide 10 MHz and ones that do
    not (refused); REFOK over minutes with no signal on pin 1, and what pin 1 reads then;
  - the 10 MHz signals near 50% duty, as the PLLs need;
  - pulling each 10 MHz source while it is in use: the lost lock is
    logged, the FPGA PHC gives no time, nothing hangs;
  - the driver loaded with a `clock` value that names an absent reference, and a pulled one;
  - the MCTC driver probing before EMAC0's driver;
  - with Signal Tap once: the counter PLL's lock output against its reset, the lock time
    against the 10 ms limit, the 500 MHz while relocking.
- **Testing the existing PPS inputs**: only channels 0 and 8 have been tried, and falling
  edges on channel 8 only.
- **Testing the periodic output** (JP2 pin 6), on a board:
  - periods between 1 s and 1 ms (1 Hz and 1 kHz have been tried, with widths from 1 us to
    the period less 1 us and a phase, through a jumper to an input that timestamps both
    edges); a pulse or a gap of 100 ns, the least allowed;
  - the output at 1 kHz with the inputs busy: no event missed that would not be otherwise;
  - a long run while a servo steers the clock (a few minutes have been tried, and the rate
    and the time changed by hand: every edge within the grid of the time asked for, none
    missing, none doubled);
  - a start time in the past; the request repeated with other values while running; off;
  - with a full FIFO (nothing reading the other channels' events): the output goes on;
  - the pin on an oscilloscope: the edge's shape, and the pulse width.
- **Testing the serial ports**.

## Register interface

- **A reset of the register block, visible to the driver.** A reset clears CTRL, ENABLE,
  PEROUT, the FIFO, the missed counts and the dividers, and on this board also resets the
  counter PLL, which may clear STATUS[3]: afterwards nothing in the interface says it
  happened, and the driver goes on with an anchor, channel enables and an output that no
  longer match the hardware. Add a sticky STATUS bit, set by a reset and cleared by CLEAR,
  which the driver checks with the lock-lost bit (marking the clock bad), and say in the
  register map what a reset does to each register and to the counter, so that the driver
  depends on the interface rather than on how a board wires its resets. The driver has no
  suspend and resume yet; with the bit it could tell, on resume, whether the block kept its
  state (and the counter its time) or must be marked bad.
