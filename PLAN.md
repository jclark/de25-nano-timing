# Plan

The FPGA and Linux driver implement [MCTC interface 0.3](doc/interface.md).
The remaining checks on the board are in [TODO.md](TODO.md).

## Open work

- [Driver verification](plan/driver-verification.md). Extend the Lean proofs
  from sampled edges through driver callbacks, including table updates.
  Check the C implementation against the model under Linux memory and
  device ordering rules.
- [Skew calibration](plan/skew-calibration.md).
  Measure the relative delay of each input and check the build's estimates.
  Compare the divided ring with the Ethernet PHC on the same FPGA image.
- Suspend and resume. The driver currently
  [invalidates the clock](doc/how-it-works.md#linux-driver) on reset or loss of
  lock. Decide when a resume can keep the old time mapping and how to
  recover if [STATUS](doc/interface.md#initialisation-and-failure) shows a
  fault. Account for active timestamp inputs, queued events, calibration
  tables and any pending output pulse. Decide how to handle a failed
  cycle read and loss of counter continuity under a virtual clock.
- [Clock reference control](plan/dpll.md). Expose the counter PLL and its
  inputs through Linux's DPLL subsystem.
- [Burst averaging](plan/burst-averaging.md). Aim to halve the error in
  a PPS time difference by timing several edges from each input pulse
  with the twelve-phase sampler. Measure the added jitter first.
  A [short delay line](plan/delay-line.md) is a fallback.
- [Repository restructuring](plan/restructure.md). Separate the shared code
  from the DE25-Nano design, make room for other boards and rename the repository.
- [Tang Mega 138K NEO Dock](plan/tang-mega.md). Start with an eight-input
  PCIe clock on the onboard oscillator. Continue with external references,
  bin calibration, input capacity and guided skew calibration. Optimise
  precision last.
- [Port to the MicroPhase PE300](plan/pe300.md). Move the gateware to an
  Artix-7 PCIe card, with cross-timestamps through PCIe PTM.

The base design supplies the [Ethernet PHC output on JP1 pin 6](board/de25-nano/doc/wiring.md#pps-outputs).
Any choice of another signal for that pin belongs in the base project.

## Completed plans

Move implemented plans to [plan/archive/](plan/archive/). Keep outstanding
measurements in [TODO.md](TODO.md) and move any open design questions to
an active plan. Use the [interface specification](doc/interface.md) and
[how it works](doc/how-it-works.md) for current behaviour.

- [Architecture](plan/archive/architecture.md),
  [register interface](plan/archive/register-interface.md),
  [external timestamps](plan/archive/external-timestamps.md) and
  [bin calibration](plan/archive/bin-calibration.md)
- [10 MHz inputs](plan/archive/10mhz.md),
  [PPS outputs](plan/archive/pps-outputs.md) and
  [periodic output interrupt](plan/archive/perout-irq.md)
- [Calibration interface](plan/archive/calibration-interface.md) and
  [cycle counter reads](plan/archive/sys-offset-cycles.md)
- [Verifying SystemVerilog](plan/archive/correct-verilog.md)
