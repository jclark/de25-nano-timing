import TsSpec.Protocol
import TsSpec.Calibration
namespace TsSpec.Bus
open TsSpec.Registers

private theorem flags (s : State) :
    s.status.getLsbD 7 = s.nowFailed ∧ s.status.getLsbD 1 = s.switching ∧
    s.status.getLsbD 2 = s.failed ∧ s.status.extractLsb' 4 3 = s.active ∧
    s.status.getLsbD 0 = s.locked := by
  unfold State.status
  generalize BitVec.ofNat 13 s.queue.fifo.length = n
  bv_decide

theorem now_ok (d : Device) (s : State) (r : Response)
    (run : s.switching = false) (fresh : r.tag = s.serial) (time : r.elapsed < 10000) :
    let (low, a) := read d s NOW_LO r
    let (high, b) := read d a NOW_HI
    high ++ low = r.tick ∧ b = a ∧ a.queue = s.queue ∧
    (read d b STATUS).1.getLsbD 7 = s.nowFailed := by
  have ok : snapshotRead s r =
      (r.tick.extractLsb' 0 32, {s with snapshot := r.tick, serial := s.serial + 1}) := by
    simp [snapshotRead, run, fresh, time]
  change (let (low, a) := snapshotRead s r
          a.snapshot.extractLsb' 32 32 ++ low = r.tick ∧ a = a ∧ a.queue = s.queue ∧
            a.status.getLsbD 7 = s.nowFailed)
  rw [ok]
  exact ⟨by dsimp; bv_decide, rfl, rfl, (flags _).1⟩

theorem now_timeout (d : Device) (s : State) (r : Response)
    (fail : 10000 ≤ r.elapsed ∨ r.tag ≠ s.serial ∨ s.switching = true) :
    let (low, a) := read d s NOW_LO r
    low = 0 ∧ (read d a NOW_HI).1 = 0 ∧ (read d a STATUS).1.getLsbD 7 = true ∧
    Protocol.healthy (read d a STATUS).1 = false ∧ a.serial = s.serial + 1 := by
  have bad : snapshotRead s r =
      (0, {s with snapshot := 0, nowFailed := true, serial := s.serial + 1}) := by
    rcases fail with h | h | h
    · simp [snapshotRead, Nat.not_lt.mpr h]
    · simp [snapshotRead, h]
    · simp [snapshotRead, h]
  change (let (low, a) := snapshotRead s r
          low = 0 ∧ a.snapshot.extractLsb' 32 32 = 0 ∧ a.status.getLsbD 7 = true ∧
            Protocol.healthy a.status = false ∧ a.serial = s.serial + 1)
  rw [bad]
  exact ⟨rfl, by change (0#64).extractLsb' 32 32 = 0; decide, (flags _).1, by rw [Protocol.status_ok]; simp, rfl⟩

theorem late_reply (d : Device) (s : State) (r late : Response)
    (expired : 10000 ≤ r.elapsed) (old : late.tag = s.serial) :
    let a := (read d s NOW_LO r).2
    (read d a NOW_LO late).1 = 0 := by
  have next : (read d s NOW_LO r).2.serial = s.serial + 1 := (now_timeout d s r (.inl expired)).2.2.2.2
  exact (now_timeout d _ late (.inr (.inl (by rw [old, next]; omega)))).1

/-- A successful completion reports the requested reference locked.
Failure may retain the old reference or fall back to zero. -/
inductive SwitchResult where
  | success
  | failure (fallback locked : Bool)

def complete (s : State) (result : SwitchResult) : State :=
  if s.switching then
    match result with
    | .success => {s with switching := false, active := s.requested, failed := false, locked := true}
    | .failure fallback lock =>
      {s with
        switching := false, active := if fallback then 0 else s.active,
        failed := true, locked := lock}
  else s

theorem switch_guard (d : Device) (s : State) (w : Word)
    (blocked : s.canSwitch d (w.extractLsb' 0 3) = false) :
    (write d s CLKSEL w).2 = s := by
  change (if s.canSwitch d (w.extractLsb' 0 3) then
    {s with requested := w.extractLsb' 0 3, switching := true} else s) = _
  rw [blocked]; rfl

theorem switching (d : Device) (s : State) (w again : Word)
    (accept : s.canSwitch d (w.extractLsb' 0 3)) :
    let a := (write d s CLKSEL w).2
    (read d a CLKSEL).1 = (w.extractLsb' 0 3).zeroExtend 32 ∧
    (read d a STATUS).1.getLsbD 1 = true ∧ (write d a CLKSEL again).2 = a ∧
    (read d a NOW_LO).1 = 0 ∧ a.active = s.active := by
  let a := {s with requested := w.extractLsb' 0 3, switching := true}
  have step : (write d s CLKSEL w).2 = a := by
    change (if s.canSwitch d (w.extractLsb' 0 3) then a else s) = a
    rw [accept]; rfl
  rw [step]
  exact ⟨rfl, (flags a).2.1, switch_guard _ _ _ (by simp [a, State.canSwitch]), rfl, rfl⟩

theorem switch_ok (d : Device) (s : State) (busy : s.switching) :
    let st := (read d (complete s .success) STATUS).1
    st.getLsbD 1 = false ∧ st.getLsbD 2 = false ∧
    st.extractLsb' 4 3 = s.requested ∧ st.getLsbD 0 = true := by
  unfold complete
  rw [busy]
  exact (flags _).2

theorem switch_failure (d : Device) (s : State) (busy : s.switching) (fallback lock : Bool) :
    let st := (read d (complete s (.failure fallback lock)) STATUS).1
    st.getLsbD 1 = false ∧ st.getLsbD 2 = true ∧
    st.extractLsb' 4 3 = (if fallback then 0 else s.active) ∧ st.getLsbD 0 = lock := by
  unfold complete
  rw [busy]
  exact (flags _).2

theorem clear_faults (d : Device) (s : State) :
    let a := (write d s CLEAR 1).2
    (read d a STATUS).1.getLsbD 7 = false ∧
    Protocol.healthy (read d a STATUS).1 = s.ready ∧
    a.snapshot = s.snapshot ∧ a.serial = s.serial := by
  let a := {s with
    queue := Event.clear s.queue, missed := fun _ => 0, uncertain := 0, resetSeen := false, nowFailed := false, lost := false}
  change a.status.getLsbD 7 = false ∧ Protocol.healthy a.status = s.ready ∧
    a.snapshot = s.snapshot ∧ a.serial = s.serial
  rw [(flags a).1, Protocol.status_ok]
  simp [a, State.ready]

theorem sticky_timeout (d : Device) (s : State) (r : Response)
    (bad : (read d s STATUS).1.getLsbD 7) :
    (read d (read d s NOW_LO r).2 STATUS).1.getLsbD 7 = true := by
  change s.status.getLsbD 7 = true at bad
  rw [(flags _).1] at bad
  change (snapshotRead s r).2.status.getLsbD 7 = true
  rw [(flags _).1]
  unfold snapshotRead
  split <;> simp [bad]

theorem switch_conditions (d : Device) (s : State) (w : Word) :
    let ref := w.extractLsb' 0 3
    s.canSwitch d ref = true ↔
      (0 < d.refs ∧ ref.toNat ≤ d.refs) ∧ (read d s STATUS).1.getLsbD 1 = false ∧
      (read d s CAL).1.getLsbD 9 = false ∧ s.pulse.en = false ∧
      (read d s ENABLE).1 = 0 ∧ (read d s FALLING).1 = 0 ∧
      ((read d s STATUS).1.getLsbD 0 = false ∨ (read d s IDLE).1 = d.mask) := by
  have status : (read d s STATUS).1 = s.status := rfl
  rw [status, (flags _).2.1, (flags _).2.2.2.2, (cal_flags _ _).1]
  simp only [State.canSwitch, Bool.and_eq_true, Bool.not_eq_true', Bool.or_eq_true,
    decide_eq_true_eq, beq_iff_eq, and_assoc]
  rfl

end TsSpec.Bus
