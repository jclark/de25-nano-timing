# Plan

The [architecture plan](plan/architecture.md) leads to the publication milestone.
[Interface 0.1](interface.md) is implemented in the factored RTL and driver.
See the [verification guide](build.md#lean-proofs) for the scope of the
Lean proofs and the [board tests](TODO.md) for the next checks.

The topic plans below record what has been worked out and decided.
Jobs that only need doing are in [TODO.md](TODO.md).

1. **The 10 MHz inputs**: support in the FPGA design and the driver for the timing
   board's 10 MHz inputs ([plan/10mhz.md](plan/10mhz.md)).
2. [Bin calibration](plan/calibration.md#bin-calibration) *(done)* measures where the
   four bins fall within a counter period on each channel.
   [Skew calibration](plan/calibration.md#skew-calibration) remains to be done.
   It will correct the relative delays between inputs before rounding.
3. [Sub-nanosecond timing](plan/subnanosecond.md) preserves the fractional
   part of a calibrated timestamp on a patched kernel.
4. **Producing correct Verilog with AI** *(done)*: writing the design's SystemVerilog and
   verifying that it is correct, not its synthesis
   ([plan/archive/correct-verilog.md](plan/archive/correct-verilog.md)).
5. **A well-defined register interface**, and a driver that depends only on it
   ([plan/register-interface.md](plan/register-interface.md)).
6. **Linux's DPLL subsystem**: the clocks' references visible and controllable through the
   kernel's standard interface for them, in place of a module parameter
   ([plan/dpll.md](plan/dpll.md)).
7. **Making the repository public**: how to describe what this is, the documentation, and
   private details ([plan/public.md](plan/public.md)).
8. **The PPS outputs**: the MCTC's periodic output on JP2 pin 6 is made
   ([plan/pps-outputs.md](plan/pps-outputs.md)); still open is what JP1 pin 6 carries, which
   is the base's, and the delay to the pin.
