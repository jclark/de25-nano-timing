/-!
# Periodic output in whole ticks

The requested time is d whole ns after the integral part of the anchor.
The anchor contains a further f units of 2⁻³² ns. The driver rejects a
time before the anchor and a target outside the current counter epoch.
-/
namespace TsSpec.Target

def scale : Nat := 2^32
def target (m f d : Nat) := (d * scale - f + m / 2) / m

/-- The two branches of mctc_ticks compute the same rounded quotient. -/
theorem borrow (m f d : Nat) (frac : f < scale) (future : f ≤ d * scale) :
    (if m / 2 < f then ((d - 1) * scale + (m / 2 + scale - f)) / m
     else (d * scale + (m / 2 - f)) / m) = target m f d := by
  unfold target scale at *
  split <;> congr 1 <;> omega

/-- The error is at most half a tick, with a tie always taken later. -/
theorem target_near (m f d : Nat) (hm : 0 < m) (future : f ≤ d * scale) :
    2 * (target m f d * m + f) ≤ 2 * (d * scale) + m ∧
    2 * (d * scale) < 2 * (target m f d * m + f) + m := by
  have a := Nat.div_mul_le_self (d * scale - f + m / 2) m
  have b := Nat.lt_mul_div_succ (d * scale - f + m / 2) hm
  rw [Nat.mul_comm m, Nat.add_mul, Nat.one_mul] at b
  unfold target
  omega

theorem target_mono (m f a b : Nat) (h : a ≤ b) :
    target m f a ≤ target m f b := by
  apply Nat.div_le_div_right
  have := Nat.mul_le_mul_right scale h
  omega

theorem target_step (m f a b : Nat) (hm : 0 < m) (ha : f ≤ a * scale)
    (sep : a * scale + m ≤ b * scale) : target m f a < target m f b := by
  have h₁ := (target_near m f a hm ha).1
  have h₂ := (target_near m f b hm (by omega)).2
  exact Nat.lt_of_mul_lt_mul_right (show target m f a * m < target m f b * m by omega)

end TsSpec.Target
