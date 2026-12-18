import TsSpec.Micro.Capture

/-! The constrained Gray routes deliver transitions in source order.
Each receiving aperture can overlap at most one increment. Every bit
may choose either side of that increment independently. Multiple fast
increments can occur between apertures. -/
namespace TsSpec.Micro.Gray
open Capture

abbrev Count := BitVec 4

def mix (a b pick : Count) := (gray a &&& ~~~pick) ||| (gray b &&& pick)

theorem coherent (a mask : Count) :
    let v := mix a (a+1) mask
    v = gray a ∨ v = gray (a+1) := by
  unfold mix gray
  bv_decide

/-- A single ambiguous increment is either accounted or owed. Stable
increments between the apertures have all reached the input. -/
structure Window where
  stable : Count
  edge : Bool
  pick : Count

def inc (x : Bool) := (BitVec.ofBool x).zeroExtend 4
def last (base : Count) (w : Window) := base + w.stable + inc w.edge
def sampled (base : Count) (w : Window) :=
  mix (base + w.stable) (last base w) w.pick

def owed (base : Count) (w : Window) :=
  binary (sampled base w) != last base w

theorem endpoint (base : Count) (w : Window) :
    binary (sampled base w) + inc (owed base w) = last base w ∧
    (owed base w → w.edge) := by
  simp only [owed, sampled, last, mix, gray, binary, inc]
  bv_decide

/-- Exact integer accounting, including a wrap of the Gray counter.
At most 14 increments between samples leaves room for one owed edge. -/
theorem delta_exact (base : Count) (w : Window) (debt : Bool)
    (limit : w.stable.toNat + w.edge.toNat ≤ 14) :
    (binary (sampled base w) - (base - inc debt)).toNat + (owed base w).toNat =
      debt.toNat + w.stable.toNat + w.edge.toNat := by
  have bound : w.stable ≤ 14#4 ∧ (w.edge → w.stable ≤ 13#4) := by
    cases h : w.edge <;> simp [h, BitVec.le_def] at limit ⊢ <;> omega
  have eq : (binary (sampled base w) - (base - inc debt)).zeroExtend 6 +
        (inc (owed base w)).zeroExtend 6 =
      (inc debt).zeroExtend 6 + w.stable.zeroExtend 6 + (inc w.edge).zeroExtend 6 := by
    simp only [owed, sampled, last, mix, gray, binary, inc]
    bv_decide
  have nat := congrArg BitVec.toNat eq
  generalize binary (sampled base w) - (base - inc debt) = v at *
  generalize owed base w = q at *
  cases q <;> cases debt <;> cases he : w.edge <;>
    simp [inc, BitVec.toNat_add, he] at nat ⊢ <;> omega

/-- Crossing through the two real stages and subtracting successive
observations has the same effect as the arithmetic above. -/
def receive (s : Capture.State) (i : Capture.Input) (g : Count) :=
  {Capture.step s sys i with counts := s.counts.push g}

theorem pipeline (s : Capture.State) (i : Capture.Input) (a b c : Count) :
    Capture.delta (receive (receive (receive s i a) i b) i c) = binary b - binary a := rfl

def valid (xs : List Window) :=
  ∀ w ∈ xs, w.stable.toNat + w.edge.toNat ≤ 14

def misses (xs : List Window) :=
  (xs.map fun w => w.stable.toNat + w.edge.toNat).sum

def observe (base prev : Count) : List Window → Nat × Count × Count
  | [] => (0, base, prev)
  | w :: xs =>
    let value := binary (sampled base w)
    let rest := observe (last base w) value xs
    ((value - prev).toNat + rest.1, rest.2)

/-- A reset-free observation stream. Only the final ambiguous edge
can still be owed. A stable observation accounts for it as well. -/
theorem trace (xs : List Window) (base : Count) (debt : Bool) (ok : valid xs) :
    let result := observe base (base - inc debt) xs
    ∃ remainder : Bool, result.2.1 = result.2.2 + inc remainder ∧
      result.1 + remainder.toNat = debt.toNat + misses xs := by
  induction xs generalizing base debt with
  | nil => exact ⟨debt, by simp only [observe]; bv_decide, by simp [observe, misses]⟩
  | cons w xs ih =>
    have add := delta_exact base w debt (ok w (by simp))
    have same : last base w - inc (owed base w) = binary (sampled base w) := by
      have eq := (endpoint base w).1
      bv_decide
    have tail := ih (last base w) (owed base w) (fun y mem => ok y (by simp [mem]))
    dsimp only at tail
    rw [same] at tail
    obtain ⟨rem, final, sum⟩ := tail
    refine ⟨rem, final, ?_⟩
    simp only [observe, misses, List.map_cons, List.sum_cons] at sum ⊢
    omega

theorem stable (base : Count) (w : Window) (quiet : w.edge = false) :
    binary (sampled base w) = last base w := by
  have e := endpoint base w
  simp only [owed, inc] at e
  bv_decide

/-- If two source transitions overlap, a mixed sample can jump ahead
of the source. Delaying bits independently by a full *system* period
would allow this physically excluded sequence. -/
theorem overlapping : binary (mix 0 2 2) = 3 := by decide

end TsSpec.Micro.Gray
