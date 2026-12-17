import TsSpec.Edge

open TsSpec.Edge

/-- Bit 0 is the preceding level. Bits 1 through 8 form the next window. -/
def main : IO Unit := do
  for word in [:512] do
    let s : Samples := fun k => word.testBit (k - 7)
    let hit := if s 15 && !(prev s 8) then 2 ^ step s 8 else 0
    IO.println s!"{word} {position s 8} {hit}"
