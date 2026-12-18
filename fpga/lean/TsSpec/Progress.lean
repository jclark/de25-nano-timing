import TsSpec.Background

/-! Time at the device boundary is in nanoseconds. Each obligation is for
an uninterrupted operation, with the command held while stalled. Disable
and cancel additionally require a healthy, running counter clock. The
other bounds use clocks independent of that counter. -/
namespace TsSpec.Bus

inductive Job where
  | snapshot | disable | cancel | calibrate | measure | switch
  deriving DecidableEq

def Job.limit : Job → Nat
  | .snapshot => 10000
  | .disable | .cancel => 100000
  | .calibrate | .measure | .switch => 100000000

/-- Bus-visible completion, including a negative result. An accepted
NOW read has completed even when it returns the timeout indication. -/
def Job.finished (d : Device) (k : Nat) (accepted : Bool) (s : State) : Job → Bool
  | .snapshot => accepted
  | .disable => (s.idle d).getLsbD k
  | .cancel => s.pulse.phase == .idle
  | .calibrate => !s.cal.busy
  | .measure => s.measured
  | .switch => !s.switching

open Registers

def Job.offset : Job → Nat
  | .snapshot => NOW_LO
  | .disable => IDLE
  | .cancel => PEROUT
  | .calibrate => CAL
  | .measure | .switch => STATUS

def Job.test (k : Nat) (accepted : Bool) (word : Word) : Job → Bool
  | .snapshot => accepted
  | .disable => word.getLsbD k
  | .cancel => !word.getLsbD 2
  | .calibrate => !word.getLsbD 9
  | .measure => word.getLsbD 8
  | .switch => !word.getLsbD 1

/-- After disarming, the driver's BUSY test suffices. While armed
BUSY alone cannot establish that the output is idle. -/
theorem Job.visible (d : Device) (k : Nat) (accepted : Bool) (s : State) (j : Job)
    (off : j = .cancel → d.perout ∧ s.pulse.phase ≠ .armed) :
    j.finished d k accepted s = j.test k accepted (read d s j.offset).1 := by
  cases j
  case cancel =>
    obtain ⟨cap, phase⟩ := off rfl
    change (s.pulse.phase == .idle) = !((if d.perout then s.pulse.word else 0).getLsbD 2)
    simp only [cap, ite_true]
    have bits : s.pulse.word.getLsbD 2 =
        (s.pulse.phase == .cancelling || s.pulse.phase == .returning) := by
      unfold Output.word
      generalize (s.pulse.phase == .armed) = a
      generalize (s.pulse.phase == .cancelling || s.pulse.phase == .returning) = b
      bv_decide
    rw [bits]
    cases eq : s.pulse.phase <;> first | rfl | exact False.elim (phase eq)
  case calibrate =>
    change (!s.cal.busy) = (!s.cal.word.getLsbD 9)
    unfold Calibration.word
    bv_decide
  case switch =>
    change (!s.switching) = (!s.status.getLsbD 1)
    unfold State.status
    generalize BitVec.ofNat 13 s.queue.fifo.length = level
    bv_decide
  case measure =>
    change s.measured = s.status.getLsbD 8
    unfold State.status
    generalize BitVec.ofNat 13 s.queue.fifo.length = level
    bv_decide
  all_goals rfl

/-- Either exhibit a visible completion by the deadline, or bound
every still-waiting prefix including its next service edge. Prefixes
exclude reset and incompatible commands. Both forms rule out a hang
when the required clocks continue. -/
def Job.By (j : Job) (period : Nat) (complete : Nat → Prop) : Prop :=
  ∃ n, n * period ≤ j.limit ∧ complete n

def Job.Progress (j : Job) {α : Type} (waiting : α → Prop)
    (throughNext : α → Nat) : Prop :=
  ∀ xs, waiting xs → throughNext xs ≤ j.limit

theorem Job.no_overrun (j : Job) {α : Type} {waiting : α → Prop}
    {throughNext : α → Nat} (p : j.Progress waiting throughNext)
    (xs : α) (late : j.limit < throughNext xs) : ¬waiting xs :=
  fun w => Nat.not_lt_of_le (p xs w) late

/-- A record pending at arbitration gets one turn per round of grants.
There is no wall-time bound without space and continuing service. -/
def Service (channels grants : Nat) (admitted : Prop) := channels ≤ grants → admitted

/-- The counter is monotone over a selection change. A resolved sample
is dated no later than capture. Once IDLE is observed all captures from
the old selection precede the boundary. A fresh snapshot is at or after
that boundary. No reset, switch or wrap in this interval. -/
structure Interval where
  boundary : Nat
  tick : BitVec 64
  fresh : boundary ≤ tick.toNat

def Interval.old (w : Interval) (r : Event.Event) : Prop :=
  ∃ capture, r.tick.toNat ≤ capture ∧ capture < w.boundary

theorem Interval.earlier (w : Interval) (r : Event.Event) (prior : w.old r) :
    r.tick.toNat < w.tick.toNat := by
  obtain ⟨_, _, _⟩ := prior
  have := w.fresh
  omega

end TsSpec.Bus
