import Std

/- Two 100 MHz clocks from the same reference. A single startup flag
   chooses the initial read phase. From then on both pointers advance
   unconditionally until either PLL loses lock. -/
namespace Transfer

def slot (n : Nat) := n % 8
def advance (i : Nat) := (i+1)%8

theorem next (n : Nat) : advance (slot n) = slot (n+1) := by
  unfold advance slot
  omega

-- A flag launched with word zero crosses three counter registers.
-- Allow a one-cycle ambiguity at the first sampling edge. The route
-- check bounds the path to the first register to less than a period.
theorem safe (n age : Nat) (h : 3 ≤ age) (k : age ≤ 5) :
    slot n ≠ slot (n+age) ∧ n+age < n+8 := by
  unfold slot
  omega

-- State after n writes. Initial RAM contents are unconstrained.
def memory (initial stream : Nat → BitVec 42) : Nat → Nat → BitVec 42
  | 0, j => initial j
  | n+1, j => if slot n = j then stream n else memory initial stream n j

theorem retained (initial stream : Nat → BitVec 42) (n age : Nat)
    (h : 1 ≤ age) (k : age ≤ 7) :
    memory initial stream (n+age) (slot n) = stream n := by
  induction age with
  | zero => omega
  | succ i ih =>
    rw [← Nat.add_assoc, memory]
    by_cases hz : i = 0
    · simp [hz]
    · have ne : slot (n+i) ≠ slot n := by unfold slot; omega
      rw [ite_eq_right ne]
      exact ih (by omega) (by omega)

-- Regardless of initial phase or a one-cycle delay observing startup,
-- the current write cannot collide with the read or overwrite its data.
theorem read (initial stream : Nat → BitVec 42) (n waitCycles : Nat)
    (h : waitCycles ≤ 2) :
    let writes := n + (3 + waitCycles)
    slot writes ≠ slot n ∧ memory initial stream writes (slot n) = stream n := by
  exact ⟨(safe n (3 + waitCycles) (by omega) (by omega)).1.symm,
         retained initial stream n (3 + waitCycles) (by omega) (by omega)⟩

def sync (v : BitVec 3) (flag : Bool) : BitVec 3 :=
  v.extractLsb' 0 2 ++ BitVec.ofBool flag

theorem startup : sync 0 true = 1 ∧ sync 1 true = 3 ∧
    sync 3 true = 7 ∧ sync 7 true = 7 := by decide

-- The existing IDES14 aligner subtracts two ticks. Three complete
-- periods of buffering and one registered read add four more.
theorem tag (t : BitVec 64) : (t + 6 - 4) - 2 = t := by bv_decide

-- Round a fourteen-bin midpoint to the nearest 64-bin midpoint.
def index (i : Nat) := (64*(2*i+1))/28

theorem midpoint (i : Nat) (h : i < 14) :
    index i < 64 ∧ index i < index (i+1) ∧
    14*(2*index i+1) ≤ 64*(2*i+1)+14 ∧
    64*(2*i+1) ≤ 14*(2*index i+1)+14 := by
  unfold index
  omega

end Transfer

def main : IO Unit := do
  for i in [:14] do IO.println (Transfer.index i)
