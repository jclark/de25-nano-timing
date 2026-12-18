import TsSpec.Micro.Fifo

/-! Concrete representation for the two-channel depth-two equivalence
check. Only unread slots participate in the abstraction relation. -/
namespace TsSpec.Micro.Ring
open TsSpec.Event

abbrev Slot := BitVec 68

structure State where
  wp : BitVec 2
  rp : BitVec 2
  left : Slot
  right : Slot
  first : Bool
  ack : BitVec 2
  missed : BitVec 16
  latch : BitVec 64

def initial (s : State) : Prop :=
  s.ack = 0 ∧ s.first = false

-- The unpacked payload, miss and missed arrays have element 0 in
-- the upper half of the flattened port. Packed masks have bit 0 low.
structure Input where
  resetN : Bool
  clear : Bool
  busy : Bool
  resync : Bool
  pop : Bool
  request : BitVec 2
  falling : BitVec 2
  miss : BitVec 8
  payload : BitVec 132

def level (s : State) := s.wp - s.rp
def head (s : State) := bif s.rp.getLsbD 0 then s.right else s.left
def empty (s : State) := level s == 0
def pending (s : State) (i : Input) := i.request ^^^ s.ack
def put (s : State) (i : Input) :=
  !i.busy && !(level s).getLsbD 1 && pending s i != 0

def winner (s : State) (i : Input) :=
  let p := pending s i
  p.getLsbD 1 && (s.first || !p.getLsbD 0)

def incoming (i : Input) (ch : Bool) : Slot :=
  bif ch then 1#1 ++ i.falling.extractLsb' 1 1 ++ i.payload.extractLsb' 0 66
  else 0#1 ++ i.falling.extractLsb' 0 1 ++ i.payload.extractLsb' 66 66

def header (s : State) :=
  let x := head s
  bif empty s then 0#32 else
    1#1 ++ x.extractLsb' 66 1 ++ 0#13 ++ x.extractLsb' 67 1 ++ 0#14 ++ x.extractLsb' 64 2

def store (s : State) (push pop : Bool) (x : Slot) : State :=
  {s with
    wp := bif push then s.wp + 1 else s.wp
    rp := bif pop && !empty s then s.rp + 1 else s.rp
    left := bif push && !s.wp.getLsbD 0 then x else s.left
    right := bif push && s.wp.getLsbD 0 then x else s.right
    latch := bif pop && !empty s then (head s).extractLsb' 0 64 else s.latch}

def count (s : State) (i : Input) (k : Nat) : BitVec 8 :=
  s.missed.extractLsb' (8*(1-k)) 8 + (i.miss.extractLsb' (4*(1-k)) 4).zeroExtend 8 +
    (bif i.resync && (pending s i).getLsbD k then 1 else 0)

def step (s : State) (e : Edges) (i : Input) : State :=
  let p := put s i
  let ch := winner s i
  let q := store s p i.pop (incoming i ch)
  if e.sys then
    {q with
      wp := bif i.resetN then q.wp else 0
      rp := bif !i.resetN then 0 else bif i.clear then q.wp else q.rp
      latch := bif i.resetN then q.latch else 0
      first := i.resetN && !i.clear && !i.resync && (bif p then !ch else s.first)
      ack := bif i.resync then i.request else
        bif p then s.ack ^^^ (bif ch then 2 else 1) else s.ack
      missed := bif !i.resetN || i.clear then 0 else count s i 0 ++ count s i 1}
  else s

def decode (x : Slot) : Event :=
  ⟨⟨(x.extractLsb' 67 1).toNat, x.getLsbD 66, (x.extractLsb' 64 2).toNat⟩, x.extractLsb' 0 64⟩

def view (s : State) : Event.State :=
  let second := bif s.rp.getLsbD 0 then s.left else s.right
  ⟨if empty s then [] else if level s == 1 then [decode (head s)]
    else [decode (head s), decode second], s.latch⟩

private theorem values (p : BitVec 2) : p = 0 ∨ p = 1 ∨ p = 2 ∨ p = 3 := by bv_decide

set_option maxHeartbeats 1000000 in
theorem store_view (s : State) (push pop : Bool) (x : Slot)
    (valid : level s ≤ 2) (room : push → level s < 2) :
    view (store s push pop x) =
      Fifo.update (view s) true false pop (if push then some (decode x) else none) := by
  rcases values s.wp with w | w | w | w <;> rcases values s.rp with r | r | r | r <;>
    cases push <;> cases pop <;>
    simp [view, store, head, level, empty, Fifo.update, evt, Event.insert, w, r, decode] at *

theorem reset_level (s : State) (i : Input) (reset : i.resetN = false) :
    level (step s sys i) = 0 := by simp [step, level, sys, reset]

theorem preserves (s : State) (i : Input) (valid : level s ≤ 2) :
    level (step s sys i) ≤ 2 := by
  simp only [step, sys, ite_true, store, empty, put, level] at *
  bv_decide

def index (x : Bool) : Fin 2 := bif x then 1 else 0

def abstractState (s : State) : Fifo.State 2 :=
  ⟨view s, index s.first, fun j => s.ack.getLsbD j.val, fun j => s.missed.extractLsb' (8*(1-j.val)) 8⟩

def abstractInput (i : Input) : Fifo.Input 2 :=
  ⟨i.resetN, i.busy, i.resync, i.clear, i.pop, fun j => i.request.getLsbD j.val,
    fun j => decode (incoming i (j == 1)), fun j => i.miss.extractLsb' (4*(1-j.val)) 4⟩

theorem arbitration (s : State) (i : Input) :
    Fifo.grant 2 (abstractState s) (abstractInput i) =
      if put s i then some (index (winner s i)) else none := by
  have test : Fifo.pending (abstractState s) (abstractInput i) =
      fun j => (pending s i).getLsbD j.val := by
    funext j
    simp [abstractState, abstractInput, Fifo.pending, pending]
  have full : decide ((view s).fifo.length ≥ 2) = (level s).getLsbD 1 := by
    rcases values (level s) with h | h | h | h <;> simp [view, empty, h]
  have choose (busy full start : Bool) (p : BitVec 2) :
      (if busy || full then none
       else Fifo.pick (index start) (fun j => p.getLsbD j.val)) =
      if !busy && !full && p != 0 then
        some (index (p.getLsbD 1 && (start || !p.getLsbD 0))) else none := by
    cases busy <;> cases full <;> cases start <;>
      rcases values p with rfl | rfl | rfl | rfl <;> decide
  unfold Fifo.grant
  rw [test]
  have result := choose i.busy ((level s).getLsbD 1) s.first (pending s i)
  conv at result => lhs; rw [← full]
  exact result

theorem transition (s : State) (i : Input) (valid : level s ≤ 2)
    (bus : i.clear → i.pop = false) :
    view (step s sys i) = Fifo.update (view s) i.resetN i.clear i.pop
      (if put s i then some (decode (incoming i (winner s i))) else none) := by
  have room : put s i → level s < 2 := by
    unfold put
    generalize level s = v
    bv_decide
  cases run : i.resetN with
  | false => simp [step, sys, run, view, level, empty, Fifo.update, Event.reset]
  | true =>
    cases cl : i.clear with
    | true => simp [step, sys, run, view, level, empty, Fifo.update, Event.clear, cl, store, bus cl]
    | false =>
      have eq := store_view s (put s i) i.pop (incoming i (winner s i)) valid room
      rw [← eq]
      simp [view, step, sys, run, cl, level, head, empty]

/-- The circular buffer and the list model agree on the entire unread
queue and latched tick, including when a grant and pop coincide. -/
theorem queue_step (s : State) (i : Input) (valid : level s ≤ 2)
    (bus : i.clear → i.pop = false) :
    view (step s sys i) = (Fifo.step 2 (abstractState s) (abstractInput i)).queue := by
  rw [transition s i valid bus]
  simp only [Fifo.step, arbitration]
  cases put s i <;> cases winner s i <;> rfl

private theorem advance (a : Bool) : Arbitration.advance (index a) = index (!a) := by
  cases a <;> decide

private theorem pair (j : Fin 2) : j = 0 ∨ j = 1 := by omega

theorem refinement (s : State) (i : Input) (valid : level s ≤ 2)
    (bus : i.clear → i.pop = false) :
    abstractState (step s sys i) = Fifo.step 2 (abstractState s) (abstractInput i) := by
  have queue := queue_step s i valid bus
  simp only [Fifo.step, arbitration] at queue ⊢
  unfold abstractState
  rw [queue]
  congr 1
  · cases push : put s i <;> cases run : i.resetN <;> cases cl : i.clear <;> cases rs : i.resync <;>
      simp [step, sys, abstractInput, push, advance, run, cl, rs] <;> rfl
  · funext j
    rcases pair j with rfl | rfl <;>
      cases win : winner s i <;> cases push : put s i <;>
      simp [step, sys, win, push, abstractInput, index] <;>
      simp only [winner, put, pending] at * <;> bv_decide
  · funext j
    rcases pair j with rfl | rfl <;>
      simp [step, sys, abstractInput, Fifo.pending, count, pending] <;> bv_decide

theorem output (s : State) : header s = Registers.pack (evt (view s)).1 := by
  have fields (x : Slot) :
      1#1 ++ x.extractLsb' 66 1 ++ 0#13 ++ x.extractLsb' 67 1 ++ 0#14 ++ x.extractLsb' 64 2 =
      Registers.pack (some (decode x).header) := by
    have widen {m n : Nat} (y : BitVec m) : BitVec.ofNat n y.toNat = y.setWidth n := by
      apply BitVec.eq_of_toNat_eq
      simp
    simp only [Registers.pack, decode, widen]
    bv_decide
  cases h : empty s <;> cases l : (level s == 1) <;>
    simp only [view, h, l, header, Bool.cond_false, Bool.cond_true, ite_true, Bool.false_eq_true,
      ite_false, evt, fields] <;> rfl

end TsSpec.Micro.Ring
