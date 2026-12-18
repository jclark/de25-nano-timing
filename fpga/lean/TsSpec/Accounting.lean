import TsSpec.Protocol

/-!
# From resolved, divided edges to FIFO pops

Each enabled edge presented here has already passed the divider. An
arbiter can choose any pending slot. Disabling an input stops new captures
without retracting a held request. The reader filters old records after
popping them. A resynchronisation drops outstanding requests. CLEAR starts
a new accounting interval with any requests still in flight as its inputs.
-/
namespace TsSpec.Accounting
open TsSpec.Event

structure Selection where
  rising : Bool := false
  falling : Bool := false
  since : BitVec 64 := 0

def selected (s : Selection) (e : Event) : Bool :=
  if e.header.falling then s.falling else s.rising

def deliver (s : Selection) (e : Event) : Bool :=
  selected s e && decide (e.tick.toNat ≥ s.since.toNat)

theorem stale (s : Selection) (e : Event) (old : e.tick.toNat < s.since.toNat) :
    deliver s e = false := by simp [deliver, Nat.not_le.mpr old]

theorem disabled (e : Event) : deliver {} e = false := by simp [deliver, selected]

structure Machine where
  bus : State := reset
  pending : List Event := []
  inputs : Nat → Selection := fun _ => {}
  edges : Nat := 0
  misses : Nat := 0
  pops : Nat := 0

def occupied (m : Machine) (ch : Nat) : Bool :=
  m.pending.any (fun e => e.header.channel == ch)

def capture (m : Machine) (e : Event) : Machine :=
  if !selected (m.inputs e.header.channel) e then m
  else if occupied m e.header.channel then
    {m with edges := m.edges + 1, misses := m.misses + 1}
  else {m with edges := m.edges + 1, pending := e :: m.pending}

theorem busy (m : Machine) (e : Event) (on : selected (m.inputs e.header.channel) e)
    (held : occupied m e.header.channel) :
    (capture m e).pending = m.pending ∧ (capture m e).misses = m.misses + 1 := by
  simp [capture, on, held]

def transfer (depth : Nat) (m : Machine) (i : Nat) : Machine :=
  if h : i < m.pending.length then
    if m.bus.fifo.length < depth then
      {m with pending := m.pending.eraseIdx i, bus := Event.insert m.bus [m.pending[i]]}
    else m
  else m

theorem full (depth : Nat) (m : Machine) (i : Nat) (h : m.bus.fifo.length = depth) :
    transfer depth m i = m := by simp [transfer, h]

/-- A grant with space appends this particular held record. With
continued service every predecessor and that record are read, even
if later grants interleave with the word reads. -/
theorem granted_prefix (depth : Nat) (m : Machine) (i : Nat)
    (slot : i < m.pending.length) (space : m.bus.fifo.length < depth)
    (ops : List Arrivals) (service : m.bus.fifo.length + 1 ≤ ops.length) :
    (drain (transfer depth m i).bus ops).take (m.bus.fifo.length + 1) =
      m.bus.fifo ++ [m.pending[i]] := by
  have h := read_prefix (m.bus.fifo ++ [m.pending[i]]) [] m.bus.latch ops (by simpa)
  simpa [transfer, slot, space, Event.insert] using h

inductive Action where
  | enable (ch : Nat) (s : Selection)
  | edge (e : Event)
  | grant (slot : Nat)
  | pop
  | resync
  | clear
  | reset

def step (depth : Nat) (m : Machine) : Action → Machine
  | .enable ch s => {m with inputs := fun k => if k = ch then s else m.inputs k}
  | .edge e => capture m e
  | .grant i => transfer depth m i
  | .pop =>
    let (h, bus) := evt m.bus
    {m with bus, pops := m.pops + h.isSome.toNat}
  | .resync => {m with pending := [], misses := m.misses + m.pending.length}
  | .clear => {m with bus := clear m.bus, edges := m.pending.length, pops := 0, misses := 0}
  | .reset => {}

def valid (depth : Nat) (m : Machine) : Prop :=
  m.bus.fifo.length ≤ depth ∧
  m.edges = m.pending.length + m.bus.fifo.length + m.misses + m.pops

theorem preserves (depth : Nat) (m : Machine) (a : Action) (h : valid depth m) :
    valid depth (step depth m a) := by
  unfold valid at *
  cases a with
  | edge e =>
    simp only [step, capture]
    split
    · exact h
    · split <;> simp <;> omega
  | grant i =>
    simp only [step, transfer]
    split
    · rename_i hi
      split
      · simp [Event.insert, List.length_eraseIdx_of_lt hi]; omega
      · exact h
    · exact h
  | pop =>
    cases m with
    | mk bus pending inputs edges misses pops =>
      cases bus with
      | mk xs old =>
        cases xs <;> simp [step, evt] at * <;> omega
  | enable => exact h
  | resync => simp [step]; omega
  | clear => simp [step, Event.clear]
  | reset => simp [step, Event.reset]

theorem conservation (depth : Nat) (actions : List Action) :
    valid depth (actions.foldl (step depth) {}) := by
  suffices ∀ m, valid depth m → valid depth (actions.foldl (step depth) m) from
    this {} (by simp [valid, Event.reset])
  induction actions with
  | nil => exact fun _ h => h
  | cons a _ ih => exact fun m h => ih _ (preserves depth m a h)

/-- For one channel whose increments cross reliably, with no intervening
clear. The device reports only the low byte of its actual count. -/
def delta (before after : Nat) := (after % 256 + 256 - before % 256) % 256

theorem exact_delta (start n : Nat) (bound : n < 256) :
    delta start (start + n) = n := by unfold delta; omega

theorem hidden_wrap (start n : Nat) :
    delta start (start + n + 256) = delta start (start + n) := by unfold delta; omega

end TsSpec.Accounting
