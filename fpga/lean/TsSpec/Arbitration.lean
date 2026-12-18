import TsSpec.Accounting

/-!
# Round-robin arbitration of held requests

Count only successful FIFO insertions between resets, CLEARs and clock
resynchronisations. Stalls leave the cursor unchanged. A watched request
stays pending until it wins. The competing channels may be different
at every grant, including a new request from the previous winner.
-/
namespace TsSpec.Arbitration

variable {n : Nat}

def distance (cursor ch : Fin n) : Nat :=
  if ch.val ≥ cursor.val then ch.val - cursor.val else n - cursor.val + ch.val

def advance (winner : Fin n) : Fin n :=
  if h : winner.val + 1 < n then ⟨winner.val + 1, h⟩ else ⟨0, by omega⟩

/-- Among the pending channels choose the first in cyclic order. -/
def choose (cursor watched : Fin n) (others : List (Fin n)) : Fin n :=
  (watched :: others).minOn (distance cursor) (by simp)

theorem requested (cursor watched : Fin n) (others : List (Fin n)) :
    choose cursor watched others ∈ watched :: others := List.minOn_mem

/-- A bypass strictly reduces the distance to the watched channel. -/
theorem closer (cursor watched : Fin n) (others : List (Fin n))
    (miss : choose cursor watched others ≠ watched) :
    distance (advance (choose cursor watched others)) watched < distance cursor watched := by
  have near : distance cursor (choose cursor watched others) ≤ distance cursor watched :=
    List.apply_minOn_le_of_mem (f := distance cursor) (xs := watched :: others) (by simp)
  generalize choose cursor watched others = winner at *
  unfold advance distance at *
  split <;> simp only
  all_goals repeat' first | split at near | split | omega

open TsSpec.Event TsSpec.Accounting

/-- A service opportunity while the watched request is pending. Arbitrary
earlier pops can make room, including from a full FIFO. The other channels
and their held payloads are unconstrained. -/
structure Turn (n : Nat) where
  pops : Nat
  others : List (Fin n)
  payload : Fin n → Event

def popMany (s : State) : Nat → State
  | 0 => s
  | k+1 => popMany (evt s).2 k

@[simp] theorem popMany_length (s : State) (k : Nat) :
    (popMany s k).fifo.length = s.fifo.length - k := by
  induction k generalizing s with
  | zero => simp [popMany]
  | succ k ih =>
    rw [popMany, ih]
    cases s with
    | mk xs old => cases xs <;> simp [evt] <;> omega

/-- How many insertions the reader makes possible in this schedule if
the arbiter always has work. Independent of who gets each grant. -/
def capacity (depth level : Nat) : List (Turn n) → Nat
  | [] => 0
  | t :: ts =>
    let left := level - t.pops
    if left < depth then 1 + capacity depth (left+1) ts else capacity depth left ts

/-- Run until the held record is inserted. Return the number of grants
including its own and the resulting FIFO, with all older entries. -/
def service (depth : Nat) (cursor watched : Fin n) (held : Event) (s : State) :
    List (Turn n) → Option (Nat × State)
  | [] => none
  | t :: ts =>
    let q := popMany s t.pops
    if q.fifo.length < depth then
      let winner := choose cursor watched t.others
      if winner = watched then some (1, insert q [held])
      else (service depth (advance winner) watched held (insert q [t.payload winner]) ts).map
        (fun (k, result) => (k+1, result))
    else service depth cursor watched held q ts

theorem by_distance (depth : Nat) (cursor watched : Fin n) (e : Event) (s : State)
    (turns : List (Turn n)) (enough : distance cursor watched < capacity depth s.fifo.length turns) :
    ∃ k q, service depth cursor watched e s turns = some (k, insert q [e]) ∧
      1 ≤ k ∧ k ≤ distance cursor watched + 1 ∧ q.fifo.length < depth := by
  induction turns generalizing cursor s with
  | nil => simp [capacity] at enough
  | cons t ts ih =>
    simp only [capacity] at enough
    simp only [service, popMany_length]
    split
    · rename_i room
      rw [ite_eq_left room] at enough
      split
      · exact ⟨1, popMany s t.pops, rfl, by omega, by omega, by simpa using room⟩
      · rename_i miss
        have lt := closer cursor watched t.others miss
        let w := choose cursor watched t.others
        obtain ⟨k, q, hk, pos, bound, space⟩ := ih (advance w)
          (insert (popMany s t.pops) [t.payload w]) (by simp [Event.insert, w]; omega)
        exact ⟨k+1, q, by rw [hk]; rfl, by omega, by unfold w at bound; omega, space⟩
    · rename_i full
      rw [ite_eq_right full] at enough
      exact ih cursor (popMany s t.pops) (by simpa using enough)

/-- Capture in the accounting model. Only a new held record enters
arbitration. Take the FIFO state at the start of service, after the
request crosses to the register clock. -/
def admit (depth : Nat) (cursor : Fin n) (m : Machine) (e : Event)
    (turns : List (Turn n)) : Option (Nat × State) := do
  let next := capture m e
  guard (next.pending.length > m.pending.length)
  let held ← next.pending.head?
  if h : held.header.channel < n then
    service depth cursor ⟨held.header.channel, h⟩ held next.bus turns
  else none

theorem bounded_wait (depth : Nat) (cursor : Fin n) (m : Machine) (e : Event)
    (channel : e.header.channel < n) (on : selected (m.inputs e.header.channel) e)
    (free : occupied m e.header.channel = false) (turns : List (Turn n))
    (enough : n ≤ capacity depth m.bus.fifo.length turns) :
    ∃ k q, admit depth cursor m e turns = some (k, insert q [e]) ∧
      1 ≤ k ∧ k ≤ n ∧ q.fifo.length < depth := by
  let watched : Fin n := ⟨e.header.channel, channel⟩
  have lt : distance cursor watched < n := by unfold distance; split <;> omega
  obtain ⟨k, q, hk, pos, bound, room⟩ := by_distance depth cursor watched e m.bus turns (by omega)
  refine ⟨k, q, ?_, pos, by omega, room⟩
  simpa [admit, capture, on, free, channel, guard, watched] using hk

/-- From an already held request. No free-slot or selection premise is
needed. After at most one round and fewer than a FIFO depth of earlier
bus pops, this occurrence is at the head, with its own header and tick. -/
theorem held_head (d : Bus.Device) (s : Bus.State) (cursor : Fin d.channels)
    (e : Event) (valid : d.valid e) (turns : List (Turn d.channels))
    (space : d.channels ≤ capacity d.depth s.queue.fifo.length turns)
    (prior : List Arrivals) (reads : d.depth ≤ prior.length + 1) :
    ∃ k queued n tail latch,
      service d.depth cursor ⟨e.header.channel, valid.1⟩ e s.queue turns = some (k, queued) ∧
      1 ≤ k ∧ k ≤ d.channels ∧ n < d.depth ∧
      (Protocol.drainBus d {s with queue := queued} (prior.take n)).queue =
        ⟨e :: tail, latch⟩ := by
  let watched : Fin d.channels := ⟨e.header.channel, valid.1⟩
  have lt : distance cursor watched < d.channels := by unfold distance; split <;> omega
  obtain ⟨k, q, accepted, pos, bound, room⟩ :=
    by_distance d.depth cursor watched e s.queue turns (by omega)
  obtain ⟨tail, latch, head⟩ := at_head q.fifo e [] q.latch prior (by omega)
  refine ⟨k, Event.insert q [e], q.fifo.length, tail, latch, accepted, pos, by omega, room, ?_⟩
  rw [Protocol.drain_state]
  exact head

end TsSpec.Arbitration
