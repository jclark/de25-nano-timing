import TsSpec.Micro.Clock
import TsSpec.Micro.Serdes

namespace TsSpec.Micro.IdesAlign

structure State where
  tailBits : BitVec 4
  filled : BitVec 5

structure Input where
  q : BitVec 14
  cnt : BitVec 64
  locked : Bool
  hit : Bool
  ambiguous : Bool

def initial (s : State) := s.filled = 0
def valid (s : State) := s.filled.getLsbD 4
def hit (s : State) (i : Input) := valid s && i.hit
def ambiguous (s : State) (i : Input) := valid s && i.ambiguous

def step (s : State) (e : Edges) (i : Input) : State :=
  ⟨bif e.fast then i.q.extractLsb' 10 4 else s.tailBits,
   bif !i.locked then 0 else bif e.fast then s.filled.extractLsb' 0 4 ++ 1#1 else s.filled⟩

/-- With CLKDIV/7 and no bitslip, the word begins four half cycles
after the tick boundary. At the receiving edge cnt still holds T+2. -/
def align (s : State) (i : Input) : Serdes.Word 14 :=
  ⟨i.cnt - 2, i.q.extractLsb' 0 10 ++ s.tailBits⟩

theorem recover (s : State) (a b : Input) (expected : BitVec 14) (t : BitVec 64)
    (first : a.q.extractLsb' 10 4 = expected.extractLsb' 0 4)
    (rest : b.q.extractLsb' 0 10 = expected.extractLsb' 4 10)
    (count : b.cnt = t+2) :
    align (step s fast a) b = ⟨t,expected⟩ := by
  simp only [align, step, fast, Bool.cond_true, first, rest, count]
  congr 1 <;> bv_decide

/-- Hide even a previously registered hit when the clock stops. The
first returning clock edge sees an invalid word and clears the decoder. -/
theorem loss (s : State) (e : Edges) (i j : Input) (off : i.locked = false) :
    let next := step s e i
    valid next = false ∧ hit next j = false ∧ ambiguous next j = false := by
  simp [step, valid, hit, ambiguous, off]

theorem refill (s : State) (empty : s.filled = 0) (i : Input) (on : i.locked = true) :
    let advance := fun a => step a fast i
    let a := advance s
    let b := advance a
    let c := advance b
    let d := advance c
    let e := advance d
    valid a = false ∧ valid b = false ∧ valid c = false ∧ valid d = false ∧
      valid e = true ∧ valid (advance e) = true := by
  simp [step, fast, valid, empty, on]

end TsSpec.Micro.IdesAlign
