import TsSpec.Driver

namespace TsSpec.Bus
open Registers

theorem bank_read (d : Device) (s : State) (k : Nat) (bound : k < 8) (r : Response) :
    read d s (MISSED + 4*k) r = (s.bank d k, s) := by
  rcases show k = 0 ∨ k = 1 ∨ k = 2 ∨ k = 3 ∨ k = 4 ∨ k = 5 ∨ k = 6 ∨ k = 7 by omega with
    rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;> rfl

private theorem byte (a b c d : BitVec 8) :
    let x := d ++ c ++ b ++ a
    x.extractLsb' 0 8 = a ∧ x.extractLsb' 8 8 = b ∧
    x.extractLsb' 16 8 = c ∧ x.extractLsb' 24 8 = d := by bv_decide

theorem byte_read (d : Device) (s : State) (k : Nat) (valid : k < d.channels) (r : Response) :
    (Driver.missedWord d s k r).extractLsb' (8*(k%4)) 8 = s.missed k := by
  have := d.channelsOK
  unfold Driver.missedWord
  rw [bank_read _ _ _ (by omega)]
  simp only [State.bank, show ¬4*(k/4) ≥ d.channels by omega, ite_false]
  rcases show k%4 = 0 ∨ k%4 = 1 ∨ k%4 = 2 ∨ k%4 = 3 by omega with h|h|h|h
  · rw [h, (byte ..).1, show 4*(k/4) = k by omega]; simp [valid]
  · rw [h, (byte ..).2.1, show 4*(k/4)+1 = k by omega]; simp [valid]
  · rw [h, (byte ..).2.2.1, show 4*(k/4)+2 = k by omega]; simp [valid]
  · rw [h, (byte ..).2.2.2, show 4*(k/4)+3 = k by omega]; simp [valid]

/-- One receiving edge. Unposted increments stay in flight across CLEAR.
A lossy transfer is permitted only with a sticky warning. -/
def Transfer (x : Background) (k before generated after : Nat) :=
  before + generated = after + (x.increments k).toNat ∨ x.unreliable.getLsbD k

theorem posted (s : State) (x : Background) (k before generated after : Nat)
    (ok : Transfer x k before generated after)
    (certain : (x.advance false s).uncertain.getLsbD k = false) :
    before + generated = after + (x.increments k).toNat ∧
    (x.advance false s).missed k = s.missed k + x.increments k ∧
    s.uncertain.getLsbD k = false := by
  simp [Background.advance] at certain
  exact ⟨ok.resolve_right (by simp [certain.2]), rfl, certain.1⟩

theorem clear_missed (d : Device) (s : State) (x : Background) (k : Nat) :
    let t := x.advance true (write d s CLEAR 1).2
    t.missed k = 0 ∧ t.uncertain = x.unreliable := by
  change (0#8 = 0 ∧ (0#32 ||| x.unreliable) = x.unreliable)
  simp

end TsSpec.Bus
namespace TsSpec.Driver
open Bus Registers

structure Log where
  count : BitVec 8
  incomplete : Bool
  baseline : BitVec 8

/-- Read MISSED first, then UNCERTAIN for the same enabled bank. -/
def checkMissed (d : Device) (s t : State) (k : Nat) (enabled : Word)
    (old : BitVec 8) : Log :=
  let n := (missedWord d s k {}).extractLsb' (8*(k%4)) 8 - old
  let mask := enabled &&& (15#32 <<< (4*(k/4)))
  ⟨n, ((read d t UNCERTAIN).1 &&& mask) != 0, old+n⟩

theorem logged (d : Device) (s t : State) (k : Nat) (en : Word) (old : BitVec 8)
    (valid : k < d.channels) :
    let r := checkMissed d s t k en old
    r.count = s.missed k - old ∧ r.baseline = s.missed k ∧
    (r.incomplete ↔ (t.uncertain &&& (en &&& (15#32 <<< (4*(k/4)))) ≠ 0)) := by
  simp only [checkMissed, byte_read _ _ _ valid]
  change _ ∧ _ ∧ ((t.uncertain &&& _ != 0) = true ↔ _)
  simp; bv_decide

theorem exact_count (d : Device) (s t : State) (k : Nat) (en : Word) (old : BitVec 8)
    (valid : k < d.channels) (n : Nat) (small : n < 256)
    (delta : s.missed k = old + BitVec.ofNat 8 n) :
    (checkMissed d s t k en old).count.toNat = n := by
  rw [(logged d s t k en old valid).1, delta]
  simp [BitVec.toNat_ofNat, Nat.mod_eq_of_lt small]; omega


/-- Consecutive receiving edges between two reads, without CLEAR or
reset. Intervening accesses may change any other register. -/
inductive Span (k : Nat) : State → Nat → State → Nat → Nat → Prop where
  | start (s debt) : Span k s debt s debt 0
  | step {s initial t before total} (prior : Span k s initial t before total)
      (b : State) (same : b.missed k = t.missed k) (sticky : b.uncertain = t.uncertain)
      (x : Background) (generated after : Nat) (ok : Transfer x k before generated after) :
      Span k s initial (x.advance false b) after (total + generated)

theorem Span.balance {k s initial t after total} (span : Span k s initial t after total)
    (certain : t.uncertain.getLsbD k = false) :
    ∃ n, initial + total = after + n ∧ t.missed k = s.missed k + BitVec.ofNat 8 n := by
  induction span with
  | start => exact ⟨0, by simp⟩
  | step prior b same sticky x generated after ok ih =>
    obtain ⟨sum, count, clean⟩ := posted _ _ _ _ _ _ ok certain
    rw [sticky] at clean
    obtain ⟨n,eq,delta⟩ := ih clean
    refine ⟨n + (x.increments k).toNat, by omega, ?_⟩
    rw [count, same, delta, BitVec.add_assoc, BitVec.ofNat_add, BitVec.ofNat_toNat]; simp

theorem interval {d : Device} {k s initial t after total} (span : Span k s initial t after total)
    (valid : k < d.channels) (en : Word) (active : en.getLsbD k)
    (u : State) (gap : During d t u) (clean : u.resetSeen = false)
    (quiet : (checkMissed d t u k en (s.missed k)).incomplete = false) :
    ∃ n, initial + total = after + n ∧
      (checkMissed d t u k en (s.missed k)).count.toNat = n % 256 := by
  have mask : (15#32 <<< (4*(k/4))).getLsbD k = true := by
    have := d.channelsOK
    rw [BitVec.getLsbD_shiftLeft]
    have bit : k - 4*(k/4) < 4 := by omega
    generalize h : k - 4*(k/4) = i at *
    rcases show i = 0 ∨ i = 1 ∨ i = 2 ∨ i = 3 by omega with rfl|rfl|rfl|rfl <;>
      simp [show 4*(k/4) ≤ k by omega, show k < 32 by omega] <;> decide
  have zero : u.uncertain &&& (en &&& (15#32 <<< (4*(k/4)))) = 0 := by
    apply Classical.byContradiction
    intro no
    have := (logged d t u k en (s.missed k) valid).2.2.mpr no
    simp [quiet] at this
  have endBit := congrArg (fun v : Word => v.getLsbD k) zero
  simp [mask, active] at endBit
  have sticky : ∀ {a b}, During d a b → b.resetSeen = false →
      b.uncertain.getLsbD k = false → a.uncertain.getLsbD k = false := by
    intro a b run
    induction run with
    | stop => simp
    | next x src legal rest ih =>
      intro good bit
      have := ih good bit
      simp [Background.advance] at this
      exact this.1
    | reset h rest ih =>
      intro good
      have := rest.frame.1 h
      simp [good] at this
  obtain ⟨n,eq,count⟩ := span.balance (sticky gap clean endBit)
  refine ⟨n,eq,?_⟩
  rw [(logged d t u k en (s.missed k) valid).1, count]
  simp [BitVec.toNat_ofNat]; omega

end TsSpec.Driver
