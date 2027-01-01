# To do

These checks need a board. See [PLAN.md](PLAN.md) for design work.
Besides those below, test transmit and receive on each
[additional UART](doc/how-it-works.md#serial-ports).

## Register interface

- Exercise reset and recovery with the [current core and module](doc/install.md#installation).
  Verify that RESET invalidates the old time mapping, input selections
  and output. Reload the driver and check that the clock works again.

- Check both cycle ioctls across time steps and rate changes. Compare
  precise cycle and PHC readings at the nominal rate, allowing for
  truncation to whole nanoseconds.
- Create a virtual clock. Check that the physical clock accepts time
  and rate changes and that the virtual clock keeps its own time.

## 10 MHz inputs

- Repeat power cycles and check reference selection and lock at startup.
- Try other values of `ref_rate` on channels 16–19. Check the event rate
  for divisors of 10 MHz and the logged fallback to 1 Hz for invalid rates.
- Find the highest event rate that the driver and a program can sustain
  without missed events, and decide whether to raise the 1000 Hz limit on
  `ref_rate`. A use for higher rates is comparing the frequencies of two
  external 10 MHz signals, on pin 1 of each header. One counter times both, so
  its own oscillator cancels in the difference. Averaging many edges reduces the bin
  error, provided the counter runs from a source independent of both
  signals, so that the edges move through the bins. About 10 kHz should be
  enough, because pin noise and temperature drift are likely to dominate beyond that.
- With no source on pin 1, check the pin level and monitor REFOK for several minutes.
- Check that the duty cycle of each 10 MHz signal is close to 50%.
- Load the driver with `clock` set to an absent reference, including one
  disconnected after earlier use. Check the fallback to reference 0.
- Disconnect each active reference in turn. Check that the driver logs
  loss of lock, time reads fail and the system remains responsive.
- Test the MCTC driver probing before the Ethernet driver.
- Use Signal Tap to compare counter PLL lock with reset, measure the lock
  time against the 10 ms limit and inspect the 400 MHz clock during relock.

## Timestamp inputs and delays

- Check [channel calibration](doc/install.md#bin-calibration) with core 0.18
  and module 0.17. Save a table, restore defaults, reload the saved line
  and compare readback. Check that skew survives a burst and that a
  second channel continues reporting events.
- [Compare the skew measurements](plan/skew-calibration.md#accuracy-checks)
  from JP2 pin 40 and JP1 pin 6 on the same image. Check both divider
  modes and repeat the ring measurement with the onboard reference.
- Test both edge directions on channels 1–7 and 9–15.
- Check the [bin widths](doc/how-it-works.md#bin-calibration) independently
  with a PPS source whose phase drifts relative to the counter. Collect
  several thousand edges per input and compare the distribution across
  bins with the oscillator's distribution before rounding to nanoseconds.
- Measure the fixed delay between the timestamp hub's two captures.
- Decide what to do about events still in the FIFO when the clock is set or
  adjusted. The driver converts them with the new time, so they are wrong by
  the size of a step. It could drain the FIFO before the change or keep the
  old mapping for ticks before it.

## Periodic output

Use [JP2 pin 6 and a timestamp input](board/de25-nano/doc/wiring.md#measuring-outputs-against-inputs).

- Measure the combined delay through the output pin, jumper and input path.
- Try periods between 1 ms and 1 s. Test the minimum pulse and gap of 100 ns.
- Run at 1 kHz with busy inputs and compare missed events with the output off.
- Run for an extended period under servo control. Check for missing or
  duplicate pulses and compare each edge with the requested time on the
  2.5 ns grid, allowing for the measured path delay.
- Try a start time in the past, change the request while running and turn it off.
- Keep the FIFO full and check that pulses continue.
- Check the edge shape and pulse width on an oscilloscope.
