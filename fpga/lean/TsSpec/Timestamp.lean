import TsSpec.Protocol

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

end TsSpec.Timestamp
