# Plan

The FPGA and Linux driver implement [MCTC interface 0.1](interface.md).
The next milestone is [publication](plan/public.md). The remaining checks
on the board are in [TODO.md](TODO.md).

## Open work

- [Driver verification](plan/driver-verification.md). Check the implementation
  against the [Lean driver model](fpga/lean/driver.md) under Linux memory
  and device ordering rules.
- [Fractional external timestamps](plan/subnanosecond.md#fractional-external-timestamps).
  The driver supplies the fraction on a patched kernel. Use it in an
  application and check the result with a PPS source.
- [Skew calibration](plan/calibration.md#skew-calibration).
  Measure the relative delay of each input and check the build's estimates.
  [Bin calibration](how-it-works.md#bin-calibration) already measures the
  intervals within each channel.
- [Suspend and resume](#suspend-and-resume). Decide how the driver should
  recover when the counter loses continuity.
- [Clock reference control](plan/dpll.md). Expose the counter PLL and its
  inputs through Linux's DPLL subsystem.
- [Cycle counter reads](plan/sys-offset-cycles.md). Give Linux the MCTC
  counter as the clock's cycle counter, for virtual clocks and the
  `PTP_SYS_OFFSET_*_CYCLES` ioctls. Module 0.15 implements it. The
  board checks remain.
- [Faster sampling](plan/subnanosecond.md#sampling-experiments).
  Compare eight phases at 400 MHz and four at 500 MHz with the current
  sampler. A LUT delay line is a further possibility.
- [PHC-tracked 10 MHz output](plan/10mhz-output.md).
  Generate edges in hardware from the driver's time mapping. Investigate
  dynamic PLL phase shifts for finer edge placement.

The base design supplies the [Ethernet PHC output on JP1 pin 6](wiring.md#pps-outputs).
Any choice of another signal for that pin belongs in the base project.

## Suspend and resume

The driver currently [invalidates the clock](how-it-works.md#linux-driver)
on reset or loss of lock. Decide when a resume can keep the old time
mapping and how to recover if [STATUS](interface.md#initialisation-and-failure)
shows a fault. Account for active timestamp inputs, queued events,
calibration tables and any pending output pulse.

## Completed plans

Move implemented plans to [plan/archive/](plan/archive/). Keep outstanding
measurements in [TODO.md](TODO.md) and move any open design questions to
an active plan. Use the [interface specification](interface.md) and
[how it works](how-it-works.md) for current behaviour.

- [Architecture](plan/archive/architecture.md),
  [register interface](plan/archive/register-interface.md) and
  [external timestamps](plan/archive/external-timestamps.md)
- [10 MHz inputs](plan/archive/10mhz.md),
  [PPS outputs](plan/archive/pps-outputs.md) and
  [periodic output interrupt](plan/archive/perout-irq.md)
- [Verifying SystemVerilog](plan/archive/correct-verilog.md)
