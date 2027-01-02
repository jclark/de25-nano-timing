import TsSpec.Micro.Clock

namespace TsSpec.Micro.SerialStart

structure State where
  settle : BitVec 8

structure Input where
  rawLock : Bool

def initial (s : State) := s.settle = 0
def qualified (s : State) := s.settle.getLsbD 3
def gate (s : State) := s.settle.getLsbD 7

/-- Clear asynchronously, including losses between system clock edges.
Release divider and deserializers before enabling the fast clock. -/
def step (s : State) (e : Edges) (i : Input) : State :=
  ⟨bif !i.rawLock then 0 else bif e.sys then s.settle.extractLsb' 0 7 ++ 1#1 else s.settle⟩

theorem restart (s : State) (e : Edges) : step s e ⟨false⟩ = ⟨0⟩ := rfl

def startup : Nat → State
  | 0 => ⟨0⟩
  | n + 1 => step (startup n) sys ⟨true⟩

theorem delay (n : Nat) :
    qualified (startup n) = decide (4 ≤ n) ∧ gate (startup n) = decide (8 ≤ n) := by
  by_cases small : n < 8
  · have cases : n = 0 ∨ n = 1 ∨ n = 2 ∨ n = 3 ∨ n = 4 ∨ n = 5 ∨ n = 6 ∨ n = 7 := by omega
    rcases cases with h|h|h|h|h|h|h|h <;> subst n <;> decide
  · have stable (m : Nat) : startup (8 + m) = ⟨255⟩ := by
      induction m with
      | zero => rfl
      | succ m ih => rw [← Nat.add_assoc, startup, ih]; rfl
    have eq : startup n = ⟨255⟩ := by
      simpa [Nat.add_sub_of_le (show 8 ≤ n by omega)] using stable (n - 8)
    rw [eq, decide_eq_true (by omega), decide_eq_true (by omega)]
    decide

end TsSpec.Micro.SerialStart
