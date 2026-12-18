import TsSpec.Micro.Crossing

namespace TsSpec.Micro.Crossing
open Path Arbitration

abbrev Samples := List (Edges × Capture.Input × Delay)

def run (s : Capture.State) : Samples → Capture.State
  | [] => s
  | (e,i,d) :: xs => run (capture s e i d) xs

def observations : Samples → List Bool
  | [] => []
  | (e,_,d) :: xs => if e.sys then d.outward :: observations xs else observations xs

def sync (q : Sync Bool) (v : Bool) : List Bool → Sync Bool
  | [] => q
  | b :: bs => sync (receive q true b v) v bs

/-- Until acknowledged, fast and coincident edges cannot disturb
either the held payload or the progress of the request. -/
theorem flight (s : Capture.State) (ack : Bool) (xs : Samples)
    (order : Path.ordered s ack) (issued : s.request ≠ ack)
    (held : ∀ x ∈ xs, x.2.1.ack = ack) :
    let t := run s xs
    t.data = s.data ∧ t.edge = s.edge ∧
    t.wireReq = sync s.wireReq s.request (observations xs) := by
  induction xs generalizing s with
  | nil => exact ⟨rfl,rfl,rfl⟩
  | cons x xs ih =>
    obtain ⟨e,i,d⟩ := x
    have same : i.ack = ack := held _ (List.mem_cons_self ..)
    have next := (transfer s e i d false (same.symm ▸ order : Path.ordered s i.ack)).1
    simp only [Bool.and_false, Bool.cond_false, same] at next
    have blocked : Capture.free s = false := by
      unfold Path.ordered at order
      unfold Capture.free
      bv_decide
    have keep : (capture s e i d).request = s.request ∧ (capture s e i d).data = s.data ∧
        (capture s e i d).edge = s.edge := by simp [capture, Capture.step, blocked]
    have tail := ih _ next (by rw [keep.1]; exact issued)
      (fun y mem => held y (List.mem_cons_of_mem _ mem))
    dsimp only [run] at tail ⊢
    rw [tail.1, tail.2.1, tail.2.2, keep.1, keep.2.1, keep.2.2]
    cases edge : e.sys <;> simp [observations, edge, sync, capture, receive]

theorem visible (s : Capture.State) (ack : Bool) (xs : Samples) (a b c : Bool)
    (order : Path.ordered s ack) (issued : s.request ≠ ack)
    (held : ∀ x ∈ xs, x.2.1.ack = ack)
    (edges : observations xs = [a,b,c]) (bound : a → !b) :
    let t := run s xs
    t.wireReq.last ≠ ack ∧ t.data = s.data ∧ t.edge = s.edge := by
  obtain ⟨data, edge, req⟩ := flight s ack xs order issued held
  refine ⟨?_,data,edge⟩
  rw [req, edges, sync, sync, sync, sync, settle _ _ _ _ _ bound]
  exact issued

variable {n : Nat}

structure Action (n : Nat) where
  e : Edges
  i : Path.Input n
  delay : Fin n → Delay

def path (depth : Nat) (s : Path.State n) (x : Action n) : Path.State n :=
  { Path.step depth s x.e x.i with
    channel := fun j => capture (s.channel j) x.e (toCapture s x.i j) (x.delay j) }

theorem order_step (d : Nat) (s : Path.State n) (x : Action n) (ch : Fin n)
    (h : Path.ordered (s.channel ch) (s.fifo.ack ch)) :
    Path.ordered ((path d s x).channel ch) ((path d s x).fifo.ack ch) := by
  let take := x.i.resync || Fifo.grant d s.fifo (toFifo s x.i) == some ch
  have eq : (path d s x).fifo.ack ch =
      (bif x.e.sys && take then (s.channel ch).wireReq.last else s.fifo.ack ch) := by
    change (if x.e.sys then Fifo.step d s.fifo (toFifo s x.i) else s.fifo).ack ch = _
    cases he : x.e.sys
    · rfl
    · change (if take then (s.channel ch).wireReq.last else s.fifo.ack ch) = _
      cases take <;> rfl
  rw [eq]
  exact (transfer _ _ (toCapture s x.i ch) (x.delay ch) take h).1

def count (d : Nat) (s : Path.State n) : List (Action n) → Nat
  | [] => 0
  | x :: xs =>
    (x.e.sys && (Fifo.grant d s.fifo (toFifo s x.i)).isSome).toNat + count d (path d s x) xs

def inserted (d : Nat) (s : Path.State n) (ch : Fin n) : List (Action n) → Option Event.State
  | [] => none
  | x :: xs =>
    let a := path d s x
    if x.e.sys ∧ Fifo.grant d s.fifo (toFifo s x.i) = some ch then some a.fifo.queue
    else inserted d a ch xs

/-- The second stages, payloads and arbitration logic still satisfy
Path.bypass on each edge. No further delay bound is needed. -/
theorem service (d : Nat) (s : Path.State n) (ch : Fin n) (j : Path.Input n)
    (h : Path.ordered (s.channel ch) (s.fifo.ack ch)) (pending : Fifo.pending s.fifo (toFifo s j) ch)
    (xs : List (Action n))
    (normal : ∀ x ∈ xs, x.i.resetN ∧ x.i.clear = false ∧ x.i.resync = false) :
    Bus.Service n (count d s xs)
      (∃ q, inserted d s ch xs = some (Event.insert q [(toFifo s j).payload ch])) := by
  intro enough
  have smaller : distance s.fifo.cursor ch < count d s xs := by
    unfold distance
    split <;> omega
  clear enough
  induction xs generalizing s with
  | nil => simp [count] at smaller
  | cons x xs ih =>
    obtain ⟨run,cl,rs⟩ := normal _ (List.mem_cons_self ..)
    rw [inserted]
    split
    · rename_i win
      refine ⟨if x.i.pop then (Event.evt s.fifo.queue).2 else s.fifo.queue, ?_⟩
      simp only [path, Path.step, win.1, ite_true, Fifo.step, win.2, Fifo.update,
        show (toFifo s x.i).resetN = true from run, show (toFifo s x.i).clear = false from cl]
      rfl
    · rename_i miss
      have next := Path.bypass d s x.i j ch h pending run cl rs x.e (fun t k => miss ⟨t,k⟩)
      have less := next.2.2
      rw [count] at smaller
      have wait : Fifo.pending (path d s x).fifo (toFifo (path d s x) j) ch := by
        have w := next.1
        cases edge : x.e.sys <;>
          simp only [Fifo.pending, toFifo, path, Path.step, capture, Capture.step, receive, edge,
            ite_true, Bool.false_eq_true, ite_false, Sync.push] at w ⊢ <;> exact w
      obtain ⟨q, eq⟩ := ih _ (order_step d s x ch h) wait
        (fun y hy => normal y (List.mem_cons_of_mem _ hy)) (by
          change distance (Path.step d s x.e x.i).fifo.cursor ch < _
          omega)
      have same : (toFifo (path d s x) j).payload ch = (toFifo s j).payload ch := next.2.1
      exact ⟨q, by rw [eq, same]⟩

end TsSpec.Micro.Crossing
