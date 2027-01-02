/- The diagnostic captures a contiguous burst into a dual-clock RAM.
   A held request is acknowledged only after all 2048 writes. -/
def period (slow : Bool) := if slow then 100000000 else 100000
def advance (slow : Bool) (phase : Nat) :=
  if phase + 1 ≥ period slow then 0 else phase + 1

theorem wraps (s : Bool) (p : Nat) (h : p < period s) :
    advance s p = (p + 1) % period s := by
  unfold advance
  split
  · have : p + 1 = period s := by omega
    rw [this, Nat.mod_self]
  · exact (Nat.mod_eq_of_lt (by omega)).symm

def drive (mode : Nat) (refLevel : Bool) (phase : Nat) : Bool :=
  match mode with
  | 1 => refLevel
  | 2 | 3 => decide (phase < 100)
  | _ => false

theorem disabled (refLevel : Bool) (p : Nat) : drive 0 refLevel p = false := rfl
theorem direct (refLevel : Bool) (p : Nat) : drive 1 refLevel p = refLevel := rfl

def step (count : Nat) (req start : Bool) :=
  if !req then 0
  else if count < 2048 ∧ (count ≠ 0 ∨ start) then count + 1
  else count

theorem full (start : Bool) : step 2048 true start = 2048 := by
  cases start <;> decide
theorem clear (n : Nat) (s : Bool) : step n false s = 0 := rfl
theorem fill (n : Nat) (s : Bool) (h : n < 2048) (t : n ≠ 0 ∨ s) :
    step n true s = n+1 := by simp [step, h, t]
theorem waiting : step 0 true false = 0 := rfl

def main : IO Unit := do
  for mode in [:4] do
    let slow := mode == 3
    let mut n := 0
    let mut p := period slow - 12
    for i in [:2060] do
      let start := mode < 2 || p == period slow - 8
      let req := decide (i < 2059)
      let next := step n req start
      IO.println s!"{mode} {p} {req.toNat} {n} {next} {(drive mode (i%2 == 1) p).toNat} {advance slow p}"
      n := next
      p := advance slow p
