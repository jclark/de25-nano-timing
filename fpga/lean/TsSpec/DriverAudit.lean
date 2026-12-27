import TsSpec.DeliveryExample
import TsSpec.Delivery
import TsSpec.Tables
import Lean
import TsSpec.Results
import TsSpec.Cycles
import TsSpec.SelectionExamples

/-! Keep the central driver proofs independently checkable by the kernel.
In particular, a new dependency on native evaluation needs review. -/
open Lean TsSpec.Driver

run_cmd do
  let checked := [
    ``Delivery.capture_to_notification, ``Delivery.board_delivery, ``Examples.Delivery.edge,
    ``initial_tables, ``Session.tables, ``Tables.read, ``Session.safe, ``Session.removed, ``Probe.start, ``Lifetime.Prefix.live,
    ``Enable.authorized, ``Enable.success_masks, ``Enable.other, ``Enable.errors,
    ``History.publish, ``History.boundary, ``Halt.off, ``Lock.Execution.visible, ``Lock.Execution.published,
    ``Memory.missing_readback, ``Memory.Load.after_store, ``Memory.after_readback,
    ``Examples.two_cpus, ``Examples.interleaved, ``Examples.readout, ``Examples.lost_enable,
    ``Hub.three_attempts, ``Output.Program.landed, ``interrupt, ``gettime_ok,
    ``getcycles_ok, ``readNow_invalid, ``getcycles_gettime, ``Session.cycles, ``cycles_mono, ``cycles_fit,
    ``Hub.crossCycles_valid, ``Hub.crossCycles_changed]
  for decl in checked do
    for ax in ← collectAxioms decl do
      unless [`propext, `Classical.choice, `Quot.sound].contains ax do
        throwError "{decl} depends on {ax}"
