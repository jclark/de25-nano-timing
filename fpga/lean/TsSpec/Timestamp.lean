import TsSpec.Edge
import TsSpec.Protocol

/-!
# From a resolved edge to a fractional PTP event

Use the four-phase decoder and a 64-bit counter. Assume alignment of the
counter history with the samples. Times are mathematical integers in
units of 2⁻³² ns. The clock mapping and bin table are those held under the
driver lock at delivery. Software uses one counter epoch.
-/
namespace TsSpec.Timestamp
open TsSpec.Event TsSpec.Protocol TsSpec.Edge

/-- The capture stage sees the counter four clocks after period p.
History holds cnt - 4 and cnt - 5, including across counter wrap. -/
def decode (ch : Nat) (fall : Bool) (cnt : BitVec 64) (q : Nat) : Event :=
  let bin := (q + 3) % 4
  ⟨⟨ch, fall, bin⟩, if bin == 3 then cnt - 5 else cnt - 4⟩

theorem history (ch : Nat) (fall : Bool) (p : BitVec 64) (q : Nat) (hq : q < 4) :
    decode ch fall (p + 4) q =
      ⟨⟨ch, fall, if q = 0 then 3 else q - 1⟩, if q = 0 then p - 1 else p⟩ := by
  have h : q = 0 ∨ q = 1 ∨ q = 2 ∨ q = 3 := by omega
  rcases h with rfl | rfl | rfl | rfl <;> simp [decode] <;> bv_decide

/-- Samples are polarity-normalised, as in Edge.window_fall. For a
fall the new level is represented by true after inversion. -/
def sampler (s : Samples) (fall : Bool) (ch p : Nat) : Event :=
  decode ch fall (BitVec.ofNat 64 p + 4)
    (quarter (s (4*p)) (s (4*p+1)) (s (4*p+2)) (s (4*p+3)))

/-- Index i is the first sample at the new level. The interval containing
the edge starts at sample i - 1. Exclude an edge before tick zero. -/
def interval (fall : Bool) (ch i : Nat) : Event :=
  ⟨⟨ch, fall, (i-1) % 4⟩, BitVec.ofNat 64 ((i-1) / 4)⟩

theorem resolve (s : Samples) (fall : Bool) (ch i : Nat) (spaced : apart s 4)
    (rise : rising s i) (pos : 0 < i) :
    edge s (i / 4) ∧ sampler s fall ch (i / 4) = interval fall ch i := by
  obtain ⟨ed, ix⟩ := rising_gives_edge s spaced i rise
  refine ⟨ed, ?_⟩
  unfold stamp at ix
  unfold sampler interval
  rw [history _ _ _ _ (by omega)]
  split
  · have hc : i/4 = (i-1)/4 + 1 := by omega
    have hb : (i-1)%4 = 3 := by omega
    rw [hc, hb, BitVec.ofNat_add]
    simp
    bv_decide
  · congr 2 <;> first | omega | (congr 1; omega)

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

/-- Conditional on the selected edge reaching the head, an in-range
mapping, and a healthy final STATUS. Insertions can occur between reads.
The rise hypothesis refers to the normalised samples. The final words recover the calibrated Q32 time of the original interval. -/
theorem edge_timestamp (s : Samples) (fall : Bool) (ch i : Nat) (spaced : apart s 4)
    (rise : rising s i) (pos : 0 < i) (channel : ch < 32)
    (rest : List Event) (old : BitVec 64) (tr : Trace) (st : BitVec 32)
    (sticky : interrupted tr = true → st.getLsbD 9 = true) (ok : healthy st)
    (c : Clock) (center : Table)
    (inRange : 0 ≤ time c center (interval fall ch i) ∧
               whole (time c center (interval fall ch i)) ≤ 2^63 - 1) :
    ∃ ns frac, timestamp c center (read ⟨sampler s fall ch (i/4) :: rest, old⟩ tr st).1 =
      some (ns, frac) ∧ ns * 2^32 + frac = time c center (interval fall ch i) ∧
      -(2^31) ≤ frac ∧ frac < 2^31 := by
  rw [(resolve s fall ch i spaced rise pos).2]
  have bin : (interval fall ch i).header.bin < 65535 := by unfold interval; simp; omega
  rw [transaction _ _ _ _ _ channel bin sticky, ok]
  refine ⟨_, _, ?_, exact_time _⟩
  simp [timestamp, Int.not_lt.mpr inRange.1]
  exact inRange.2

end TsSpec.Timestamp
