import TsSpec.Arbitration
import TsSpec.Channels

/-!
# From a captured sampler event to a fractional PTP event

Times are mathematical integers in units of 2⁻³² ns. The clock mapping
and bin table are those held under the driver lock at delivery.
Software uses one counter epoch.
-/
namespace TsSpec.Timestamp
open TsSpec.Event TsSpec.Protocol

structure Clock where
  anchor : Int
  time : Int
  rate : Int
  nominal : Int

def atTick (c : Clock) (tick : Int) := c.time + (tick - c.anchor) * c.rate

def adjust (c : Clock) (tick rate : Int) : Clock :=
  {c with anchor := tick, time := atTick c tick, rate}

theorem continuous (c : Clock) (tick rate : Int) :
    atTick (adjust c tick rate) tick = atTick c tick := by simp [atTick, adjust]

/-- Also for events earlier than the new anchor. -/
theorem reanchor (c : Clock) (now tick : Int) :
    atTick (adjust c now c.rate) tick = atTick c tick := by
  simp only [adjust, atTick, Int.sub_mul]
  omega

/-- Effective offset of each bin, its centre minus the channel skew.
It can be negative or exceed one period. -/
abbrev Table := Nat → Nat → Int

def time (c : Clock) (center : Table) (e : Event) : Int :=
  atTick c e.tick.toNat + center e.header.channel e.header.bin * c.rate / c.nominal

def whole (t : Int) : Int := (t + 2^31) / 2^32

/-- Sign extension of the low word, independently of whole. -/
def fraction (t : Int) : Int :=
  let low := t % 2^32
  if low < 2^31 then low else low - 2^32

theorem exact_time (t : Int) :
    whole t * 2^32 + fraction t = t ∧ -(2^31) ≤ fraction t ∧ fraction t < 2^31 := by
  simp only [whole, fraction]
  split <;> omega

def timestamp (c : Clock) (center : Table) : Result → Option (Int × Int)
  | .record e =>
    let t := time c center e
    if t < 0 || whole t > 2^63 - 1 then none else some (whole t, fraction t)
  | _ => none

/-- The driver reads the advertised record through EVT, LO, HI and STATUS.
The mask and reset behaviour are derived from the bus state. -/
theorem event_timestamp (d : Bus.Device) (s : Bus.State) (e : Event) (valid : d.valid e)
    (rest : List Event) (old : BitVec 64) (tr : Trace)
    (ok : healthy s.status) (stable : interrupted tr = false)
    (c : Clock) (center : Table)
    (inRange : 0 ≤ time c center e ∧ whole (time c center e) ≤ 2^63 - 1) :
    ∃ ns frac, timestamp c center (read d {s with queue := ⟨e :: rest, old⟩} tr).1 =
      some (ns, frac) ∧ ns * 2^32 + frac = time c center e ∧
      -(2^31) ≤ frac ∧ frac < 2^31 := by
  rw [transaction d s e rest old tr valid, stable, ok]
  refine ⟨_, _, ?_, exact_time _⟩
  simp [timestamp, Int.not_lt.mpr inRange.1]
  exact inRange.2

open TsSpec.Arbitration TsSpec.Accounting

/-- Consume the predecessors of the record just inserted, then perform
the driver's locked bus transaction on the resulting state. -/
def readInserted (d : Bus.Device) (s : Bus.State) (queued : State)
    (prior : List Arrivals) (tr : Trace) :=
  read d (drainBus d {s with queue := queued} (prior.take (queued.fifo.length - 1))) tr

/-- Apply the bus masks and divider before handing the resolved event
to accounting and arbitration. The queue and pending slots describe the
start of service after the abstract crossing. -/
def offer (d : Bus.Device) (s : Bus.State) (cursor : Fin d.channels)
    (pending : List Event) (e : Event) (turns : List (Turn d.channels)) :=
  if (Bus.sample d s e).1 then admit d.depth cursor (Bus.machine d s pending) e turns
  else none

/-- The abstract clock crossing presents the selected edge intact.
The schedule supplies space for one round of grants and enough locked
reads for the advertised FIFO depth. -/
theorem captured_timestamp (d : Bus.Device) (s : Bus.State)
    (cursor : Fin d.channels) (pending : List Event) (e : Event) (valid : d.valid e)
    (on : (Bus.sample d s e).1) (free : occupied (Bus.machine d s pending) e.header.channel = false)
    (turns : List (Turn d.channels)) (space : d.channels ≤ capacity d.depth s.queue.fifo.length turns)
    (prior : List Arrivals) (reads : d.depth ≤ prior.length + 1)
    (tr : Trace) (ok : healthy s.status) (stable : interrupted tr = false)
    (c : Clock) (center : Table)
    (inRange : 0 ≤ time c center e ∧ whole (time c center e) ≤ 2^63 - 1) :
    ∃ k queued ns frac, offer d s cursor pending e turns = some (k, queued) ∧
      1 ≤ k ∧ k ≤ d.channels ∧ 1 ≤ queued.fifo.length ∧ queued.fifo.length ≤ d.depth ∧
      timestamp c center (readInserted d s queued prior tr).1 = some (ns, frac) ∧
      ns * 2^32 + frac = time c center e ∧ -(2^31) ≤ frac ∧ frac < 2^31 := by
  simp only [offer, on, ite_true]
  obtain ⟨k, q, accepted, pos, bound, room⟩ := bounded_wait d.depth cursor
    (Bus.machine d s pending) e valid.1 (Bus.sample_enabled _ _ _ on) free turns space
  obtain ⟨tail, latch, head⟩ := at_head q.fifo e [] q.latch prior (by omega)
  refine ⟨k, Event.insert q [e], ?_⟩
  obtain ⟨ns, frac, answer, exactTime⟩ :=
    event_timestamp d s e valid tail latch tr ok stable c center inRange
  refine ⟨ns, frac, accepted, pos, bound, by simp [Event.insert],
    by simp [Event.insert]; omega, ?_, exactTime⟩
  simpa only [readInserted, drain_state, Event.insert, List.length_append, List.length_singleton,
    Nat.add_sub_cancel, head] using answer

end TsSpec.Timestamp
