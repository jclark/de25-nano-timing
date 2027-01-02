import TsSpec.SkewDriver
import TsSpec.Micro.Late
import TsSpec.Micro.Readback
import TsSpec.Micro.Divide
import TsSpec.CalPort
import TsSpec.DeliveryExample
import TsSpec.SerialDelivery
import TsSpec.MsiService
import TsSpec.Pci
import TsSpec.LongDivision
import TsSpec.Tables
import TsSpec.Startup
import Lean
import TsSpec.Results
import TsSpec.Cycles
import TsSpec.SelectionExamples

/-! Keep the central driver proofs independently checkable by the kernel.
In particular, a new dependency on native evaluation needs review. -/
open Lean TsSpec.Driver

run_cmd do
  let checked := [
    ``Skew.authorized, ``Skew.landed, ``Skew.blocked, ``Skew.applied, ``Skew.stopped,
    ``Probe.skew_supported,
    ``TsSpec.Micro.Divide.quotient,
    ``TsSpec.CalPort.decimal_exact, ``TsSpec.CalPort.exact_readback, ``TsSpec.CalPort.atomic, ``TsSpec.CalPort.independent,
    ``Manual.publish, ``TsSpec.CalPort.rejected, ``TsSpec.CalPort.refused_values, ``TsSpec.CalPort.automatic, ``TsSpec.CalPort.public_event,
    ``TsSpec.Micro.Public.eventWord_eq, ``Probe.setup, ``Calibrated.nominal,
    ``Late.timeout, ``Late.Returned.wait, ``Late.Returned.blocked, ``Late.command, ``Late.Completion.result,
    ``Late.Completion.readback, ``Late.Completion.retry, ``TsSpec.Micro.Public.eventWord_rows,
    ``Record.observed, ``Record.convert, ``Delivery.Reported.public_event,
    ``TsSpec.Micro.Serdes.exact_hit, ``TsSpec.Micro.Serdes.bounded, ``TsSpec.Micro.Serdes.multiple,
    ``TsSpec.Micro.Serdes.gap, ``TsSpec.Micro.Serdes.pair, ``Delivery.serial_delivery,
    ``TsSpec.LongDivision.digit, ``TsSpec.LongDivision.exact,
    ``Pci.authorized, ``Pci.flushed, ``Pci.stopped,
    ``MsiService.masked, ``MsiService.result, ``MsiService.pending,
    ``Delivery.capture_to_notification, ``Delivery.board_delivery, ``Examples.Delivery.edge,
    ``Startup.restored, ``Startup.busy_refuses, ``Startup.Attempt.continues, ``Startup.Attempts.sound,
    ``initial_tables, ``Session.tables, ``Tables.read, ``Session.safe, ``Session.rearm, ``Session.removed, ``Probe.start, ``Probe.channels, ``Probe.names, ``convert.exact, ``Lifetime.Prefix.live,
    ``Enable.authorized, ``Enable.success_masks, ``Enable.other, ``Enable.errors,
    ``History.publish, ``History.boundary, ``Halt.off, ``Lock.Execution.visible, ``Lock.Execution.published,
    ``Memory.missing_readback, ``Memory.Load.after_store, ``Memory.after_readback,
    ``Examples.late_readback, ``Examples.two_cpus, ``Examples.interleaved, ``Examples.readout, ``Examples.lost_enable,
    ``Hub.three_attempts, ``Output.Program.landed, ``interrupt, ``gettime_ok,
    ``Session.snapshotFault, ``Session.irqFault, ``Call.afterFailure,
    ``getcycles_ok, ``readNow_invalid, ``getcycles_gettime, ``Session.cycles, ``cycles_mono, ``cycles_fit,
    ``Hub.crossCycles_valid, ``Hub.crossCycles_changed]
  for decl in checked do
    for ax in ← collectAxioms decl do
      unless [`propext, `Classical.choice, `Quot.sound].contains ax do
        throwError "{decl} depends on {ax}"
  -- The clocked proofs use native bit-vector certificates. Connecting
  -- them to the session must introduce no additional axioms.
  let mut clocked := #[`propext, `Classical.choice, `Quot.sound]
  for decl in [``TsSpec.Micro.Public.transaction, ``TsSpec.Micro.Public.counts,
      ``TsSpec.Micro.Public.read] do
    clocked := clocked ++ (← collectAxioms decl)
  for ax in ← collectAxioms ``TsSpec.Micro.Public.late do
    unless clocked.contains ax do
      throwError "Public.late introduces {ax}"
