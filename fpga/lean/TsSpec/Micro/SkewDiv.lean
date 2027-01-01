import TsSpec.Micro.Clock

/-! One fast edge is one rising ring edge. Asynchronous stop clears the
release chain even when the oscillator stops. Its last stage releases the
divider on a ring edge. A changing preload spreads the phase of the samples. -/
namespace TsSpec.Micro.SkewDiv

structure State where
  releaseN : BitVec 2
  fixed : BitVec 2
  count : BitVec 16
  random : BitVec 8
  level : Bool

structure Input where
  run : Bool
  fixed : Bool
  burst : Bool
  ethernet : Bool

def power (i : Input) := i.burst || i.run
def sample (s : State) (i : Input) := bif i.run then s.level else i.ethernet

def initial (s : State) := s.releaseN = 0 ∧ s.level = false
def advance (x : BitVec 8) :=
  x.extractLsb' 0 7 ++ BitVec.ofBool (x.getLsbD 7 ^^ x.getLsbD 5 ^^ x.getLsbD 4 ^^ x.getLsbD 3)
def reload (s : State) : BitVec 16 :=
  bif s.fixed.getLsbD 1 then 0 else s.random.zeroExtend 16
def step (s : State) (e : Edges) (i : Input) : State :=
  let reset := !s.releaseN.getLsbD 1
  let flip := s.count == 65535
  {releaseN := bif !i.run then 0 else bif e.fast then s.releaseN.extractLsb' 0 1 ++ 1#1 else s.releaseN
   fixed := bif e.fast then s.fixed.extractLsb' 0 1 ++ BitVec.ofBool i.fixed else s.fixed
   count := bif !e.fast then s.count else bif reset then 0 else bif flip then reload s else s.count + 1
   random := bif !e.fast then s.random else bif reset then 1 else bif flip then advance s.random else s.random
   level := bif reset then false else bif e.fast && flip then !s.level else s.level}

theorem only_terminal (s : State) (i : Input) (run : s.releaseN.getLsbD 1) :
    (step s fast i).level ≠ s.level ↔ s.count = 65535 := by
  simp only [step,fast]; bv_decide

theorem bounded (s : State) : reload s ≤ 255 := by unfold reload; bv_decide

theorem progress (s : State) (i : Input) (run : s.releaseN.getLsbD 1)
    (below : s.count ≠ 65535) : (step s fast i).count = s.count + 1 := by
  simp only [step,fast]; bv_decide

theorem nonzero (x : BitVec 8) (h : x ≠ 0) : advance x ≠ 0 := by
  unfold advance; bv_decide

/-- Bit k records whether preload k occurred before the next state. -/
def visits : Nat → BitVec 8 → Nat → BitVec 8 × Nat
  | 0, x, seen => (x, seen)
  | n+1, x, seen => visits n (advance x) (seen ||| (1 <<< x.toNat))

set_option maxRecDepth 4096 in
theorem period : visits 255 1 0 = (1, 2^256 - 2) := by decide +kernel

theorem reload_on_toggle (s : State) (i : Input) (run : s.releaseN.getLsbD 1)
    (last : s.count = 65535) :
    let t := step s fast i
    t.random = advance s.random ∧
      t.count = (bif s.fixed.getLsbD 1 then 0 else s.random.zeroExtend 16) := by
  simp only [step, fast, run, last, reload]
  simp

theorem stop (s : State) (i : Input) (e : Edges) (off : i.run = false) :
    (step (step s e i) ⟨false,false⟩ i).level = false := by simp [step,off]

end TsSpec.Micro.SkewDiv
