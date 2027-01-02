import TsSpec.Micro.Serdes
open TsSpec.Micro.Serdes

def main (args : List String) : IO Unit := do
  let [width] := args | throw (IO.userError "expected a bin count")
  let some n := width.toNat? | throw (IO.userError "invalid bin count")
  if n != 4 && n != 8 && n != 14 then throw (IO.userError "unsupported bin count")
  for v in [:2^(n+1)] do
    match decode (n := n) ⟨0, BitVec.ofNat n v⟩ (v.testBit n) with
    | .quiet => IO.println 0
    | .ambiguous => IO.println 1
    | .edge _ k f => IO.println (2 + 2*k + f.toNat)
