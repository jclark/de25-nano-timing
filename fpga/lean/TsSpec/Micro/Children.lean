import TsSpec.Micro.Advance

namespace TsSpec.Micro.System
open TsSpec.Registers

theorem queue (s : State) (p : Pins) (h : History) (a : Access) (f : Bool) (ok : valid s) :
    Ring.view (step s p a ⟨f,true⟩).fifo = (expected s p h a f).queue := by
  have only : a.clear → a.read EVT = false := by simp [Access.clear, Access.write, Access.read]; grind
  have q := Ring.transition s.fifo (fifoIn s p a) ok.1 only
  change Ring.view (Ring.step s.fifo sys (fifoIn s p a)) = _
  rw [q]
  change Fifo.update (Ring.view s.fifo) true a.clear (a.read EVT) (arriving s) = _
  simp only [expected, Bus.Background.advance, effects, view, background, Fifo.update]
  by_cases c : a.clear
  · simp [c, only c]
  · simp [c]

theorem snapshot (s : State) (p : Pins) (h : History) (a : Access) (f : Bool) (ok : valid s)
    (ready : Snapshot.stall s.snap (snapIn s a) = false) :
    let t := step s p a ⟨f,true⟩
    let next := view t (remember h a t.reg.result)
    let b := expected s p h a f
    next.snapshot = b.snapshot ∧ next.serial = b.serial ∧ next.nowFailed = b.nowFailed := by
  have only : a.read NOW_LO → a.clear = false := by
    simp [Access.clear, Access.write, Access.read]; grind
  simp only [expected, Bus.Background.advance, effects]
  by_cases rd : a.read NOW_LO
  · rw [now s h a ok ready rd]
    have word : (step s p a ⟨f,true⟩).reg.result = Snapshot.low s.snap := by
      have sel : a.sel NOW_LO := (Bool.and_eq_true_iff.mp rd).2
      have r : a.wr = false := by simp [Access.read] at rd; exact rd.1
      have d := data s p h a ok ready r
      change Fabric.data s.reg (wires s p a) = _
      rw [d]
      have dec := decode s h (view s h) a
      have off : a.offset = NOW_LO := by simpa [Access.sel] using sel
      rw [r, off] at dec
      exact (congrArg Prod.fst dec).symm.trans (congrArg Prod.fst (now s h a ok ready rd))
    have done : Snapshot.done s.snap || Snapshot.expired s.snap := by
      simp only [Snapshot.stall, snapIn, rd] at ready
      bv_decide
    simp only [view, remember, word, rd, only rd, ite_true, Bool.false_eq_true, ite_false]
    simp only [step, Snapshot.step, snapIn, rd, only rd, Snapshot.low, ite_true]
    bv_decide
  · simp [view, step, remember, Snapshot.step, snapIn, rd]

theorem starts (s : State) (p : Pins) (h : History) (a : Access) :
    Calibration.accept s.cal (calIn s p a) = start (view s h) a := by
  have test : ∀ (v : BitVec 2) (k : BitVec 5), ((Calibration.one k &&& v) != 0) =
      (decide (k.toNat < 2) && (v.zeroExtend 32).getLsbD k.toNat) := by decide
  simp only [Calibration.accept, calIn, test, start, Bus.State.canStart, Bus.Device.canCal,
    idle_word s p h] at *
  simp only [Bus.State.ready, view, histogram, device] at *
  simp; grind

theorem calibration (s : State) (p : Pins) (h : History) (a : Access) (f : Bool) :
    histogram (step s p a ⟨f,true⟩).cal = (expected s p h a f).cal := by
  have acc := starts s p h a
  have no : s.cal.busy → start (view s h) a = false := by
    rw [← acc]; simp [Calibration.accept]; grind
  simp only [expected, Bus.Background.advance, effects, Bus.Background.calibration, background]
  change histogram (Calibration.step s.cal ⟨f,true⟩ (calIn s p a)) = _
  simp only [histogram, Calibration.step, acc, Calibration.abort, Calibration.finish, ending, success]
  generalize start (view s h) a = go at *
  simp only [calIn, view, histogram]
  by_cases busy : s.cal.busy
  · have disjoint : s.cal.age = 65576 → s.cal.age ≠ 65552 := by bv_decide
    simp [busy, no busy]
    split
    · split <;> simp_all <;> grind
    · simp_all <;> grind
  · cases go <;> simp [busy]

end TsSpec.Micro.System
