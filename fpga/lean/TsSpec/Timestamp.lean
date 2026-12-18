import TsSpec.Arbitration

/-!
# From a sampler event at the FIFO head to a fractional PTP event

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

/-- Once a sampler has identified the interval, only the channel and bin
bounds matter to delivery. The centre table may have unequal bins and
different lengths per channel. The proof assumes a healthy final STATUS,
a representable time and delivery to the head under the reader lock. -/
theorem event_timestamp (e : Event) (bins : Nat) (channel : e.header.channel < 32)
    (valid : e.header.bin < bins) (fits : bins ≤ 65535)
    (rest : List Event) (old : BitVec 64) (tr : Trace) (st : BitVec 32)
    (sticky : interrupted tr = true → st.getLsbD 9 = true) (ok : healthy st)
    (c : Clock) (center : Table)
    (inRange : 0 ≤ time c center e ∧ whole (time c center e) ≤ 2^63 - 1) :
    ∃ ns frac, timestamp c center (read ⟨e :: rest, old⟩ tr st).1 =
      some (ns, frac) ∧ ns * 2^32 + frac = time c center e ∧
      -(2^31) ≤ frac ∧ frac < 2^31 := by
  have bin := Nat.lt_of_lt_of_le valid fits
  rw [transaction _ _ _ _ _ channel bin sticky, ok]
  refine ⟨_, _, ?_, exact_time _⟩
  simp [timestamp, Int.not_lt.mpr inRange.1]
  exact inRange.2

open TsSpec.Arbitration TsSpec.Accounting

/-- Read the record that was last at the instant of insertion. It has
exactly queued.fifo.length - 1 predecessors at that instant. -/
def readInserted (queued : State) (prior : List Arrivals) (tr : Trace) (st : BitVec 32) :=
  read (afterReads queued (prior.take (queued.fifo.length - 1))) tr st

/-- Start at capture, before arbitration. The abstract clock crossing
presents the selected edge intact to the arbiter. The schedule supplies
space for n grants, then enough locked reads to consume any predecessors.
There is no hypothesis about the winning grant or the FIFO head. -/
theorem captured_timestamp {n : Nat} (depth : Nat) (cursor : Fin n) (m : Machine)
    (e : Event) (bins : Nat) (ch : e.header.channel < n) (channels : n ≤ 32)
    (valid : e.header.bin < bins) (fits : bins ≤ 65535)
    (on : selected (m.inputs e.header.channel) e) (free : occupied m e.header.channel = false)
    (turns : List (Turn n)) (space : n ≤ capacity depth m.bus.fifo.length turns)
    (prior : List Arrivals) (reads : depth ≤ prior.length + 1)
    (tr : Trace) (st : BitVec 32)
    (sticky : interrupted tr = true → st.getLsbD 9 = true) (ok : healthy st)
    (c : Clock) (center : Table)
    (inRange : 0 ≤ time c center e ∧ whole (time c center e) ≤ 2^63 - 1) :
    ∃ k queued ns frac, admit depth cursor m e turns = some (k, queued) ∧
      1 ≤ k ∧ k ≤ n ∧ 1 ≤ queued.fifo.length ∧ queued.fifo.length ≤ depth ∧
      timestamp c center (readInserted queued prior tr st).1 = some (ns, frac) ∧
      ns * 2^32 + frac = time c center e ∧ -(2^31) ≤ frac ∧ frac < 2^31 := by
  obtain ⟨k, q, accepted, pos, bound, room⟩ := bounded_wait depth cursor m e ch on free turns space
  obtain ⟨tail, latch, head⟩ := at_head q.fifo e [] q.latch prior (by omega)
  refine ⟨k, Event.insert q [e], ?_⟩
  have result := event_timestamp e bins (by omega) valid fits tail latch tr st sticky ok c center inRange
  obtain ⟨ns, frac, answer, exactTime⟩ := result
  refine ⟨ns, frac, accepted, pos, bound, by simp [Event.insert],
    by simp [Event.insert]; omega, ?_, exactTime⟩
  simpa only [readInserted, Event.insert, List.length_append, List.length_singleton,
    Nat.add_sub_cancel, head] using answer

end TsSpec.Timestamp
