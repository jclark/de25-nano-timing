import TsSpec.Micro.Clock
import TsSpec.Arbitration

/-! One system edge. Capacity and EVT are sampled before either update.
The held payloads are indexed by channel. Empty and full are allowed to
stall opposite sides independently. -/
namespace TsSpec.Micro.Fifo
open TsSpec.Event TsSpec.Arbitration

variable {n : Nat}

structure Input (n : Nat) where
  resetN : Bool
  switching : Bool
  resync : Bool
  clear : Bool
  pop : Bool
  request : Fin n → Bool
  payload : Fin n → Event
  misses : Fin n → BitVec 4

structure State (n : Nat) where
  queue : Event.State
  cursor : Fin n
  ack : Fin n → Bool
  missed : Fin n → BitVec 8

def pending (s : State n) (i : Input n) (ch : Fin n) := i.request ch != s.ack ch

def pick (cursor : Fin n) (requested : Fin n → Bool) : Option (Fin n) :=
  match (List.finRange n).filter requested with
  | [] => none
  | h :: rest => some (choose cursor h rest)

def grant (depth : Nat) (s : State n) (i : Input n) : Option (Fin n) :=
  if i.switching || s.queue.fifo.length ≥ depth then none
  else pick s.cursor (pending s i)

def update (q : Event.State) (resetN clear pop : Bool) (incoming : Option Event) :=
  let old := if pop then (evt q).2 else q
  if !resetN then Event.reset
  else if clear then Event.clear old
  else Event.insert old incoming.toList

def step (depth : Nat) (s : State n) (i : Input n) : State n :=
  let winner := grant depth s i
  { queue := update s.queue i.resetN i.clear i.pop (winner.map i.payload)
    cursor := if !i.resetN || i.clear || i.resync then ⟨0, by have := s.cursor.isLt; omega⟩
              else (winner.map advance).getD s.cursor
    ack := fun ch => if i.resync || winner == some ch then i.request ch else s.ack ch
    missed := fun ch => if !i.resetN || i.clear then 0 else
      s.missed ch + (i.misses ch).zeroExtend 8 + (if i.resync && pending s i ch then 1 else 0) }

theorem full (d : Nat) (s : State n) (i : Input n) (h : s.queue.fifo.length = d) :
    grant d s i = none := by simp [grant, h]

theorem capacity (d : Nat) (s : State n) (i : Input n)
    (h : s.queue.fifo.length ≤ d) : (step d s i).queue.fifo.length ≤ d := by
  have pop : (evt s.queue).2.fifo.length ≤ s.queue.fifo.length := by
    cases eq : s.queue with
    | mk xs old => cases xs <;> simp [evt]
  have take : s.queue.fifo.length + ((grant d s i).map i.payload).toList.length ≤ d := by
    by_cases eq : s.queue.fifo.length = d
    · simp [full _ _ _ eq, h]
    · cases grant d s i <;> simp <;> omega
  simp only [step, update]
  split <;> simp [Event.reset]
  split <;> simp [Event.clear, Event.insert]
  split <;> omega

/-- Connect the cycle to a real EVT read, including an arrival on the
pop edge. At capacity even a simultaneous pop cannot buy a grant. -/
theorem pop_read (d : Bus.Device) (b : Bus.State) (s : State d.channels)
    (i : Input d.channels) (run : i.resetN) (pop : i.pop) (normal : i.clear = false) :
    let (word, after) := Bus.read d {b with queue := s.queue} Registers.EVT
    word = Registers.pack (evt s.queue).1 ∧
    (step d.depth s i).queue =
      Event.insert after.queue ((grant d.depth s i).map i.payload).toList := by
  change Registers.pack (evt s.queue).1 = _ ∧
    (step d.depth s i).queue = Event.insert (evt s.queue).2 _
  simp [step, update, run, pop, normal]

theorem cleared (d : Nat) (s : State n) (i : Input n) (run : i.resetN)
    (clear : i.clear) (exclusive : i.pop = false) :
    (step d s i).queue = Event.clear s.queue ∧ (step d s i).missed = fun _ => 0 := by
  simp [step, update, run, clear, exclusive]

theorem service (d : Nat) (s : State n) (i : Input n) (ch : Fin n)
    (on : i.switching = false) (room : s.queue.fifo.length < d) (waiting : pending s i ch) :
    ∃ w, grant d s i = some w := by
  have mem : ch ∈ (List.finRange n).filter (pending s i) := by simp [waiting]
  simp only [grant, pick, on, Bool.false_or, decide_eq_true_eq, ite_eq_right (Nat.not_le_of_lt room)]
  split
  · rename_i eq
    rw [eq] at mem
    contradiction
  · exact ⟨_, rfl⟩

theorem nearest (d : Nat) (s : State n) (i : Input n) (w ch : Fin n)
    (win : grant d s i = some w) (waiting : pending s i ch) :
    pending s i w ∧ distance s.cursor w ≤ distance s.cursor ch := by
  let xs := (List.finRange n).filter (pending s i)
  have mem (k : Fin n) : k ∈ xs ↔ pending s i k := by simp [xs]
  have watched := (mem ch).mpr waiting
  unfold grant pick at win
  split at win
  · contradiction
  · split at win
    · rename_i eq
      change xs = [] at eq
      rw [eq] at watched
      contradiction
    · rename_i h rest eq
      change xs = h :: rest at eq
      rw [eq] at watched
      cases win
      exact ⟨(mem _).mp (by rw [eq]; exact requested _ _ _),
        List.apply_minOn_le_of_mem (f := distance s.cursor) (xs := h :: rest) watched⟩

end TsSpec.Micro.Fifo
