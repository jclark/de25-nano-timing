import TsSpec.Micro.Delayed

namespace TsSpec.Micro.Crossing

/-- On the first receiving edge only the old or the new toggle is
possible. The result bits can be an arbitrary mixture on that edge.
They must have settled by the next sample. -/
theorem clock_back (s : Fabric.State) (i : Fabric.Input)
    (first : Bool) (word : BitVec 3) (failed : Bool)
    (run : i.resetN) (quiet : i.wr = false) (normal : s.restore = false)
    (pending : s.seen ≠ s.request) (done : i.done = s.request)
    (drained : s.done = s.seen ∧ s.received.first = s.seen ∧ s.received.last = s.seen) :
    let a := Fabric.step s sys {i with done := first, current := word, failure := failed}
    let next := fun r => Fabric.step r sys i
    let b := next a
    let c := next b
    let d := next c
    let f := next d
    Fabric.busy a ∧ Fabric.busy b ∧ Fabric.busy c ∧
      (Fabric.busy d || (d.active == i.current && d.failed == i.failure)) ∧
      !Fabric.busy f ∧ f.active = i.current ∧ f.failed = i.failure := by
  simp only [Fabric.step, Fabric.resync, Fabric.busy, sys, Sync.push, ite_true,
    Fabric.control, Fabric.write, quiet, Bool.false_and, run, normal]
  bv_decide

theorem late_request (s : Reference.State) (i : Reference.Input)
    (run : s.release = 3) (live : i.resetN) (ready : s.phase = Reference.idle)
    (new : i.request ≠ s.done) (clear : s.requests = bif s.done then 3 else 0) :
    let t := Reference.step s Reference.rising {i with request := s.done}
    let next := fun r => Reference.step r Reference.rising i
    let r := next (next (next t))
    r.done ≠ s.done ∨ (Reference.active r ∧ r.done = s.done) := by
  let t := Reference.step s Reference.rising {i with request := s.done}
  have same : t.release = 3 ∧ t.phase = Reference.idle ∧ t.done = s.done ∧
      t.requests = s.requests := by
    simp only [t, Reference.step, Reference.rising, Reference.idle, Reference.boot,
      Reference.acquire, Reference.settle, Reference.hold, Reference.changeMux] at *
    bv_decide
  have a := Progress.request t i same.1 live same.2.1
    (by rw [same.2.2.1]; exact new) (by rw [same.2.2.2, same.2.2.1]; exact clear)
  dsimp only at a
  rw [same.2.2.1] at a
  exact a

end TsSpec.Micro.Crossing
