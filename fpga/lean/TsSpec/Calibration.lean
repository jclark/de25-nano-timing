import TsSpec.Bus

namespace TsSpec.Bus
open TsSpec.Registers

/-- The completion supplies a frozen histogram after settling. No result
means a failed burst, including timeout. Losing lock aborts the burst. -/
def finishCal (s : State) (result : Option (Nat → Word)) : State :=
  if s.cal.busy then
    let ok := s.ready && result.isSome
    {s with cal := {channel := s.cal.channel, done := ok, counts := result.getD (fun _ => 0)}}
  else s

theorem cal_flags (d : Device) (s : State) :
    let w := (read d s CAL).1
    w.getLsbD 9 = s.cal.busy ∧ w.getLsbD 10 = s.cal.done ∧
      w.extractLsb' 0 5 = BitVec.ofNat 5 s.cal.channel := by
  change s.cal.word.getLsbD 9 = _ ∧ s.cal.word.getLsbD 10 = _ ∧
    s.cal.word.extractLsb' 0 5 = _
  unfold Calibration.word
  generalize BitVec.ofNat 5 s.cal.channel = i
  bv_decide

theorem start_guard (d : Device) (s : State) (w : Word) :
    let i := (w.extractLsb' 0 5).toNat
    (write d s CAL w).2 =
      if w.getLsbD 8 && s.canStart d i then {s with cal := {channel := i, busy := true}}
      else s := by rfl

theorem start (d : Device) (s : State) (w : Word) (go : w.getLsbD 8)
    (allowed : s.canStart d (w.extractLsb' 0 5).toNat) :
    let a := (write d s CAL w).2
    (read d a CAL).1.getLsbD 9 = true ∧ (read d a CAL).1.getLsbD 10 = false ∧
    (read d a CAL_COUNT).1 = 0 ∧ a.cal.channel = (w.extractLsb' 0 5).toNat ∧
    (read d a ENABLE).1.getLsbD a.cal.channel = false ∧
    (read d a FALLING).1.getLsbD a.cal.channel = false := by
  have off := allowed
  simp [State.canStart, State.idle] at off
  rw [start_guard]
  simp only [go, allowed, Bool.and_self, ite_true]
  rw [(cal_flags _ _).1, (cal_flags _ _).2.1]
  exact ⟨rfl, rfl, rfl, trivial, off.2.2.2.1, off.2.2.2.2⟩

theorem busy_start (d : Device) (s : State) (w : Word)
    (busy : (read d s CAL).1.getLsbD 9) : (write d s CAL w).2 = s := by
  rw [(cal_flags _ _).1] at busy
  rw [start_guard]
  simp [State.canStart, busy]

private theorem reserved (s : State) (d : Device) (busy : s.cal.busy) :
    (s.allowed d).getLsbD s.cal.channel = false := by
  simp [State.allowed, busy, BitVec.getLsbD_shiftLeft]

theorem force_off (d : Device) (s : State) (w : Word) (busy : (read d s CAL).1.getLsbD 9) :
    (read d (write d s ENABLE w).2 ENABLE).1.getLsbD s.cal.channel = false ∧
    (read d (write d s FALLING w).2 FALLING).1.getLsbD s.cal.channel = false := by
  rw [(cal_flags _ _).1] at busy
  change (w &&& s.allowed d).getLsbD s.cal.channel = false ∧
    (if d.falling then w &&& s.allowed d else 0).getLsbD s.cal.channel = false
  cases h : d.falling <;> simp [reserved s d busy]

theorem invalid_counts (d : Device) (s : State)
    (invalid : (read d s CAL).1.getLsbD 10 = false ∨ d.bins s.cal.channel ≤ s.calbin) :
    (read d s CAL_COUNT).1 = 0 := by
  rw [(cal_flags _ _).2.1] at invalid
  change (if s.cal.done && s.calbin < d.bins s.cal.channel then s.cal.counts s.calbin else 0) = _
  rcases invalid with h | h
  · simp [h]
  · simp [Nat.not_lt.mpr h]

theorem failed_cal (d : Device) (s : State) (busy : s.cal.busy) (result : Option (Nat → Word))
    (fail : result = none ∨ s.ready = false) :
    let a := finishCal s result
    (read d a CAL).1.getLsbD 9 = false ∧ (read d a CAL).1.getLsbD 10 = false ∧
    (read d a CAL_COUNT).1 = 0 := by
  have no : (finishCal s result).cal.done = false := by
    rcases fail with h | h <;> simp [finishCal, busy, h]
  dsimp only
  rw [(cal_flags _ _).1, (cal_flags _ _).2.1]
  exact ⟨by simp [finishCal, busy], no, invalid_counts d _ (.inl (by rw [(cal_flags _ _).2.1, no]))⟩

theorem completed_cal (d : Device) (s : State) (busy : s.cal.busy) (run : s.ready)
    (counts : Nat → Word) (w : Word) (valid : (w.extractLsb' 0 16).toNat < d.bins s.cal.channel) :
    let a := finishCal s (some counts)
    let b := (write d a CALBIN w).2
    (read d a CAL).1.getLsbD 9 = false ∧ (read d a CAL).1.getLsbD 10 = true ∧
    b.cal = a.cal ∧ (read d b CAL_COUNT).1 = counts (w.extractLsb' 0 16).toNat := by
  dsimp only
  rw [(cal_flags _ _).1, (cal_flags _ _).2.1]
  simp only [finishCal, busy, run, ite_true]
  refine ⟨trivial, rfl, rfl, ?_⟩
  change (if true && (w.extractLsb' 0 16).toNat < d.bins s.cal.channel then
    counts (w.extractLsb' 0 16).toNat else 0) = _
  simp only [valid, decide_true, Bool.and_self, ite_true]

end TsSpec.Bus
