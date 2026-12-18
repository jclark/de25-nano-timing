import TsSpec.Bus

/-! Output transitions are observed on the register side. A rise is
reported at most once, before the cancellation acknowledgement. The
physical target comparison and pulse timing are checked in pout.sby. -/
namespace TsSpec.Bus
open TsSpec.Registers

def started (s : State) := {s with pulse := s.pulse.rise}
def settled (s : State) := {s with pulse := s.pulse.ack}

theorem output_bits (p : Output) :
    p.word.getLsbD 0 = (p.phase == .armed) ∧
    p.word.getLsbD 2 = (p.phase == .cancelling || p.phase == .returning) ∧
    p.word.getLsbD 3 = p.fired ∧ p.word.getLsbD 6 = p.pend ∧
    p.word.extractLsb' 16 8 = p.count := by
  unfold Output.word
  generalize (p.phase == .armed) = a
  generalize (p.phase == .cancelling || p.phase == .returning) = b
  bv_decide

variable (d : Device) (s : State)

theorem output_status (has : d.perout) :
    (read d s PEROUT).1 = s.pulse.word := by
  change (if d.perout then s.pulse.word else 0) = _
  rw [has]; rfl

theorem command (has : d.perout) (w : Word) :
    (write d s PEROUT w).2 = {s with pulse := s.pulse.command w s.ready} := by
  change (if d.perout then program s PEROUT w else s) = _
  rw [has]; rfl

theorem arm (has : d.perout) (run : s.ready) (idle : s.pulse.phase = .idle) :
    let a := (write d s PEROUT 0x23).2
    (read d a PEROUT).1.getLsbD 0 = true ∧ (read d a PEROUT).1.getLsbD 3 = false ∧
    a.pulse.target = s.pulse.target ∧ a.pulse.width = s.pulse.width := by
  rw [command d s has]
  dsimp only
  rw [output_status _ _ has, (output_bits _).1, (output_bits _).2.2.1]
  simp [Output.command, run, idle]

theorem protected_words (busy : s.pulse.phase ≠ .idle) (w : Word) :
    (write d s TARGET_LO w).2 = s ∧ (write d s TARGET_HI w).2 = s ∧
    (write d s WIDTH_LO w).2 = s ∧ (write d s WIDTH_HI w).2 = s := by
  have block (o : Nat) (h : o ≠ PEROUT) : program s o w = s := by simp [program, h, busy]
  change (if d.perout then program s TARGET_LO w else s) = s ∧
    (if d.perout then program s TARGET_HI w else s) = s ∧
    (if d.perout then program s WIDTH_LO w else s) = s ∧
    (if d.perout then program s WIDTH_HI w else s) = s
  rw [block TARGET_LO (by decide), block TARGET_HI (by decide),
      block WIDTH_LO (by decide), block WIDTH_HI (by decide)]
  simp

theorem clear_pending (has : d.perout) (w : Word) (clear : w.getLsbD 6) :
    (write d s PEROUT w).2 = {s with pulse := {s.pulse with pend := false}} := by
  rw [command d s has]
  simp [Output.command, clear]

theorem cancel (has : d.perout) (run : s.ready) (armed : s.pulse.phase = .armed) :
    let a := (write d s PEROUT 0x22).2
    (read d a PEROUT).1.getLsbD 0 = false ∧ (read d a PEROUT).1.getLsbD 2 = true ∧
    a.pulse.phase = .cancelling ∧ a.pulse.en = true ∧ a.pulse.level = s.pulse.level := by
  rw [command d s has]
  dsimp only
  rw [output_status _ _ has, (output_bits _).1, (output_bits _).2.1]
  simp [Output.command, run, armed]

theorem cancel_ack (has : d.perout) (cancelled : s.pulse.phase = .cancelling) :
    let a := settled s
    (read d a PEROUT).1.getLsbD 0 = false ∧ (read d a PEROUT).1.getLsbD 2 = false ∧
    a.pulse.count = s.pulse.count ∧ a.pulse.fired = s.pulse.fired ∧ started a = a := by
  dsimp only
  rw [output_status _ _ has, (output_bits _).1, (output_bits _).2.1]
  simp [settled, Output.ack, started, Output.rise, cancelled]

/-- Also covers a simultaneous PEND clear, which is ordered before the rise. -/
theorem fire (has : d.perout) (en : s.pulse.en)
    (can : s.pulse.phase = .armed ∨ s.pulse.phase = .cancelling) :
    let a := started s
    let status := (read d a PEROUT).1
    status.getLsbD 0 = false ∧ status.getLsbD 2 = true ∧ status.getLsbD 3 = true ∧
    status.getLsbD 6 = true ∧ status.extractLsb' 16 8 = s.pulse.count + 1 ∧
    started a = a ∧ started (write d s PEROUT 0x40).2 = a ∧
    (read d (settled a) PEROUT).1.getLsbD 2 = false ∧
    (settled a).pulse.count = s.pulse.count + 1 ∧ started (settled a) = settled a := by
  dsimp only
  rw [clear_pending _ _ has _ (by decide), output_status _ _ has, output_status _ _ has,
    (output_bits _).1, (output_bits _).2.1, (output_bits _).2.2.1, (output_bits _).2.2.2.1, (output_bits _).2.2.2.2, (output_bits _).2.1]
  rcases can with h | h <;> simp [started, settled, Output.rise, Output.ack, en, h]

theorem quiescent (has : d.perout)
    (armOff : (read d s PEROUT).1.getLsbD 0 = false)
    (busyOff : (read d s PEROUT).1.getLsbD 2 = false) : started s = s := by
  rw [output_status _ _ has, (output_bits _).1] at armOff
  rw [output_status _ _ has, (output_bits _).2.1] at busyOff
  cases h : s.pulse.phase <;> simp_all [started, Output.rise]

theorem rearm_busy (has : d.perout) (run : s.ready) (busy : s.pulse.phase ≠ .idle) :
    let a := (write d s PEROUT 0x23).2
    a.pulse.phase = s.pulse.phase ∧ a.pulse.fired = s.pulse.fired ∧
    a.pulse.target = s.pulse.target ∧ a.pulse.width = s.pulse.width := by
  rw [command d s has]
  simp [Output.command, run, busy]

theorem disable_output (has : d.perout) :
    let a := (write d s PEROUT 0).2
    let w := (read d a PEROUT).1
    w.getLsbD 0 = false ∧ w.getLsbD 6 = false ∧ a.pulse.en = false ∧
    a.pulse.level = false ∧ a.pulse.count = s.pulse.count := by
  rw [command d s has]
  dsimp only
  rw [output_status _ _ has, (output_bits _).1, (output_bits _).2.2.2.1]
  cases h : s.pulse.phase <;> simp [Output.command, h]

end TsSpec.Bus
