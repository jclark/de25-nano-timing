import TsSpec.Micro.Clock
import TsSpec.FourPhase

/-! A single four-phase channel up to the capture port. The model
separates sampler strobes from the two alignment clock edges. -/
namespace TsSpec.Micro.Sampler

structure Clock where
  q0 : Bool := false
  q1 : Bool := false
  q2 : Bool := false
  q3 : Bool := false
  align : Bool := false
  quarter : Bool := false

structure State where
  a0 : Bool
  a1 : Bool
  a2 : Bool
  a3 : Bool
  p0 : Sync Bool
  p1 : Sync Bool
  p2 : Sync Bool
  b3 : Bool
  c3 : Bool
  window : Sync (BitVec 4)
  last : Bool
  bin : BitVec 2
  history : Nat → BitVec 64

def initial (s : State) : Prop :=
  s.a0 = false ∧ s.a1 = false ∧ s.a2 = false ∧ s.a3 = false ∧
  s.p0.first = false ∧ s.p0.last = false ∧ s.p1.first = false ∧ s.p1.last = false ∧
  s.p2.first = false ∧ s.p2.last = false ∧ s.b3 = false ∧ s.c3 = false ∧ s.last = false

structure Input where
  sample : Bool
  counter : BitVec 64

def hit (s : State) := s.window.last.getLsbD 3 != s.last
def tick (s : State) := bif s.bin == 3 then s.history 4 else s.history 3

def locate (x : BitVec 4) : BitVec 2 :=
  let bit := fun k => (x.extractLsb' k 1).zeroExtend 2
  3 - (bit 0 + bit 1 + bit 2 + bit 3)

def step (s : State) (e : Clock) (i : Input) : State :=
  let samples := BitVec.ofBool s.c3 ++ BitVec.ofBool s.p2.last ++
    BitVec.ofBool s.p1.last ++ BitVec.ofBool s.p0.last
  let falling := s.window.last.getLsbD 3
  { a0 := bif e.q0 then i.sample else s.a0
    a1 := bif e.q1 then i.sample else s.a1
    a2 := bif e.q2 then i.sample else s.a2
    a3 := bif e.q3 then i.sample else s.a3
    p0 := if e.align then s.p0.push s.a0 else s.p0
    p1 := if e.align then s.p1.push s.a1 else s.p1
    p2 := if e.align then s.p2.push s.a2 else s.p2
    b3 := bif e.quarter then s.a3 else s.b3
    c3 := bif e.align then s.b3 else s.c3
    window := if e.align then s.window.push samples else s.window
    last := bif e.align then falling else s.last
    bin := bif e.align then locate (bif falling then ~~~s.window.first else s.window.first) else s.bin
    history := fun k => bif e.align then
      (if k = 0 then i.counter else s.history (k-1)) else s.history k }

def period (s : State) (cnt : BitVec 64) (x : BitVec 4) :=
  let a := step s {q0 := true, align := true} ⟨x.getLsbD 0, cnt⟩
  let b := step a {q1 := true, quarter := true} ⟨x.getLsbD 1, cnt + 1⟩
  let c := step b {q2 := true} ⟨x.getLsbD 2, cnt + 1⟩
  step c {q3 := true} ⟨x.getLsbD 3, cnt + 1⟩

def pipeline (s : State) (cnt : BitVec 64) (a x b c d f : BitVec 4) :=
  let p := period (period s cnt a) (cnt+1) x
  let q := period (period p (cnt+2) b) (cnt+3) c
  period (period q (cnt+4) d) (cnt+5) f

def quarter (x : BitVec 4) :=
  Edge.quarter (x.getLsbD 0) (x.getLsbD 1) (x.getLsbD 2) (x.getLsbD 3)

theorem bin_index : ∀ x : BitVec 4, (locate x).toNat = (quarter x + 3) % 4 := by decide

private theorem join (x : BitVec 4) :
    BitVec.ofBool (x.getLsbD 3) ++ BitVec.ofBool (x.getLsbD 2) ++
    BitVec.ofBool (x.getLsbD 1) ++ BitVec.ofBool (x.getLsbD 0) = x := by bv_decide

/-- Before the seventh rising edge, the previous and current windows
are aligned. The other windows and initial state are arbitrary. -/
theorem alignment (s : State) (cnt : BitVec 64) (a x b c d f : BitVec 4) (ch : Nat) :
    let p := pipeline s cnt a x b c d f
    let fall := a.getLsbD 3
    hit p = (x.getLsbD 3 != fall) ∧
    (⟨⟨ch, p.last, p.bin.toNat⟩, tick p⟩ : Event.Event) =
      Timestamp.decode ch fall (cnt+6) (quarter (bif fall then ~~~x else x)) := by
  simp only [hit, tick, pipeline, period, step, Sync.push, Bool.cond_true,
    Bool.cond_false, Bool.false_eq_true, ite_true, ite_false, join, Timestamp.decode]
  generalize (bif a.getLsbD 3 then ~~~x else x) = v
  rw [← bin_index]
  have small (v : BitVec 2) : (v.toNat == 3) = (v == 3) := by revert v; decide
  rw [small]
  cases (locate v == 3) <;> simp <;> bv_decide

end TsSpec.Micro.Sampler
