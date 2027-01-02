import TsSpec.Session
import TsSpec.SkewDriver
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
  IO.println "static const int source_contract[] = {"
  for n in [:256] do
    let b := n.testBit
    let v : Skew.View := ⟨b 0,b 1,b 2,b 3,b 4,b 5,if b 6 then 1 else 0,b 7⟩
    let rc := match (Skew.store v 1).2 with
      | .io => "-EIO"
      | .timeout => "-ETIMEDOUT"
      | .busy => "-EBUSY"
      | .success => "0"
    IO.println s!"{rc},"
  IO.println "};"
  IO.println "static const unsigned irq_contract[] = {"
  for n in [:8] do
    let actions := irqActions (n.testBit 0) (n.testBit 1) (n.testBit 2)
    let trace := actions.foldl (fun t a => t * 10 + match a with
      | .mask => 1
      | .service => 2
      | .rearm => 3) 0
    IO.println s!"{trace}u,"
  IO.println "};"
