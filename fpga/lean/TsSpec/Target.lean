/-!
# The periodic output's target (`kernel/driver/ptp_jclark_mctc.c`, `mctc_ns2cyc`)

The clock's time is an anchor and a rate: `d` nanoseconds after the anchor is
`c × m / 2^32` for a count `c` after it (`toNs`), where `m` is the rate (nanoseconds per
count, scaled by `2^32`). For an output edge wanted `d` nanoseconds after the anchor the
driver writes the target

    target = ((d × 2^32 / m) + half) / grid × grid

counts after the anchor: the count at which the clock reads `d`, rounded to the output's
grid of 4 or 8 counts (one period of the counter's clock). `half` is half this grid.

Proved, for every rate `m > 0` and every `d`:
* `target_grid`: the target is on the grid;
* `target_near`: it is within half a grid step of the exact count `d × 2^32 / m` (as a real
  number);
* `target_back`: when half a grid step is at most 2 ns, the
  clock reads within 2 ns of `d` at the target;
* `target_mono`: a later edge never gets an earlier target;
* `target_step`: edges whose exact counts are at least a grid step apart get different targets, the
  later one's greater by at least a grid step.
-/

namespace TsSpec.Target

def S : Nat := 2 ^ 32

/-- Nanoseconds after the anchor at count `c` after it. -/
def toNs (m c : Nat) : Nat := c * m / S

/-- The exact count, rounded down. -/
def count (m d : Nat) : Nat := d * S / m

inductive Grid where
  | four | eight

def half : Grid → Nat
  | .four => 2
  | .eight => 4

variable (g : Grid)

/-- The target for an edge `d` nanoseconds after the anchor. -/
def target (g : Grid) (m d : Nat) : Nat := (count m d + half g) / (2 * half g) * (2 * half g)

theorem target_grid (m d : Nat) : target g m d % (2 * half g) = 0 := by
  cases g <;> simp only [target, half] <;> omega

theorem count_le (m d : Nat) : count m d * m ≤ d * S := Nat.div_mul_le_self _ _

theorem count_gt (m d : Nat) (hm : 0 < m) : d * S < (count m d + 1) * m := by
  unfold count
  have := Nat.lt_mul_div_succ (d * S) hm
  rw [Nat.mul_comm m] at this
  exact this

theorem target_near (m d : Nat) (hm : 0 < m) :
    target g m d * m ≤ d * S + half g * m ∧ d * S < target g m d * m + half g * m := by
  have h1 := count_le m d
  have h2 := count_gt m d hm
  have ht1 : target g m d ≤ count m d + half g := by cases g <;> simp only [target, half] <;> omega
  have ht2 : count m d + 1 ≤ target g m d + half g := by cases g <;> simp only [target, half] <;> omega
  have a := Nat.mul_le_mul_right m ht1
  have b := Nat.mul_le_mul_right m ht2
  rw [Nat.add_mul] at a b h2
  rw [Nat.add_mul] at b
  constructor <;> omega

theorem target_back (m d : Nat) (hm : 0 < m) (h1 : half g * m ≤ 2 * S) :
    toNs m (target g m d) ≤ d + 2 ∧ d ≤ toNs m (target g m d) + 2 := by
  have ⟨a, b⟩ := target_near g m d hm
  have hS : 0 < S := by unfold S; omega
  constructor
  · have : target g m d * m ≤ (d + 2) * S := by rw [Nat.add_mul]; omega
    unfold toNs
    exact Nat.div_le_of_le_mul (by rw [Nat.mul_comm S]; exact this)
  · have h3 := Nat.lt_mul_div_succ (target g m d * m) hS
    have h4 : d * S < (toNs m (target g m d) + 3) * S := by
      unfold toNs
      rw [Nat.add_mul, Nat.mul_comm (target g m d * m / S) S]
      rw [Nat.mul_add] at h3
      omega
    have := Nat.lt_of_mul_lt_mul_right h4
    omega

theorem count_mono (m d1 d2 : Nat) (h : d1 ≤ d2) : count m d1 ≤ count m d2 := by
  unfold count
  exact Nat.div_le_div_right (Nat.mul_le_mul_right S h)

theorem target_mono (m d1 d2 : Nat) (h : d1 ≤ d2) : target g m d1 ≤ target g m d2 := by
  have := count_mono m d1 d2 h
  cases g <;> simp only [target, half] <;> omega

theorem target_step (m d1 d2 : Nat) (h : count m d1 + 2 * half g ≤ count m d2) :
    target g m d1 + 2 * half g ≤ target g m d2 := by
  cases g <;> simp only [target, half] at h ⊢ <;> omega

end TsSpec.Target
