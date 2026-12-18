import TsSpec.Micro.Capture
import TsSpec.Micro.Fifo

/-! Composition at the sampler boundary. Both clocks see the pre-edge
state, including on coincident edges. Controls are the current register
outputs. The 66-bit payload specialises this connection to four bins. -/
namespace TsSpec.Micro.Path

structure State (n : Nat) where
  channel : Fin n → Capture.State
  fifo : Fifo.State n

structure Input (n : Nat) where
  resetN : Bool
  switching : Bool
  resync : Bool
  clear : Bool
  pop : Bool
  enable : BitVec 32
  falling : BitVec 32
  divisor : Fin n → BitVec 24
  hit : Fin n → Bool
  fall : Fin n → Bool
  bin : Fin n → BitVec 2
  tick : Fin n → BitVec 64

variable {n : Nat}

def toCapture (s : State n) (i : Input n) (ch : Fin n) : Capture.Input :=
  ⟨i.resetN, i.enable.getLsbD ch.val, i.falling.getLsbD ch.val, s.fifo.ack ch,
   i.hit ch, i.fall ch, i.tick ch, i.bin ch, i.divisor ch⟩

def toFifo (s : State n) (i : Input n) : Fifo.Input n :=
  { resetN := i.resetN, switching := i.switching, resync := i.resync
    clear := i.clear, pop := i.pop
    request := fun j => (s.channel j).wireReq.last
    payload := fun j =>
      let c := s.channel j
      ⟨⟨j.val, c.edge, (c.data.extractLsb' 64 2).toNat⟩, c.data.extractLsb' 0 64⟩
    misses := fun j => Capture.delta (s.channel j) }

def step (depth : Nat) (s : State n) (e : Edges) (i : Input n) : State n :=
  ⟨fun j => Capture.step (s.channel j) e (toCapture s i j),
   if e.sys then Fifo.step depth s.fifo (toFifo s i) else s.fifo⟩

/-- One toggle in flight. The six points around the ring consist of
a prefix of the new value followed by a suffix of the previous one.
The producer cannot overwrite a payload still awaiting arbitration. -/
def ordered (c : Capture.State) (ack : Bool) : Prop :=
  let x := c.request
  let a := c.wireReq.first == x
  let b := c.wireReq.last == x
  let k := ack == x
  let m := c.ack.first == x
  let f := c.ack.last == x
  (b → a) ∧ (k → b) ∧ (m → k) ∧ (f → m)

theorem configured (c : Capture.State) (config : Capture.initial c) : ordered c false := by
  unfold Capture.initial at config
  unfold ordered
  bv_decide

theorem toggle (c : Capture.State) (i : Capture.Input) (e : Edges)
    (h : ordered c i.ack) (take : Bool) :
    ordered (Capture.step c e i) (bif e.sys && take then c.wireReq.last else i.ack) := by
  simp only [ordered, Capture.step, Capture.free, Sync.push, apply_ite Sync.first,
    apply_ite Sync.last] at *
  bv_decide

theorem invariant (depth : Nat) (s : State n) (e : Edges) (i : Input n) (ch : Fin n)
    (h : ordered (s.channel ch) (s.fifo.ack ch)) :
    let a := step depth s e i
    ordered (a.channel ch) (a.fifo.ack ch) := by
  let take := i.resync || Fifo.grant depth s.fifo (toFifo s i) == some ch
  have next := toggle (s.channel ch) (toCapture s i ch) e h take
  have eq : (step depth s e i).fifo.ack ch =
      (bif e.sys && take then (s.channel ch).wireReq.last else (toCapture s i ch).ack) := by
    change (if e.sys then Fifo.step depth s.fifo (toFifo s i) else s.fifo).ack ch = _
    cases he : e.sys
    · rfl
    · change (if take then (s.channel ch).wireReq.last else s.fifo.ack ch) = _
      cases take <;> rfl
  dsimp only
  rw [eq]
  exact next

/-- The toggle registers start equal at configuration. A bus reset
does not reinitialise the handshake. Resets and resyncs may occur in xs. -/
theorem ordered_trace (depth : Nat) (s : State n) (ch : Fin n)
    (initial : ordered (s.channel ch) (s.fifo.ack ch)) (xs : List (Edges × Input n)) :
    let a := xs.foldl (fun st x => step depth st x.1 x.2) s
    ordered (a.channel ch) (a.fifo.ack ch) := by
  induction xs generalizing s with
  | nil => exact initial
  | cons x xs ih => exact ih _ (invariant depth s x.1 x.2 ch initial)

theorem no_overwrite (depth : Nat) (s : State n) (e : Edges) (i : Input n) (ch : Fin n)
    (h : ordered (s.channel ch) (s.fifo.ack ch)) (waiting : Fifo.pending s.fifo (toFifo s i) ch) :
    let a := step depth s e i
    (a.channel ch).data = (s.channel ch).data ∧ (a.channel ch).edge = (s.channel ch).edge := by
  have blocked : Capture.free (s.channel ch) = false := by
    change ((s.channel ch).wireReq.last != s.fifo.ack ch) = true at waiting
    unfold ordered at h
    unfold Capture.free
    bv_decide
  exact (Capture.held _ e (toCapture s i ch) blocked).2

/-- A newly accepted event has two system edges to travel. Fast clock
activity, including coincident edges, does not change this countdown. -/
def travelling (s : State n) (ch : Fin n) (k : Nat) (data : BitVec 66) (edge : Bool) :=
  let c := s.channel ch
  c.data = data ∧ c.edge = edge ∧ c.request ≠ s.fifo.ack ch ∧
    (c.wireReq.first = c.request ↔ k < 2) ∧ (c.wireReq.last = c.request ↔ k = 0)

theorem issue (depth : Nat) (s : State n) (i : Input n) (ch : Fin n)
    (h : ordered (s.channel ch) (s.fifo.ack ch)) (free : Capture.free (s.channel ch))
    (hit : Capture.selected (s.channel ch) (toCapture s i ch)) :
    travelling (step depth s fast i) ch 2 (i.bin ch ++ i.tick ch) (i.fall ch) := by
  simp only [travelling, step, fast, Capture.step, hit, free, Bool.true_and, Bool.cond_true,
    Bool.false_eq_true, ite_false]
  simp only [toCapture]
  unfold ordered at h
  unfold Capture.free at free
  simp
  bv_decide

theorem crossing (depth : Nat) (s : State n) (e : Edges) (i : Input n) (ch : Fin n)
    (k : Nat) (data : BitVec 66) (edge : Bool)
    (h : ordered (s.channel ch) (s.fifo.ack ch)) (flight : travelling s ch (k+1) data edge)
    (bound : k < 2) :
    travelling (step depth s e i) ch (if e.sys then k else k+1) data edge := by
  have ahead : (s.channel ch).request ≠ s.fifo.ack ch := flight.2.2.1
  have behind : (s.channel ch).wireReq.last ≠ (s.channel ch).request :=
    fun eq => Nat.succ_ne_zero k (flight.2.2.2.2.mp eq)
  have early : (s.channel ch).wireReq.last = s.fifo.ack ch := by
    bv_decide
  have ack : (step depth s e i).fifo.ack ch = s.fifo.ack ch := by
    cases hs : e.sys <;> simp [step, hs, Fifo.step, toFifo, early]
  have blocked : Capture.free (s.channel ch) = false := by
    unfold ordered at h
    unfold Capture.free
    bv_decide
  unfold travelling
  rw [ack]
  rcases show k = 0 ∨ k = 1 by omega with rfl | rfl <;> cases hs : e.sys <;>
    simp [step, Capture.step, Sync.push, hs, blocked, travelling] at flight ⊢ <;> grind

theorem arrived (s : State n) (i : Input n) (ch : Fin n) (bin : BitVec 2)
    (tick : BitVec 64) (edge : Bool) (flight : travelling s ch 0 (bin ++ tick) edge) :
    Fifo.pending s.fifo (toFifo s i) ch ∧
      (toFifo s i).payload ch = ⟨⟨ch.val, edge, bin.toNat⟩, tick⟩ := by
  simp [travelling] at flight
  have upper : (bin ++ tick).extractLsb' 64 2 = bin := by bv_decide
  have lower : (bin ++ tick).extractLsb' 0 64 = tick := by bv_decide
  simp only [Fifo.pending, toFifo, flight.1, flight.2.1, flight.2.2.2.2, upper, lower]
  simp [flight.2.2.1]

open Arbitration

/-- Every competing grant strictly reduces the remaining round-robin
distance. A clock step without a grant leaves the distance unchanged. -/
theorem bypass (d : Nat) (s : State n) (i j : Input n) (ch : Fin n)
    (h : ordered (s.channel ch) (s.fifo.ack ch)) (waiting : Fifo.pending s.fifo (toFifo s i) ch)
    (run : i.resetN) (normal : i.clear = false) (stable : i.resync = false)
    (e : Edges) (other : e.sys → Fifo.grant d s.fifo (toFifo s i) ≠ some ch) :
    let a := step d s e i
    Fifo.pending a.fifo (toFifo a j) ch ∧ (toFifo a j).payload ch = (toFifo s i).payload ch ∧
      distance a.fifo.cursor ch +
        (e.sys && (Fifo.grant d s.fifo (toFifo s i)).isSome).toNat ≤ distance s.fifo.cursor ch := by
  have keep := no_overwrite d s e i ch h waiting
  have same : (s.channel ch).wireReq.first = (s.channel ch).wireReq.last := by
    change ((s.channel ch).wireReq.last != s.fifo.ack ch) = true at waiting
    unfold ordered at h
    bv_decide
  have ack : (step d s e i).fifo.ack ch = s.fifo.ack ch := by
    cases he : e.sys
    · simp [step, he]
    · simp [step, he, Fifo.step, other he, show (toFifo s i).resync = false from stable]
  refine ⟨?_, ?_, ?_⟩
  · unfold Fifo.pending
    rw [ack]
    cases he : e.sys <;> simp only [toFifo, step, Capture.step, Sync.push, he, same, ite_true,
      Bool.false_eq_true, ite_false] <;> exact waiting
  · simp only [toFifo, keep.1, keep.2]
  · cases he : e.sys
    · simp [step, he]
    simp only [step, he, Fifo.step, ite_true, show (toFifo s i).resetN = true from run,
      show (toFifo s i).clear = false from normal, show (toFifo s i).resync = false from stable]
    cases win : Fifo.grant d s.fifo (toFifo s i) with
    | none => simp
    | some w =>
      have ne : w ≠ ch := by intro eq; exact other he (eq ▸ win)
      have near := (Fifo.nearest d s.fifo (toFifo s i) w ch win waiting).2
      change distance (advance w) ch + 1 ≤ distance s.fifo.cursor ch
      unfold advance distance at *
      split <;> simp only
      all_goals repeat' first | split at near | split | omega

def grants (d : Nat) (s : State n) : List (Edges × Input n) → Nat
  | [] => 0
  | (e,i) :: xs =>
    (e.sys && (Fifo.grant d s.fifo (toFifo s i)).isSome).toNat + grants d (step d s e i) xs

/-- Observe the FIFO immediately after this channel wins. -/
def served (d : Nat) (s : State n) (ch : Fin n) : List (Edges × Input n) → Option Event.State
  | [] => none
  | (e,i) :: xs =>
    let a := step d s e i
    if e.sys ∧ Fifo.grant d s.fifo (toFifo s i) = some ch then some a.fifo.queue
    else served d a ch xs

theorem insertion (d : Nat) (s : State n) (ch : Fin n) (j : Input n)
    (h : ordered (s.channel ch) (s.fifo.ack ch)) (waiting : Fifo.pending s.fifo (toFifo s j) ch)
    (xs : List (Edges × Input n))
    (normal : ∀ x ∈ xs, x.2.resetN ∧ x.2.clear = false ∧ x.2.resync = false)
    (enough : distance s.fifo.cursor ch < grants d s xs) :
    ∃ q, served d s ch xs = some (Event.insert q [(toFifo s j).payload ch]) := by
  induction xs generalizing s with
  | nil => simp [grants] at enough
  | cons x xs ih =>
    obtain ⟨e,i⟩ := x
    obtain ⟨run,cl,rs⟩ := normal _ (List.mem_cons_self ..)
    rw [served]
    split
    · rename_i win
      refine ⟨if i.pop then (Event.evt s.fifo.queue).2 else s.fifo.queue, ?_⟩
      simp only [step, win.1, ite_true, Fifo.step, win.2, Fifo.update,
        show (toFifo s i).resetN = true from run, show (toFifo s i).clear = false from cl]
      rfl
    · rename_i miss
      have next := bypass d s i j ch h waiting run cl rs e (fun t k => miss ⟨t,k⟩)
      have less := next.2.2
      rw [grants] at enough
      obtain ⟨q, eq⟩ := ih _ (invariant d s e i ch h) next.1
        (fun y hy => normal y (List.mem_cons_of_mem _ hy)) (by omega)
      exact ⟨q, by rw [eq, next.2.1]; rfl⟩

theorem one_round (d : Nat) (s : State n) (ch : Fin n) (j : Input n)
    (h : ordered (s.channel ch) (s.fifo.ack ch)) (waiting : Fifo.pending s.fifo (toFifo s j) ch)
    (xs : List (Edges × Input n))
    (normal : ∀ x ∈ xs, x.2.resetN ∧ x.2.clear = false ∧ x.2.resync = false)
    (enough : n ≤ grants d s xs) :
    ∃ q, served d s ch xs = some (Event.insert q [(toFifo s j).payload ch]) := by
  apply insertion d s ch j h waiting xs normal
  unfold distance
  split <;> omega

end TsSpec.Micro.Path
