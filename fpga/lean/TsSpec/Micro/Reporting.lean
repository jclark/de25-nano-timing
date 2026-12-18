import TsSpec.Micro.Periodic

/-! A single arm visits the fast clock and returns. Its acknowledgement
takes four system edges. A start notice takes three, so even the last
possible start during cancellation is counted before the return ends. -/
namespace TsSpec.Micro.Periodic

def ordered (s : State) : Prop :=
  let r := s.request
  let a := s.toFast.first
  let b := s.toFast.last
  let c := s.ack.first
  let d := s.ack.last
  let x := s.back.first
  let y := s.back.last
  let p := s.started != s.seen
  let q := s.startSys.first != s.seen
  let t := reported s
  (b = r → a = r) ∧ (c = r → b = r) ∧ (d = r → c = r) ∧
  (x = r → d = r) ∧ (y = r → x = r) ∧
  (s.arm → !s.fired ∧ (r || !y)) ∧
  (t → q) ∧ (q → p) ∧
  (p → !s.fired ∧ (r || y)) ∧ (p → !q → r || d) ∧ (q → !t → r || x) ∧
  ((p || s.fired) → (r || a || b) → b ∧ s.consumed)

theorem configured (s : State) (h : initial s) : ordered s := by
  unfold initial at h
  unfold ordered reported
  bv_decide

theorem preserves (s : State) (i : Input) (e : Edges) (h : ordered s) :
    ordered (step s e i) := by
  simp only [ordered, step, reported, idle, fire, Sync.push, apply_ite Sync.first,
    apply_ite Sync.last] at *
  bv_decide

theorem prior_arm (s : State) (h : ordered s) (n : reported s) :
    (view s).phase = .armed ∨ (view s).phase = .cancelling := by
  have good : idle s = false ∧ s.fired = false := by
    unfold ordered at h
    unfold idle
    bv_decide
  simp [view, good.1, good.2]

theorem turnaround (s : State) (h : ordered s) :
    let back := s.arm || (s.request && !s.back.last) || s.back.first
    ((view s).phase = .idle → back = false) ∧
    ((view s).phase = .armed → back) := by
  unfold ordered at h
  cases a : s.arm <;> cases b : idle s <;> cases c : s.fired <;>
    simp [view, a, b, c] <;> unfold idle at b <;> bv_decide

/-- A report consumes the arming. With reset released, FIRED rules
out another report until a fresh accepted command clears it. -/
theorem once (s : State) (i : Input) (f : Bool) (h : ordered s)
    (live : i.resetN) (done : s.fired || reported s)
    (noArm : ¬(i.ctrl && !i.value.getLsbD 6 && i.value.getLsbD 1 &&
      i.value.getLsbD 0 && idle s && i.locked && !i.switching)) :
    let t := step s ⟨f,true⟩ i
    t.fired ∧ reported t = false := by
  have next := preserves s i ⟨f,true⟩ h
  have set : (step s ⟨f,true⟩ i).fired := by
    simp only [step]
    bv_decide
  refine ⟨set, ?_⟩
  unfold ordered at next
  bv_decide

end TsSpec.Micro.Periodic
