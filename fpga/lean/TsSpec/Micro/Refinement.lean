import TsSpec.Micro.Children
import TsSpec.Micro.Registers
import TsSpec.Micro.Pulse

/-! One accepted full-word transfer at the ts port. The hypothesis
about the clock toggle excludes an unsolicited completion. -/
namespace TsSpec.Micro.System
open TsSpec.Registers

def accepted (s : State) (a : Access) :=
  Snapshot.stall s.snap (snapIn s a) = false

theorem next (s : State) (p : Pins) (h : History) (a : Access) (f : Bool)
    (ok : valid s) (order : ordered s) (ready : accepted s a) :
    let t := step s p a ⟨f,true⟩
    view t (remember h a t.reg.result) =
      (background s p f).advance a.clear (transaction s h a).2 := by
  have q := queue s p h a f ok
  obtain ⟨snap, serial, bad⟩ := snapshot s p h a f ok ready
  obtain ⟨irqEn, en, fall, ch, index, reset⟩ := controls s p h a f ok
  obtain ⟨lock, busy, sel, active, fail, lost, measured⟩ := clocks s p h a f order
  have cal := calibration s p h a f
  have out := pulse s p h a f
  have div := divider s p h a f
  unfold transaction
  rw [decode]
  simp only [view, Bus.Background.advance, Bus.State.mk.injEq]
  refine ⟨q, irqEn, en, fall, rfl, div, rfl, ch, index, cal, out, lock, busy,
    sel, active, fail, lost, measured, reset, bad, snap, serial, ?_, ?_⟩
  · funext k
    rcases show k = 0 ∨ k = 1 ∨ 2 ≤ k by omega with rfl | rfl | large
    · simp [step, effects, background, Ring.step, Ring.count, fifoIn, wires, offer, Ring.pending] <;> bv_decide
    · simp [step, effects, background, Ring.step, Ring.count, fifoIn, wires, offer, Ring.pending] <;> bv_decide
    · cases cl : a.clear <;> simp [cl, Nat.not_lt.mpr large, effects, background]
  · simp [effects, background]

/-- Simultaneous fast edges, the write data, address, pins, counter and
pending events are arbitrary. IRQ reflects the pre-access state. -/
theorem implements_bus (s : State) (p : Pins) (h : History) (a : Access) (fastEdge : Bool)
    (ok : valid s) (order : ordered s) (ready : accepted s a) :
    let b := view s h
    let ref := if a.wr then Bus.write device b a.offset a.value
               else Bus.read device b a.offset (response s h a)
    let t := step s p a ⟨fastEdge,true⟩
    t.reg.valid = !a.wr ∧
    (if a.wr then 0 else t.reg.result) = ref.1 ∧
    t.reg.irq = (b.irq && (!b.queue.fifo.isEmpty || (b.pulse.ie && b.pulse.pend))) ∧
    view t (remember h a t.reg.result) = (background s p fastEdge).advance a.clear ref.2 := by
  refine ⟨?_, ?_, irq s p h a fastEdge, next s p h a fastEdge ok order ready⟩
  · unfold accepted at ready
    simp [step, Fabric.step, wires, ready]
  · rw [decode]
    cases rd : a.wr
    · exact data s p h a ok ready rd
    · rfl

/-- The channel mask is reconstructed from CAL at every edge. -/
theorem mask_preserved (c : Calibration.State) (i : Calibration.Input) (e : Edges)
    (mask : c.mask = (bif c.busy then Calibration.one c.channel else 0)) :
    let t := Calibration.step c e i
    t.mask = (bif t.busy then Calibration.one t.channel else 0) := by
  simp only [Calibration.step, Calibration.one] at *
  bv_decide

/-- A clock acknowledgement in the last synchroniser stage must
correspond to an outstanding request. The master holds a stalled NOW
read until accepted. Both conditions concern the pre-edge signals. -/
def follows (s : State) (a : Access) :=
  (s.reg.received.last ≠ s.reg.done → s.reg.received.last = s.reg.request) ∧
  (s.snap.busy → a.read NOW_LO)

theorem preserves (s : State) (p : Pins) (a : Access) (e : Edges)
    (ok : valid s) (order : ordered s) (law : follows s a) :
    valid (step s p a e) ∧ ordered (step s p a e) := by
  have ⟨cap,mask,quiet⟩ := ok
  obtain ⟨ack,hold⟩ := law
  refine ⟨⟨?_,mask_preserved _ _ _ mask,?_⟩,?_⟩
  · cases he : e.sys
    · simpa [step, Ring.step, he] using cap
    · simpa [step, Ring.step, he, sys, fifoIn] using Ring.preserves s.fifo (fifoIn s p a) cap
  · have noSwitch : a.read NOW_LO → Fabric.control (wires s p a) CLKSEL = false := by
      rw [control _ _ _ _ (by decide)]
      simp [Access.read, Access.write]; grind
    cases he : e.sys <;>
      simp only [ordered, Fabric.resync, Fabric.busy, step, Fabric.step, Snapshot.step, snapIn,
        he, ite_true, Bool.false_eq_true, ite_false,
        show {wires s p a with resetN := true} = wires s p a from rfl]
        at order quiet ⊢ <;> bv_decide
  · cases he : e.sys <;>
      simp only [ordered, Fabric.resync, step, Fabric.step, Sync.push, he, ite_true,
        Bool.false_eq_true, ite_false, Fabric.busy] at order ⊢ <;> bv_decide

end TsSpec.Micro.System
