/- Nominal sample grid for the stand-alone 400 MHz probe.
   One unit is 12.5 ps. Ignore the common input delay. The argument
   is a chronological sample index, including across word boundaries. -/
def code (lane : Nat) := lane * 50 / 4
def instant (i : Nat) := 50 * (i / 4) + code 3 - code (3 - i % 4)

theorem ordered (i : Nat) :
    instant (i+1) = instant i + 12 ∨ instant (i+1) = instant i + 13 := by
  unfold instant code
  omega

theorem wordPeriod (i : Nat) : instant (i+64) = instant i + 800 := by
  unfold instant code
  omega

-- The two-path version uses the same four clocks with delays 0 and 25.
def halfInstant (i : Nat) := 50 * (i / 2) + 25 - 25 * (1 - i % 2)

theorem halfOrdered (i : Nat) : halfInstant i = 25 * i := by
  unfold halfInstant
  omega

-- For each interval emit a stimulus time in ps, referenced to phase zero.
-- Include the common one-step offset in the vendor simulation model.
def main : IO Unit := do
  for i in [:32] do
    let mid := (halfInstant i + halfInstant (i+1)) * 25 / 4
    IO.println s!"{i} {10000 + mid - 26 * 25 / 2}"
  for i in [:64] do
    let mid := (instant i + instant (i+1)) * 25 / 4
    IO.println s!"{i} {10000 + mid - (code 3 + 1) * 25 / 2}"
