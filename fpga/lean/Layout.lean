import TsSpec.Registers

def main : IO Unit := do
  for r in TsSpec.Registers.layout do
    let mode := match r.access with
      | .ro => "R"
      | .wo => "W"
      | .rw => "RW"
    IO.println s!"{r.name} {r.offset} {mode}"
