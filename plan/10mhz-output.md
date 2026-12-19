# A 10 MHz periodic output that follows the MCTC clock

## Goal

Request a 100 ns period and 50 ns pulse through Linux PTP PEROUT on JP2
pin 6. Generate one cycle per 100 ns of **PHC time**, including after
`adjfine()`. With an exact 400 MHz reference, a +10 ppm rate adjustment
should give about 10,000,100 Hz. Dividing the counter clock by 40 or
forwarding the selected 10 MHz reference would stay at 10,000,000 Hz.

Keep the free-running counter, software PHC and existing input calibration.
Only the output generator needs a copy of the PHC rate and phase. This
does not require a hardware servo, a pin multiplexer or a board revision.

## Keep the existing PPS path

The [current output](../how-it-works.md#periodic-output) is well suited
to 1 PPS. Linux schedules the next pulse and the FPGA generates both
edges. The driver requires a period of at least 1 ms and at least 100 ns
each for the pulse and gap. At 10 MHz there is no time to rearm from an
interrupt. Add a capability for autonomous generation on the same output.
Keep the [existing interface](../interface.md#periodic-output) for slow
pulses and older cores. Initially support just 100 ns with 50% duty in
the new mode.

## Generate phase in hardware

Use the exact mapping from [mctc_time_at](../kernel/driver/mctc_time.h).
The multiplier is PHC nanoseconds per raw tick with 32 fractional bits.
Let T(k) be PHC time at tick k, P the period, W the width and A a requested
rising edge. Express all four times in the same fixed-point units.

```text
T(k)       = anchor_time + (k - anchor_tick) * mult
phase(k)   = (T(k) - A) mod P
phase(k+1) = (phase(k) + mult) mod P
high(k)    = phase(k) < W
```

The remainder is nonnegative. Respect a future start by suppressing output
until the first requested rising edge. For a phase request, find the next
edge on that PHC grid. Compute the initial remainder in the driver. For
10 MHz the FPGA needs an add and conditional subtraction each tick. Keep
the remainder across cycles. Rounding each period to a whole tick would
lose the frequency correction. Account for pipeline delay at the pin.

- Stage a complete configuration and commit it at an agreed future raw
  tick K. Transfer it atomically to the counter clock domain. Acknowledge
  acceptance and detect late commands. Do not interrupt Linux per edge.
- On `adjfine()`, compute T(K) using the old mapping, retain the fractional
  phase at K and apply the new multiplier from K onwards. The driver must
  use the same boundary for its PHC mapping. Today it changes rate at a
  snapshot taken before register writes. Moving that boundary requires
  handling reads, queued captures and a second update while one is pending.
  Test that a late write cannot leave two different rates in effect.
- On a time step, stop the old schedule and restart on the new PHC grid.
  Define how to finish an active pulse and skip an edge that is too close.
  Keep the output low during reference switching or loss of lock. Rebuild
  phase from a valid mapping before restarting.

## Edge placement options

1. **400 MHz output register.** Establish correct phase and average
   frequency first. The grid is 2.5 ns. At +10 ppm, most cycles last
   100 ns and one about every 250 µs lasts 97.5 ns. At −10 ppm the
   occasional long cycle lasts 102.5 ns. These deterministic changes
   can create spectral spurs even when the average rate is correct.
2. **Four phases.** Investigate an output serializer or dedicated I/O
   resources to place edges on a nominal 625 ps grid. The four-phase
   input sampler alone does not provide this output capability.
3. **A separate Agilex 5 I/O PLL.** Feed it from the same selected
   reference as the timestamp PLL. Generate nominal 10 MHz and use the
   PHC phase accumulator to schedule advances or delays of the output.
   Keep the timestamp PLL fixed. Establish the initial output phase
   relative to the raw counter and requested start before enabling it.

Altera documents [dynamic phase shifts](https://docs.altera.com/r/docs/813671/25.1.1/clocking-and-pll-user-guide-agilex-5-fpgas-and-socs/pll-reconfiguration-and-dynamic-phase-shift)
through PLL reconfiguration in steps of one eighth of a VCO cycle.
At a candidate 3.2 GHz VCO this is 39.0625 ps per step. This is command
resolution. Actual edge jitter and phase noise require measurement.

| Rate change magnitude | Mean interval for one 39.0625 ps step |
|---:|---:|
| 1 ppm | 39.0625 µs |
| 10 ppm | 3.90625 µs |
| 100 ppm | 390.625 ns |
| 1000 ppm | 39.0625 ns |

The interval equals the step size divided by the fractional rate change.
Advance for a positive correction and delay for a negative one. Derive
the correction from the actual multiplier. Track completed shifts and
retain residual phase error. The table gives the required throughput,
not a guarantee the hardware can achieve it. At the driver's ±1000 ppm
limit, even a single output cycle needs more than two steps on average.

## Experiments and decision criteria

- Check PLL placement, routing to JP2 pin 6 and sustainable command rate
  first. Exercise both directions through repeated phase wraps. Look for
  lost lock, missing edges, runt pulses and phase discontinuities. Check
  whether batching shifts helps throughput at an acceptable jitter cost.
  If the PLL cannot keep up, evaluate the digital alternatives.
- Model phase and atomic updates in Lean before RTL. Compare simulated
  edge times against the PHC mapping over long runs, including zero and
  both signs of adjustment, a rate change near an edge, delayed writes,
  time steps, reference changes and loss of lock. Check for cumulative
  phase error and regress the existing PPS mode.
- Measure the pin against an independent reference with a high-impedance
  receiver. [PPS OUT](../timing-board.md#pps-out-j30) has a 33 Ω series
  resistor. Leave any loopback input's 50 Ω termination off. Check logic
  levels, duty cycle, mean frequency, time error, jitter and spurs.
  A shared-clock loopback can check alignment but cannot establish
  independent reference quality. Use a divider or external instrument
  for continuous 10 MHz measurements to avoid flooding the event FIFO.
