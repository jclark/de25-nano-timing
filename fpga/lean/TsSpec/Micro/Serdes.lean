import Std

namespace TsSpec.Micro.Serdes

structure Word (n : Nat) where
  tick : BitVec 64
  bits : BitVec n

inductive Result where
  | quiet
  | ambiguous
  | edge (tick : BitVec 64) (bin : Nat) (falling : Bool)
  deriving DecidableEq, Repr

/-- Chronological bit zero starts the tick. The next word closes it. -/
def changes {n} (a : Word n) (first : Bool) :=
  (List.range n).filter fun i =>
    a.bits.getLsbD (i) != (if i+1 < n then a.bits.getLsbD (i+1) else first)

def decode {n} (a : Word n) (first : Bool) : Result :=
  match changes a first with
  | [] => .quiet
  | [i] => .edge a.tick i (a.bits.getLsbD i)
  | _ => .ambiguous

def step {n} (prev : Option (Word n)) (w : Word n) (valid : Bool) :=
  if valid then (some w, prev.elim Result.quiet (fun a => decode a (w.bits.getLsbD 0)))
  else (none, Result.quiet)

theorem exact_hit {n} (a : Word n) (b : Bool) (t k f) :
    decode a b = .edge t k f ↔
      changes a b = [k] ∧ t = a.tick ∧ f = a.bits.getLsbD (k) := by
  unfold decode
  split <;> simp_all <;> grind

theorem bounded {n} (a : Word n) (b : Bool) (t k f)
    (h : decode a b = .edge t k f) : k < n := by
  have mem : k ∈ changes a b := by simp [(exact_hit _ _ _ _ _).mp h]
  exact List.mem_range.mp (List.mem_filter.mp mem).1

theorem multiple {n} (a : Word n) (b : Bool) :
    decode a b = .ambiguous ↔ 2 ≤ (changes a b).length := by
  unfold decode
  cases changes a b with
  | nil => simp
  | cons i xs => cases xs <;> simp

theorem gap {n} (p : Option (Word n)) (a b : Word n) :
    (step (step p a false).1 b true).2 = .quiet := rfl

theorem pair {n} (p : Option (Word n)) (a b : Word n) :
    (step (step p a true).1 b true).2 = decode a (b.bits.getLsbD 0) := rfl

end TsSpec.Micro.Serdes
