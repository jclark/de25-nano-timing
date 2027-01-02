import TsSpec.Micro.Clock

namespace TsSpec.Micro.DoubleEdge

/-- Bench experiment. The synchronizer changes the end of a pulse.
Its beginning follows the input directly. A step can also occur
between system edges. -/
structure State where
  delay : BitVec 3

structure Input where
  pin : Bool

def initial (s : State) := s.delay = 0
def pulse (s : State) (i : Input) := i.pin ^^ s.delay.getLsbD 2
def step (s : State) (e : Edges) (i : Input) : State :=
  ⟨bif e.sys then s.delay.extractLsb' 0 2 ++ (bif i.pin then 1#1 else 0#1) else s.delay⟩

def sample (s : State) (i : Input) := step s sys i

theorem settled (s : State) (i : Input) :
    pulse (sample (sample (sample s i) i) i) i = false := by
  simp only [pulse, sample, step, sys]; bv_decide

theorem transition (s : State) (i : Input) (quiet : pulse s i = false) :
    pulse s ⟨!i.pin⟩ = true := by
  simp only [pulse] at *
  bv_decide

/-- At 100 MHz the third sampling edge is 20 to 30 ns after a
transition. Even allowing a 5 ns discrepancy in either direction,
both parts of a nominal 50 ns period meet the 25% duty requirement.
This premise needs a physical check, as do input jitter and slew. -/
theorem duty (delay period : Nat) (lo : 15000 ≤ delay) (hi : delay ≤ 35000)
    (early : 49000 ≤ period) (late : period ≤ 51000) :
    period ≤ 4*delay ∧ period ≤ 4*(period-delay) := by omega

end TsSpec.Micro.DoubleEdge
