/-!
# `tsclk`'s detection window (`src/tsclk.sv`)

Each 10 MHz input, synchronised to the board's 50 MHz (`F`), has its rising edges counted
over a gate of `G = 2^19` clocks (10.5 ms); it is present when the count was within `TOL` of
`EXPECT` in the last two gates. The count of an input at `f` Hz is within one of
`f × G / F` (an edge more or less at the gate's ends).

Proved:
* `no_wrap`: a sampled signal rises at most once in two clocks, so a gate's count is at most
  `2^18 + 1` and never wraps the 19-bit counter, whatever the input;
* `accepts`: an input between 9 975 720 and 10 024 356 Hz is always in the window;
* `rejects`: one below 9 975 529 Hz or above 10 024 547 Hz never is. (`EXPECT` is
  104 858, the exact count of 10 MHz being 104 857.6.)
-/

namespace TsSpec.Window

def F : Nat := 50_000_000
def G : Nat := 2 ^ 19
def EXPECT : Nat := 104_858
def TOL : Nat := 256

def inWindow (c : Nat) : Prop := EXPECT - TOL ≤ c ∧ c ≤ EXPECT + TOL

/-- A count `c` of an input at `f` Hz: within one of `f × G / F`. -/
def countOf (f c : Nat) : Prop := c * F < f * G + F ∧ f * G < c * F + F

theorem accepts (f c : Nat) (hc : countOf f c) (lo : 9_975_720 ≤ f) (hi : f ≤ 10_024_356) :
    inWindow c := by
  unfold countOf F G at hc; unfold inWindow EXPECT TOL; omega

theorem rejects (f c : Nat) (hc : countOf f c) (out : f < 9_975_529 ∨ 10_024_547 < f) :
    ¬ inWindow c := by
  unfold countOf F G at hc; unfold inWindow EXPECT TOL; omega

/-- Rising edges of the synchronised input `x` (sampled at clocks 0 .. n): `m2 && !m3`. -/
def rises (x : Nat → Bool) : Nat → Nat
  | 0 => 0
  | n + 1 => rises x n + (if x (n + 1) && !x n then 1 else 0)

theorem rises_le (x : Nat → Bool) (n : Nat) : 2 * rises x n ≤ n + (x n).toNat := by
  induction n with
  | zero => simp [rises]
  | succ n ih =>
    simp only [rises]
    cases h1 : x (n + 1) <;> cases h0 : x n <;> simp_all <;> omega

theorem no_wrap (x : Nat → Bool) : rises x G < 2 ^ 19 := by
  have := rises_le x G
  have : (x G).toNat ≤ 1 := by cases x G <;> simp
  unfold G at *; omega

end TsSpec.Window
