import Std

/-! The high limb starts as the remainder. Push one bit of the low limb
through it per iteration. The caller requires a quotient fitting 64 bits. -/
namespace TsSpec.LongDivision

def push (r d bit : Nat) :=
  let next := 2*r+bit
  if next < d then (0,next) else (1,next-d)

theorem digit (q r d bit : Nat) (h : r < d) (b : bit ≤ 1) (small : d < 2^63) :
    let p := push r d bit
    2*r+bit < 2^64 ∧ p.2 < d ∧ p.1 ≤ 1 ∧
    (2*q+p.1)*d+p.2 = 2*(q*d+r)+bit := by
  simp only [push]
  split <;> simp only [Nat.add_mul, Nat.mul_assoc, Nat.zero_mul, Nat.one_mul] <;> omega

theorem exact (q r d : Nat) (h : r < d) : (q*d+r)/d = q := by
  rw [Nat.add_comm, Nat.add_mul_div_right _ _ (by omega : d > 0), Nat.div_eq_of_lt h, Nat.zero_add]

end TsSpec.LongDivision
