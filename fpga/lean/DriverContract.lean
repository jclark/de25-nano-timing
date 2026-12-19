import TsSpec.Ownership

open TsSpec.Driver

def main : IO Unit := do
  IO.println "static const enum decision contract[] = {"
  for n in [:512] do
    let b := n.testBit
    let answer := decideEnable (b 0) (b 1) (b 2) (b 3) (b 4) (b 5) (b 6) (b 7) (b 8)
    let name := match answer with
      | .unsupported => "UNSUPPORTED"
      | .disable => "DISABLE"
      | .waitReady => "WAIT_READY"
      | .fault => "FAULT"
      | .busy => "BUSY"
      | .unchanged => "UNCHANGED"
      | .timeout => "TIMEOUT"
      | .snapshotFault => "SNAPSHOT_FAULT"
      | .install => "INSTALL"
    IO.println s!"{name},"
  IO.println "};"
