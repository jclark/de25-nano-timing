/-!
# The periodic output's target (`kernel/driver/ptp_jclark_mctc.c`, `mctc_ns2cyc`)

The clock's time is an anchor and a rate: `d` nanoseconds after the anchor is
`c × m / 2^32` for a count `c` after it (`toNs`), where `m` is the rate (nanoseconds per
count, scaled by `2^32`). For an output edge wanted `d` nanoseconds after the anchor the
driver writes the target

    target = ((d × 2^32 / m) + 2) / 4 × 4

counts after the anchor: the count at which the clock reads `d`, rounded to the output's
grid of 4 counts (one period of the counter's clock).

Proved, for every rate `m > 0` and every `d`:
* `target_grid`: the target is on the grid;
* `target_near`: it is within 2 counts of the exact count `d × 2^32 / m` (as a real
  number), which is half a grid step, the best a grid of 4 allows;
* `target_back`: when a count is a nanosecond or less (`m ≤ 2^32`, as at 1.6 GHz), the
  clock reads within 2 ns of `d` at the target;
* `target_mono`: a later edge never gets an earlier target;
* `target_step`: edges whose exact counts are 4 or more apart get different targets, the
  later one's greater by 4 at least.
-/

namespace TsSpec.Target

def S : Nat := 2 ^ 32

/-- Nanoseconds after the anchor at count `c` after it. -/
def toNs (m c : Nat) : Nat := c * m / S

/-- The exact count, rounded down. -/
def count (m d : Nat) : Nat := d * S / m

/-- The target for an edge `d` nanoseconds after the anchor. -/
def target (m d : Nat) : Nat := (count m d + 2) / 4 * 4

theorem target_grid (m d : Nat) : target m d % 4 = 0 := by
  unfold target; omega

theorem count_le (m d : Nat) : count m d * m ≤ d * S := Nat.div_mul_le_self _ _

theorem count_gt (m d : Nat) (hm : 0 < m) : d * S < (count m d + 1) * m := by
  unfold count
  have := Nat.lt_mul_div_succ (d * S) hm
  rw [Nat.mul_comm m] at this
  exact this

theorem target_near (m d : Nat) (hm : 0 < m) :
    target m d * m ≤ d * S + 2 * m ∧ d * S < target m d * m + 2 * m := by
  have h1 := count_le m d
  have h2 := count_gt m d hm
  have ht1 : target m d ≤ count m d + 2 := by unfold target; omega
  have ht2 : count m d + 1 ≤ target m d + 2 := by unfold target; omega
  have a := Nat.mul_le_mul_right m ht1
  have b := Nat.mul_le_mul_right m ht2
  rw [Nat.add_mul] at a b h2
  rw [Nat.add_mul] at b
  constructor <;> omega

theorem target_back (m d : Nat) (hm : 0 < m) (h1 : m ≤ S) :
    toNs m (target m d) ≤ d + 2 ∧ d ≤ toNs m (target m d) + 2 := by
  have ⟨a, b⟩ := target_near m d hm
  have hS : 0 < S := by unfold S; omega
  have h2 : 2 * m ≤ 2 * S := Nat.mul_le_mul_left 2 h1
  constructor
  · have : target m d * m ≤ (d + 2) * S := by rw [Nat.add_mul]; omega
    unfold toNs
    exact Nat.div_le_of_le_mul (by rw [Nat.mul_comm S]; exact this)
  · have h3 := Nat.lt_mul_div_succ (target m d * m) hS
    have h4 : d * S < (toNs m (target m d) + 3) * S := by
      unfold toNs
      rw [Nat.add_mul, Nat.mul_comm (target m d * m / S) S]
      rw [Nat.mul_add] at h3
      omega
    have := Nat.lt_of_mul_lt_mul_right h4
    omega

theorem count_mono (m d1 d2 : Nat) (h : d1 ≤ d2) : count m d1 ≤ count m d2 := by
  unfold count
  exact Nat.div_le_div_right (Nat.mul_le_mul_right S h)

theorem target_mono (m d1 d2 : Nat) (h : d1 ≤ d2) : target m d1 ≤ target m d2 := by
  have := count_mono m d1 d2 h
  unfold target; omega

theorem target_step (m d1 d2 : Nat) (h : count m d1 + 4 ≤ count m d2) :
    target m d1 + 4 ≤ target m d2 := by
  unfold target; omega

end TsSpec.Target
