# Plan

The FPGA and Linux driver implement [MCTC interface 0.1](interface.md).
The remaining checks on the board are in [TODO.md](TODO.md).

## Open work

- [Driver verification](plan/driver-verification.md). Extend the Lean proofs
  from sampled edges through driver callbacks, including input skew.
  Check the C implementation against the model under Linux memory and
  device ordering rules.
- [Calibration interface](plan/calibration-interface.md). Let the FPGA
  calculate and apply sampler calibration while userspace can inspect,
  save and restore the values. Keep the driver independent of the sampler.
- [Skew calibration](plan/skew-calibration.md).
  Measure the relative delay of each input and check the build's estimates.
  Verify the corrections with a common edge.
- Suspend and resume. The driver currently
  [invalidates the clock](how-it-works.md#linux-driver) on reset or loss of
  lock. Decide when a resume can keep the old time mapping and how to
  recover if [STATUS](interface.md#initialisation-and-failure) shows a
  fault. Account for active timestamp inputs, queued events, calibration
  tables and any pending output pulse.
- [Clock reference control](plan/dpll.md). Expose the counter PLL and its
  inputs through Linux's DPLL subsystem.
- [Cycle counter reads](plan/sys-offset-cycles.md). Give Linux the MCTC
  counter as the clock's cycle counter, for virtual clocks and the
  `PTP_SYS_OFFSET_*_CYCLES` ioctls.
- [Burst averaging](plan/burst-averaging.md). Aim to halve the error in
  a PPS time difference by timing several edges from each input pulse
  with the twelve-phase sampler. Measure the added jitter first.
  A [short delay line](plan/delay-line.md) is a fallback.
- [Port to the MicroPhase PE300](plan/pe300.md). Move the gateware to an
  Artix-7 PCIe card, with cross-timestamps through PCIe PTM.

The base design supplies the [Ethernet PHC output on JP1 pin 6](wiring.md#pps-outputs).
Any choice of another signal for that pin belongs in the base project.

## Completed plans

Move implemented plans to [plan/archive/](plan/archive/). Keep outstanding
measurements in [TODO.md](TODO.md) and move any open design questions to
an active plan. Use the [interface specification](interface.md) and
[how it works](how-it-works.md) for current behaviour.

- [Architecture](plan/archive/architecture.md),
  [register interface](plan/archive/register-interface.md),
  [external timestamps](plan/archive/external-timestamps.md) and
  [bin calibration](plan/archive/bin-calibration.md)
- [10 MHz inputs](plan/archive/10mhz.md),
  [PPS outputs](plan/archive/pps-outputs.md) and
  [periodic output interrupt](plan/archive/perout-irq.md)
- [Verifying SystemVerilog](plan/archive/correct-verilog.md)
