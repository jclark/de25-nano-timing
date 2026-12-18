import TsSpec.Progress
import TsSpec.Micro.Contract
import TsSpec.Micro.Reference

namespace TsSpec.Micro.Progress
open TsSpec.Bus

/-- Maximum inter-edge times in ns, including the first edge. -/
structure Clocks where
  sys : Nat
  ref : Nat
  system : sys ≤ 10
  reference : ref ≤ 20

theorem disable (c : Clocks) (s : Capture.State) (i : Capture.Input)
    (quiet : Capture.off i) (run : i.resetN) (aligned : Bool) :
    Job.disable.By c.sys fun n =>
      Capture.idle (Capture.periods i aligned n s) i ∧
      (Capture.periods i aligned n s).remaining = 0 := by
  refine ⟨7, ?_, Capture.disable_bound s i quiet run aligned⟩
  have := c.system
  simp [Job.limit]; omega

theorem cancel (c : Clocks) (s : Periodic.State) (i : Periodic.Input)
    (off : s.arm = false) (quiet : i.ctrl = false) (aligned : Bool) :
    Job.cancel.By c.sys fun n =>
      (Periodic.view (Periodic.periods i aligned n s)).phase = .idle := by
  have idle := Periodic.cancel_bound s i aligned off quiet
  have low := (Periodic.drain s i aligned 9 off quiet).1
  refine ⟨9, ?_, by simp [Periodic.view, low, idle]⟩
  have := c.system
  simp [Job.limit]; omega

/-- Count the response edge as well as all the stalled edges. -/
theorem snapshot (c : Clocks) (s : Snapshot.State) :
    Job.snapshot.Progress (Snapshot.waiting s) fun xs =>
      ((xs.filter fun x => x.1.sys).length + 1) * c.sys := by
  intro xs pending
  have h := Snapshot.bounded s xs pending
  exact Nat.le_trans (Nat.mul_le_mul (show _ ≤ 257 by omega) c.system) (by decide)

theorem calibration (c : Clocks) (s : Calibration.State)
    (age : s.age.toNat ≤ 65576) :
    Job.calibrate.Progress (Calibration.running s) fun xs =>
      ((xs.filter fun x => x.1.sys).length + 1) * c.sys := by
  intro xs pending
  have h := Calibration.bounded s xs pending age
  exact Nat.le_trans (Nat.mul_le_mul (show _ ≤ 65578 by omega) c.system) (by decide)

theorem arbitration {n : Nat} (depth : Nat) (s : Path.State n) (j : Path.Input n)
    (ch : Fin n) (ok : Path.ordered (s.channel ch) (s.fifo.ack ch))
    (pending : Fifo.pending s.fifo (Path.toFifo s j) ch)
    (xs : List (Edges × Path.Input n))
    (normal : ∀ x ∈ xs, x.2.resetN ∧ x.2.clear = false ∧ x.2.resync = false) :
    Service n (Path.grants depth s xs)
      (∃ q, Path.served depth s ch xs = some (Event.insert q [(Path.toFifo s j).payload ch])) :=
  Path.one_round depth s ch j ok pending xs normal

open Reference

/-- Two complete 19-bit frequency windows after controller reset release. -/
def remaining (s : Reference.State) :=
  (bif s.gates == 0 then 1048576#21 else 524288#21) - s.gate.zeroExtend 21

def unmeasured (s : Reference.State) : List Reference.Input → Prop
  | [] => measured s = false
  | i :: xs => s.release.getLsbD 1 ∧ measured s = false ∧
      unmeasured (Reference.step s rising i) xs

theorem windows (s : Reference.State) (xs : List Reference.Input) (wait : unmeasured s xs) :
    xs.length < (remaining s).toNat := by
  induction xs generalizing s with
  | nil =>
    have pos : 0#21 < remaining s := by unfold remaining; bv_decide
    exact pos
  | cons i xs ih =>
    obtain ⟨run, notYet, more⟩ := wait
    have next : measured (Reference.step s rising i) = false := by
      cases xs with
      | nil => exact more
      | cons => exact more.2.1
    have less : remaining (Reference.step s rising i) < remaining s := by
      simp only [remaining, measured, Reference.step, rising] at next notYet ⊢
      bv_decide
    have dec : (remaining (Reference.step s rising i)).toNat < (remaining s).toNat := less
    have h := ih _ more
    simp; omega

theorem measurement (c : Clocks) (s : Reference.State) :
    Job.measure.Progress (unmeasured s) fun xs =>
      (2 + xs.length + 1) * c.ref + 3 * c.sys := by
  intro xs wait
  have h := windows s xs wait
  have top : (remaining s).toNat ≤ 1048576 := by
    change remaining s ≤ 1048576#21
    unfold remaining
    bv_decide
  exact Nat.le_trans (Nat.add_le_add
    (Nat.mul_le_mul (show _ ≤ 1048578 by omega) c.reference)
    (Nat.mul_le_mul_left 3 c.system)) (by decide)

/-- Three reference edges to observe and dispatch a stable toggle.
Both synchroniser inputs are initially drained. -/
theorem request (s : Reference.State) (i : Reference.Input)
    (run : s.release = 3) (live : i.resetN) (ready : s.phase = Reference.idle)
    (new : i.request ≠ s.done) (clear : s.requests = bif s.done then 3 else 0) :
    let a := Reference.step s rising i
    let b := Reference.step a rising i
    let t := Reference.step b rising i
    t.done ≠ s.done ∨ (Reference.active t ∧ t.done = s.done) := by
  simp only [Reference.step, rising, Reference.active, Reference.idle, hold, changeMux,
    acquire, settle, boot] at *
  bv_decide

/-- Include dispatch, the final completing edge, publication and
one extra receiving cycle in each direction. -/
theorem switching (c : Clocks) (s : Reference.State) :
    Job.switch.Progress (Reference.outstanding s) fun xs =>
      (4 + xs.length + 1) * c.ref + 5 * c.sys := by
  intro xs wait
  have h := Reference.bounded s xs wait
  have top : (Reference.budget s).toNat ≤ 1048644 := Reference.maximum s
  exact Nat.le_trans (Nat.add_le_add
    (Nat.mul_le_mul (show _ ≤ 1048648 by omega) c.reference)
    (Nat.mul_le_mul_left 5 c.system)) (by decide)

theorem release_reset (s : Reference.State) (i j : Reference.Input)
    (a : i.resetN) (b : j.resetN) :
    (Reference.step (Reference.step s rising i) rising j).release = 3 := by
  simp only [Reference.step, rising, a, b]
  bv_decide

theorem measured_back (s : Fabric.State) (i j : Fabric.Input)
    (first : i.measured) :
    (Fabric.step (Fabric.step s sys i) sys j).health.last.getLsbD 1 := by
  simp only [Fabric.step, sys, Sync.push, ite_true]
  bv_decide

/-- The controller holds DONE until the next request. The registered
publication stage follows the two receiving flops and the done register. -/
theorem return_path (s : Fabric.State) (i : Fabric.Input)
    (held : i.done = s.request) (run : i.resetN) (normal : s.restore = false)
    (noWrite : i.wr = false) :
    let next := fun r => Fabric.step r sys i
    Fabric.busy (next (next (next (next s)))) = false := by
  simp only [Fabric.step, Fabric.busy, sys, Sync.push, ite_true, Fabric.control, Fabric.write,
    noWrite, Bool.false_and, run, normal]
  bv_decide

/-- Completion signals used by the clocked bounds, sampled at the bus.
The snapshot operation is a held NOW_LO read. -/
def complete (s : System.State) (p : System.Pins) (a : System.Access) (k : Nat) : Job → Bool
  | .snapshot => !Snapshot.stall s.snap (System.snapIn s a)
  | .disable => Capture.idle (System.lane s k) (System.captureIn s p k)
  | .cancel => Periodic.idle s.pulse
  | .calibrate => !s.cal.busy
  | .measure => s.reg.health.last.getLsbD 1
  | .switch => !Fabric.busy s.reg

theorem visible (s : System.State) (p : System.Pins) (a : System.Access)
    (h : System.History) (k : Nat) (j : Job) (lane : k < System.device.channels)
    (off : j = .cancel → (Periodic.view s.pulse).phase ≠ .armed) :
    complete s p a k j =
      j.test k (!Snapshot.stall s.snap (System.snapIn s a))
        (read System.device (System.view s h) j.offset).1 := by
  rw [← Job.visible _ _ _ _ _ (fun eq => ⟨rfl, off eq⟩)]
  cases j
  case cancel => exact (System.idle_phase s.pulse).symm
  case disable =>
    change _ = ((System.view s h).idle System.device).getLsbD k
    rw [System.idle_word s p h]
    change k < 2 at lane
    rcases (show k = 0 ∨ k = 1 by omega) with rfl | rfl <;>
      simp only [complete, System.lane, System.idle, System.pair, ite_true,
        show (1 : Nat) ≠ 0 by decide, ite_false] <;> bv_decide
  all_goals rfl

end TsSpec.Micro.Progress
