import Std.Tactic.BVDecide

/-!
# Reading one external timestamp

This layer abstracts the EVT layout. Registers and Protocol add packing
and the STATUS check. The two data reads are actual 32-bit words.
Arrivals here are successful FIFO insertions, in arbitration order.
-/

namespace TsSpec.Event

structure Header where
  channel : Nat
  falling : Bool
  bin : Nat

structure Event where
  header : Header
  tick : BitVec 64

structure State where
  fifo : List Event
  latch : BitVec 64

def insert (s : State) (xs : List Event) : State :=
  { s with fifo := s.fifo ++ xs }

def evt (s : State) : Option Header × State :=
  match s.fifo with
  | [] => (none, s)
  | e :: rest => (some e.header, ⟨rest, e.tick⟩)

def lo (s : State) : BitVec 32 := s.latch.extractLsb' 0 32
def hi (s : State) : BitVec 32 := s.latch.extractLsb' 32 32

def clear (s : State) : State := { s with fifo := [] }
def reset : State := ⟨[], 0⟩

/-- One reader holds the lock. Only insertions can intervene between reads.
On an empty read there are no further reads or intervening operations. -/
def readOne (s : State) (beforeLo beforeHi : List Event) : Option Event × State :=
  match evt s with
  | (none, s') => (none, s')
  | (some h, s') =>
    let a := insert s' beforeLo
    let low := lo a
    let b := insert a beforeHi
    (some ⟨h, hi b ++ low⟩, b)

theorem read_empty (old : BitVec 64) (xs ys : List Event) :
    readOne ⟨[], old⟩ xs ys = (none, ⟨[], old⟩) := rfl

private theorem join_words (x : BitVec 64) :
    x.extractLsb' 32 32 ++ x.extractLsb' 0 32 = x := by
  bv_decide

/-- One occurrence is consumed, including when consecutive events are equal. -/
theorem read_head (e : Event) (rest xs ys : List Event) (old : BitVec 64) :
    readOne ⟨e :: rest, old⟩ xs ys =
      (some e, ⟨rest ++ xs ++ ys, e.tick⟩) := by
  simp only [readOne, evt, insert, lo, hi, join_words]

/-- One service opportunity per list element. Include insertions after HI
and before the next EVT as well as those between the reads. -/
structure Arrivals where
  beforeLo : List Event
  beforeHi : List Event
  afterHi : List Event

def drain (s : State) : List Arrivals → List Event
  | [] => []
  | a :: more =>
    match readOne s a.beforeLo a.beforeHi with
    | (none, _) => []
    | (some e, s') => e :: drain (insert s' a.afterHi) more

/-- An entry with k predecessors is returned on service k + 1, provided
the reader gets that many opportunities without a clear or reset. -/
theorem read_prefix (front rest : List Event) (old : BitVec 64) (ops : List Arrivals)
    (enough : front.length ≤ ops.length) :
    (drain ⟨front ++ rest, old⟩ ops).take front.length = front := by
  induction front generalizing rest old ops with
  | nil => simp
  | cons e front ih =>
    cases ops with
    | nil => simp at enough
    | cons a more =>
      simp only [List.length_cons, Nat.succ_le_succ_iff] at enough
      simp only [List.cons_append, drain, read_head, insert, List.append_assoc,
        List.length_cons, List.take_succ_cons]
      exact congrArg (List.cons e) (ih _ _ _ enough)

/-- The state left by the same sequence of locked reads as drain. -/
def afterReads (s : State) : List Arrivals → State
  | [] => s
  | a :: more =>
    match readOne s a.beforeLo a.beforeHi with
    | (none, s') => s'
    | (some _, s') => afterReads (insert s' a.afterHi) more

/-- Service of precisely the predecessors exposes this occurrence, even
if subsequent events have identical values or arrive between words. -/
theorem at_head (front : List Event) (e : Event) (rest : List Event)
    (old : BitVec 64) (ops : List Arrivals) (enough : front.length ≤ ops.length) :
    ∃ tail latch, afterReads ⟨front ++ e :: rest, old⟩ (ops.take front.length) =
      ⟨e :: tail, latch⟩ := by
  induction front generalizing rest old ops with
  | nil => exact ⟨rest, old, by simp [afterReads]⟩
  | cons a front ih =>
    cases ops with
    | nil => simp at enough
    | cons b more =>
      simp only [List.length_cons, Nat.succ_le_succ_iff] at enough
      simp only [List.length_cons, List.take_succ_cons, List.cons_append,
        afterReads, read_head, insert, List.append_assoc]
      exact ih _ _ _ enough

end TsSpec.Event
