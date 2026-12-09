# To do

Jobs that only need doing. Work that needs designing is in [PLAN.md](PLAN.md).

## With the timing board

- **Testing the 10 MHz inputs**, as in [plan/10mhz.md](plan/10mhz.md), "Testing", and:
  - eth0's PHC on the TCXO by the base's setting (`de25-fpga set eth0-clock jp1-3`) while
    the MCTC's counter is on it too: both PHCs at the same rate (channel 20 against the
    counter);
  - `dmesg` names the reference the counter is on; many power cycles;
  - channels 16-19 give events at `ref_rate`, for rates that divide 10 MHz and ones that
    do not (refused); REFOK over minutes with nothing on the SMA, and what pin 1 reads then;
  - the board's 10 MHz signals near 50% duty, as the PLLs need;
  - pulling the SMA source, and a timing board, while each is in use: the lost lock is
    logged, the FPGA PHC gives no time, nothing hangs;
  - the driver loaded again with each `clock` value, including an absent and a pulled
    reference; a reboot (a cold reset of the SoC on this board);
  - the MCTC driver probing before and after eth0, and `PTP_SYS_OFFSET_PRECISE` with the
    counter on a TCXO (the select bit is shared with EMAC1, whose hub it uses);
  - with Signal Tap once: the counter PLL's lock output against its reset, the lock time
    against the 10 ms limit, the 400 MHz while relocking.
- **Testing the existing PPS inputs**: only channel 0 has been tried.
- **Testing the periodic output** (JP2 pin 6), on a board:
  - a 1 Hz output with `testptp`, its edges on channel 21 at whole seconds of the clock,
    and on an input through a jumper (the pin's delay); other periods down to 1 ms, pulse
    widths, a phase;
  - while a servo steers the clock (rate changes every second) and across a step of the
    clock: every edge within the grid of the time asked for, none missing, none doubled;
  - a start time in the past; the request repeated with other values while running; off;
  - with a full FIFO (nothing reading the other channels' events): the output goes on;
  - the pin on an oscilloscope: the edge's shape, and the pulse width.
- **Testing the serial ports**, together with the timing board's UART interface.
