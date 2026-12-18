import Std.Tactic.BVDecide

namespace TsSpec.Micro

/-- A simultaneous edge samples the old state on both sides. A clock
may stop for arbitrarily many steps. Only progress results require edges. -/
structure Edges where
  fast : Bool
  sys : Bool

def fast : Edges := ⟨true, false⟩
def sys : Edges := ⟨false, true⟩
def both : Edges := ⟨true, true⟩

structure Sync (α : Type) where
  first : α
  last : α

def Sync.push {α : Type} (s : Sync α) (x : α) : Sync α := ⟨x, s.first⟩

theorem Sync.two {α : Type} (s : Sync α) (x y : α) :
    ((s.push x).push y).last = x := rfl

end TsSpec.Micro
