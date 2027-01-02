import TsSpec.Micro.Serdes
open TsSpec.Micro.Serdes

/- A tap is voted with its two immediate neighbours across word boundaries.
   The supported pulse spacing leaves the two distant samples stable. -/
def vote (a b c : Bool) := (a && b) || (b && c) || (a && c)

theorem constant (a : Bool) : vote a a a = a := by cases a <;> rfl

theorem unchanged (a b : Bool) : vote a a b = a ∧ vote a b b = b := by
  cases a <;> cases b <;> decide

-- A single reversal changes ...aaabbb... to ...aababb... .
-- Check all four affected samples. The edge stays in the central interval.
theorem repair (a b : Bool) :
    vote a a b = a ∧ vote a b a = a ∧ vote b a b = b ∧ vote a b b = b := by
  cases a <;> cases b <;> decide

def window (a b : BitVec 64) := (b ++ a).extractLsb' 50 66
def samples (v : BitVec 66) :=
  let x := v.extractLsb' 0 64
  let y := v.extractLsb' 1 64
  let z := v.extractLsb' 2 64
  (x &&& y) ||| (y &&& z) ||| (x &&& z)

theorem aligned (a b : BitVec 64) :
    window a b = b.extractLsb' 0 52 ++ a.extractLsb' 50 14 ∧
    (window a b).extractLsb' 1 64 = b.extractLsb' 0 51 ++ a.extractLsb' 51 13 := by
  unfold window
  bv_decide

-- With the gated FCLK wired directly to CLKDIV and IDES8 the first
-- sample is already at the start of the tick. Delay two whole words.
def push (s : BitVec 8 × BitVec 8) (q : BitVec 8) := (s.2, q)
theorem coarse (s : BitVec 8 × BitVec 8) (a b : BitVec 8) :
    (push (push s a) b).1 = a := rfl

theorem alignedTag (t : BitVec 64) : t + 3 - 3 = t ∧ t + 4 - 4 = t := by bv_decide

-- The shared table has 64 nominal centres. Represent each IDES8 interval
-- with the closest centre just above its midpoint.
theorem coarseCenter (i : Nat) (h : i < 8) :
    8*i + 4 < 64 ∧ 2*(8*i+4)+1 = (2*i+1)*8 + 1 := by omega

-- Generate three consecutive primitive words for an edge after bin k.
-- Exercise the guard bits and bubbles straddling the raw word or tick.
def main : IO Unit := do
  for k in [:64] do
    for bubble in [false,true] do
      for fall in [false,true] do
        let bit := fun i => if i ≤ k + 51 then fall else !fall
        let mut raw := 0
        for i in [:192] do
          let swap := bubble && (i == k+51 || i == k+52)
          if bit i != swap then raw := raw + 2^i
        let a := BitVec.ofNat 64 raw
        let b := BitVec.ofNat 64 (raw / 2^64)
        let c := BitVec.ofNat 64 (raw / 2^128)
        let ends := samples (window a b)
        let next := samples (window b c)
        if decode ⟨0, ends⟩ (next.getLsbD 0) != .edge 0 k fall then
          throw (IO.userError "wrong edge")
        IO.println s!"{a.toNat} {b.toNat} {c.toNat} {k} {fall.toNat}"

  -- A four-sample pulse wholly inside the tick leaves two genuine
  -- transitions after voting, even across the primitive word seam.
  for k in [:60] do
    let raw := 15 * 2^(52+k)
    let a := BitVec.ofNat 64 raw
    let b := BitVec.ofNat 64 (raw / 2^64)
    let v := samples (window a b)
    if decode ⟨0, v⟩ ((samples (window b 0)).getLsbD 0) != .ambiguous then
      throw (IO.userError "missed double edge")
    IO.println s!"{a.toNat} {b.toNat} 0 {k} 0"
