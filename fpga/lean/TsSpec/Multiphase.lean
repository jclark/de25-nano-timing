import TsSpec.Edge
import TsSpec.Timestamp

/-!
# Multiphase sampler

Assume alignment of the 64-bit counter history with the samples.
Resolve the edge to an event, then apply the common timestamp theorem.
-/
namespace TsSpec.Timestamp
open TsSpec.Event TsSpec.Protocol TsSpec.Edge

/-- Six cycles of latency. The first sample of a tick ends the last
bin of the preceding tick, including across 64-bit wrap. -/
def binOf (n q : Nat) := if q = 0 then n-1 else q-1

def decode (n ch : Nat) (fall : Bool) (cnt : BitVec 64) (q : Nat) : Event :=
  ⟨⟨ch, fall, binOf n q⟩, if binOf n q == n-1 then cnt - 7 else cnt - 6⟩

theorem history (n ch : Nat) (fall : Bool) (p : BitVec 64) (q : Nat) (hq : q < n) :
    decode n ch fall (p + 6) q =
      ⟨⟨ch, fall, binOf n q⟩, if q = 0 then p - 1 else p⟩ := by
  have eq : binOf n q = n-1 ↔ q = 0 := by unfold binOf; split <;> omega
  simp only [decode, beq_iff_eq, eq]
  split <;> congr 1 <;> bv_decide

/-- Invert a falling waveform so the new level is true. -/
def sampler (n : Nat) (s : Samples) (fall : Bool) (ch p : Nat) : Event :=
  decode n ch fall (BitVec.ofNat 64 p + 6) (index n s p)

def interval (n : Nat) (fall : Bool) (ch i : Nat) : Event :=
  ⟨⟨ch, fall, (i-1) % n⟩, BitVec.ofNat 64 ((i-1) / n)⟩

variable {n : Nat}

theorem resolve (hn : 0 < n) (s : Samples) (fall : Bool) (ch i : Nat) (spaced : apart s n)
    (rise : rising s i) (pos : 0 < i) :
    edge n s (i / n) ∧ sampler n s fall ch (i / n) = interval n fall ch i := by
  obtain ⟨ed, ix⟩ := rising_gives_edge hn s spaced i rise
  refine ⟨ed, ?_⟩
  unfold stamp at ix
  have := Nat.div_add_mod i n
  have := Nat.mod_lt i hn
  have := Nat.div_add_mod (i-1) n
  have := Nat.mod_lt (i-1) hn
  unfold sampler interval
  rw [history _ _ _ _ _ (by omega), binOf]
  split
  · have hc : i/n = (i-1)/n + 1 := by
      have le : (i-1)/n < i/n := Nat.div_lt_iff_lt_mul hn |>.mpr (by rw [Nat.mul_comm]; omega)
      have lb := Nat.mul_le_mul_left n le
      rw [Nat.mul_succ] at lb
      apply Classical.byContradiction
      intro bad
      have lt := Nat.mul_lt_mul_of_pos_left (show (i-1)/n+1 < i/n by omega) hn
      rw [Nat.mul_succ] at lt
      omega
    have hb := congrArg (n * ·) hc
    rw [Nat.mul_succ] at hb
    rw [show (i-1)%n = n-1 by omega, hc, BitVec.ofNat_add]
    simp
    bv_decide
  · have hc : (i-1)/n = i/n := Nat.div_eq_of_lt_le (by rw [Nat.mul_comm]; omega)
      (by rw [Nat.add_mul, Nat.one_mul, Nat.mul_comm]; omega)
    simp only [hc] at *
    congr 2
    omega

open TsSpec.Arbitration TsSpec.Accounting

/-- From the samples to the calibrated timestamp. The resolved
edge is enabled, has passed any divider and has a free holding slot.
The same crossing and service hypotheses as captured_timestamp apply. -/
theorem edge_timestamp (hn : 0 < n) (d : Bus.Device) (bus : Bus.State)
    (cursor : Fin d.channels) (pending : List Event)
    (s : Samples) (fall : Bool) (ch i : Nat) (spaced : apart s n)
    (rise : rising s i) (pos : 0 < i) (channel : ch < d.channels) (bins : d.bins ch = n)
    (on : (Bus.sample d bus (interval n fall ch i)).1)
    (free : occupied (Bus.machine d bus pending) ch = false)
    (turns : List (Turn d.channels)) (space : d.channels ≤ capacity d.depth bus.queue.fifo.length turns)
    (prior : List Arrivals) (reads : d.depth ≤ prior.length + 1)
    (tr : Trace) (ok : healthy bus.status) (stable : interrupted tr = false)
    (c : Clock) (center : Table) (skew : Int)
    (inRange : 0 ≤ time c center (interval n fall ch i) skew ∧
               whole (time c center (interval n fall ch i) skew) ≤ 2^63 - 1) :
    edge n s (i / n) ∧
    ∃ k queued ns frac, offer d bus cursor pending (sampler n s fall ch (i/n)) turns = some (k, queued) ∧
      1 ≤ k ∧ k ≤ d.channels ∧ 1 ≤ queued.fifo.length ∧ queued.fifo.length ≤ d.depth ∧
      timestamp c center (readInserted d bus queued prior tr).1 skew = some (ns, frac) ∧
      ns * 2^32 + frac = time c center (interval n fall ch i) skew ∧
      -(2^31) ≤ frac ∧ frac < 2^31 := by
  obtain ⟨detected, decoded⟩ := resolve hn s fall ch i spaced rise pos
  refine ⟨detected, ?_⟩
  rw [decoded]
  have bin : (interval n fall ch i).header.bin < n := Nat.mod_lt _ hn
  have valid : d.valid (interval n fall ch i) := by
    refine ⟨channel, ?_⟩
    change (interval n fall ch i).header.bin < d.bins ch
    rw [bins]
    exact bin
  exact captured_timestamp d bus cursor pending (interval n fall ch i) valid on free turns space
    prior reads tr ok stable c center skew inRange

end TsSpec.Timestamp
