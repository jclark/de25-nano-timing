import TsSpec.MsiService

namespace TsSpec.Driver.Pci
open Micro Micro.Msi

/-- The PCI ID is provisional. Selection also requires an explicit address.
The operator checks the image digest and pin directions separately. -/
structure Facts where
  selected : Bool
  device : Nat
  memory : Bool
  assigned : Bool
  bytes : Nat
  idle : Bool
  signature : Nat
  version : Nat
  transport : Nat
  revision : Nat
  expected : BitVec 128
  image : BitVec 128

def eligible (f : Facts) :=
  f.selected && f.device == 0x4d4322c2 && f.memory && f.assigned && f.bytes == 1048576 && f.idle

inductive Op where
  | read (offset : Nat)
  | post (enable : Bool)
  deriving DecidableEq

def control (enable : Bool) : List Op := [.post enable, .read 0x108]

def probe (f : Facts) : List Op := Id.run do
  unless eligible f do return []
  let id := [Op.read 0]
  unless f.signature == 0x4d435431 do return id
  let ver := id ++ [.read 0x80]
  unless f.version == 2 || f.version == 3 do return ver
  let msi := ver ++ [.read 0x100]
  unless f.transport == 0x4d534931 do return msi
  let rev := msi ++ [.read 0x104]
  unless f.revision == 1 do return rev
  let build := rev ++ [.read 0x110, .read 0x114, .read 0x118, .read 0x11c]
  unless f.expected != 0 && f.image == f.expected do return build
  return build ++ control false

theorem authorized (f : Facts) (v : Bool) :
    Op.post v ∈ probe f ↔ v = false ∧ f.selected ∧ f.device = 0x4d4322c2 ∧ f.memory ∧
      f.assigned ∧ f.bytes = 1048576 ∧ f.idle ∧ f.signature = 0x4d435431 ∧
      (f.version = 2 ∨ f.version = 3) ∧ f.transport = 0x4d534931 ∧ f.revision = 1 ∧
      f.expected ≠ 0 ∧ f.image = f.expected := by
  simp [probe, eligible, control, Bool.and_eq_true, Bool.or_eq_true]
  split <;> try split <;> try split <;> try split <;> try split <;> try split
  all_goals simp [Id.run, pure] <;> grind

/-- One outstanding control write. A read of the same register drains it
before the lock can be released. IRQ and ACK at acceptance are arbitrary. -/
def execute (irq ack : Bool) (p : State × Option Bool) (op : Op) : State × Option Bool :=
  match op, p.2 with
  | .post v, _ => (p.1, some v)
  | .read 0x108, some v => (step p.1 sys ⟨false,true,v,irq,ack⟩, none)
  | _, _ => p

theorem flushed (s : State) (v irq ack : Bool) :
    (control v).foldl (execute irq ack) (s, none) =
      (⟨v, s.busy && !ack, false⟩, none) := by
  simp [control, execute, write]

theorem stopped (s : State) (irq ack : Bool) (xs : List (Bool × Bool)) :
    let t := (control false).foldl (execute irq ack) (s, none)
    MsiService.drain t.1 xs = ⟨false,s.busy && !ack && !xs.any Prod.snd,false⟩ := by
  simp only [flushed, MsiService.masked]

end TsSpec.Driver.Pci
