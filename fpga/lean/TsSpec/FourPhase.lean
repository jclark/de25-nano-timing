import TsSpec.Edge
import TsSpec.Timestamp

/-!
# Four-phase sampler

Assume alignment of the 64-bit counter history with the samples.
Resolve the edge to an event, then apply the common timestamp theorem.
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

open TsSpec.Arbitration TsSpec.Accounting

/-- From the four-phase samples to the calibrated timestamp. The resolved
edge is enabled, has passed any divider and has a free holding slot.
The same crossing and service hypotheses as captured_timestamp apply. -/
theorem edge_timestamp {n : Nat} (depth : Nat) (cursor : Fin n) (m : Machine)
    (s : Samples) (fall : Bool) (ch i : Nat) (spaced : apart s 4)
    (rise : rising s i) (pos : 0 < i) (channel : ch < n) (channels : n ≤ 32)
    (on : selected (m.inputs ch) (interval fall ch i)) (free : occupied m ch = false)
    (turns : List (Turn n)) (space : n ≤ capacity depth m.bus.fifo.length turns)
    (prior : List Arrivals) (reads : depth ≤ prior.length + 1)
    (tr : Trace) (st : BitVec 32)
    (sticky : interrupted tr = true → st.getLsbD 9 = true) (ok : healthy st)
    (c : Clock) (center : Table)
    (inRange : 0 ≤ time c center (interval fall ch i) ∧
               whole (time c center (interval fall ch i)) ≤ 2^63 - 1) :
    edge s (i / 4) ∧
    ∃ k queued ns frac, admit depth cursor m (sampler s fall ch (i/4)) turns = some (k, queued) ∧
      1 ≤ k ∧ k ≤ n ∧ 1 ≤ queued.fifo.length ∧ queued.fifo.length ≤ depth ∧
      timestamp c center (readInserted queued prior tr st).1 = some (ns, frac) ∧
      ns * 2^32 + frac = time c center (interval fall ch i) ∧
      -(2^31) ≤ frac ∧ frac < 2^31 := by
  obtain ⟨detected, decoded⟩ := resolve s fall ch i spaced rise pos
  refine ⟨detected, ?_⟩
  rw [decoded]
  have bin : (interval fall ch i).header.bin < 4 := by unfold interval; simp; omega
  exact captured_timestamp depth cursor m (interval fall ch i) 4 channel channels bin
    (by decide) on free turns space prior reads tr st sticky ok c center inRange

end TsSpec.Timestamp
