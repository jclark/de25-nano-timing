import TsSpec.Service

/-! One hub mutex encloses the low-high-low GPIO sequence and both
MDIO transfers. Each MCTC snapshot uses a separate spinlock acquisition.
One edge samples both counters. MDIO publication may lag independently. -/
namespace TsSpec.Driver.Hub
open Bus Timestamp

abbrev Ticks := BitVec 64
structure Pair where
  system : Ticks
  device : Ticks

def setPin (gpio : Word) (high : Bool) :=
  if high then gpio ||| 0x10000 else gpio &&& ~~~0x10000

theorem pin (gpio : Word) (high : Bool) :
    (setPin gpio high).getLsbD 16 = high ∧
    setPin gpio high &&& ~~~0x10000 = gpio &&& ~~~0x10000 := by
  unfold setPin; bv_decide

def address (reg : BitVec 5) : Word := 0x150000 ||| reg.zeroExtend 32
def command (divider : BitVec 3) : Word := 0x430000 ||| (divider.zeroExtend 32 <<< 19)

theorem request (reg : BitVec 5) (divider : BitVec 3) :
    (address reg).extractLsb' 16 5 = 0x15 ∧ (address reg).extractLsb' 0 5 = reg ∧
    (command divider).getLsbD 22 ∧ (command divider).extractLsb' 19 3 = divider ∧
    (command divider).extractLsb' 16 2 = 3 := by
  unfold address command; bv_decide

/-- A failed wait before or after a command yields no data word. -/
abbrev Words := Nat → Option (BitVec 16)

def read64 (w : Words) (base : Nat) : Option Ticks := do
  let d ← w (base+3)
  let c ← w (base+2)
  let b ← w (base+1)
  let a ← w base
  return d ++ c ++ b ++ a

/-- Each bank switches once from an earlier snapshot to this sample.
The last freshWords reads see the new value, possibly none or all.
Only a mixed read with a narrow bracket needs a sampling bound. -/
structure Publication (w : Words) (base : Nat) (lo sample hi : Ticks) where
  old : Ticks
  stale : old < lo
  freshWords : Nat
  prompt : 0 < freshWords → freshWords < 4 → hi.toNat - lo.toNat < 65536 →
    lo.toNat ≤ sample.toNat ∧ sample.toNat < lo.toNat + 65536
  words : ∀ i, i < 4 → ∀ v, w (base+i) = some v →
    v = (if i < freshWords then sample else old).extractLsb' (16*i) 16

def accepted (lo x hi : Ticks) : Prop :=
  lo ≤ x ∧ x ≤ hi ∧ hi.toNat - lo.toNat < 65536

instance (lo x hi : Ticks) : Decidable (accepted lo x hi) := by
  unfold accepted
  infer_instance

private theorem unique_low {lo x y hi : Ticks} (ok : accepted lo x hi)
    (ys : lo.toNat ≤ y.toNat ∧ y.toNat < lo.toNat + 65536)
    (low : x.extractLsb' 0 16 = y.extractLsb' 0 16) :
    x = y := by
  have rem := congrArg BitVec.toNat low
  simp at rem
  obtain ⟨l,r,width⟩ := ok
  obtain ⟨l',r'⟩ := ys
  change lo.toNat ≤ x.toNat at l
  change x.toNat ≤ hi.toNat at r
  apply BitVec.eq_of_toNat_eq
  omega

/-- Once the low word is fresh, the narrow bracket uniquely determines
all upper bits even if the hardware returned old high words. -/
theorem assembled {w base lo sample hi got} (p : Publication w base lo sample hi)
    (h : read64 w base = some got) (ok : accepted lo got hi) : got = sample := by
  simp only [read64,bind,Option.bind_eq_some_iff, pure,Option.some.injEq] at h
  obtain ⟨d,hd,c,hc,b,hb,a,ha,rfl⟩ := h
  by_cases complete : 4 ≤ p.freshWords
  · rw [p.words 0 (by decide) a ha, p.words 1 (by decide) b hb,
        p.words 2 (by decide) c hc, p.words 3 (by decide) d hd,
        ite_eq_left (show 0 < p.freshWords by omega), ite_eq_left (show 1 < p.freshWords by omega),
        ite_eq_left (show 2 < p.freshWords by omega), ite_eq_left (show 3 < p.freshWords by omega)]
    bv_decide
  by_cases fresh : 0 < p.freshWords
  · have low : (d ++ c ++ b ++ a).extractLsb' 0 16 = sample.extractLsb' 0 16 := by
      rw [p.words 0 (by decide) a ha, ite_eq_left fresh]
      bv_decide
    exact unique_low ok (p.prompt fresh (by omega) ok.2.2) low
  · have same : d ++ c ++ b ++ a = p.old := by
      rw [p.words 0 (by decide) a ha, p.words 1 (by decide) b hb,
          p.words 2 (by decide) c hc, p.words 3 (by decide) d hd]
      simp only [show p.freshWords = 0 by omega, Nat.not_lt_zero, ite_false]
      bv_decide
    have stale := p.stale
    have bound := ok.1
    rw [same] at bound
    change lo.toNat ≤ p.old.toNat at bound
    change p.old.toNat < lo.toNat at stale
    omega

structure Burst where
  before : Pair
  latch : Pair
  after : Pair
  data : Words
  system : Publication data 0x0c before.system latch.system after.system
  device : Publication data 0x10 before.device latch.device after.device

abbrev between (a x b : Pair) :=
  a.system ≤ x.system ∧ x.system ≤ b.system ∧ a.device ≤ x.device ∧ x.device ≤ b.device

def capture (b : Burst) : Option Pair := do
  let sys ← read64 b.data 0x0c
  let dev ← read64 b.data 0x10
  if accepted b.before.system sys b.after.system ∧ accepted b.before.device dev b.after.device
  then some ⟨sys,dev⟩ else none

theorem captured {b x} (h : capture b = some x) :
    x = b.latch ∧ between b.before x b.after := by
  simp only [capture,bind,Option.bind_eq_some_iff] at h
  obtain ⟨sys,hs,dev,hd,h⟩ := h
  split at h
  · rename_i ok
    obtain ⟨rfl⟩ := Option.some.inj h
    have es := assembled b.system hs ok.1
    have ed := assembled b.device hd ok.2
    exact ⟨by rw [es,ed], ok.1.1, ok.1.2.1, ok.2.1, ok.2.2.1⟩
  · contradiction

structure Attempt where
  start : PHC
  finish : PHC
  changes : Across start finish
  limit : finish.generation < start.generation + 2^64
  burst : Option Burst
  healthy : Bool

inductive Result where
  | failed | changed | pair (system : Ticks) (deviceNS : Int)

def once (a : Attempt) :=
  match a.burst.bind capture with
  | none => Result.failed
  | some p =>
    if !a.healthy then .failed
    else if BitVec.ofNat 64 a.start.generation != BitVec.ofNat 64 a.finish.generation then .changed
    else .pair p.system (atTick a.finish.clock p.device.toNat / 2^32)

def retry (a : Nat → Attempt) (i : Nat) : Nat → Result
  | 0 => once (a i)
  | n+1 => match once (a i) with
    | .changed => retry a (i+1) n
    | out => out

def Valid (a : Attempt) (system : Ticks) (ns : Int) :=
  a.healthy ∧ ∃ b, a.burst = some b ∧ between b.before b.latch b.after ∧
    system = b.latch.system ∧ ns = atTick a.start.clock b.latch.device.toNat / 2^32

theorem once_valid {a sys ns} (h : once a = .pair sys ns) : Valid a sys ns := by
  unfold once at h
  split at h
  · contradiction
  · rename_i p got
    split at h
    · contradiction
    · rename_i good
      split at h
      · contradiction
      · rename_i same
        simp at same good h
        obtain ⟨b,eq,read⟩ := Option.bind_eq_some_iff.mp got
        obtain ⟨e,ok⟩ := captured read
        subst p
        rw [a.changes.convert a.limit same] at h
        exact ⟨good,b,eq,ok,h.1.symm,h.2.symm⟩

theorem retry_valid {a sys ns} (i n : Nat) (h : retry a i n = .pair sys ns) :
    ∃ j, i ≤ j ∧ j ≤ i+n ∧ Valid (a j) sys ns ∧ ∀ k, i ≤ k → k < j → once (a k) = .changed := by
  induction n generalizing i with
  | zero => exact ⟨i,by omega,by omega,once_valid h,by intros; omega⟩
  | succ n ih =>
    rw [retry] at h
    cases eq : once (a i) with
    | failed => simp [eq] at h
    | pair _ _ =>
      rw [eq] at h
      cases h
      exact ⟨i,by omega,by omega,once_valid eq,by intros; omega⟩
    | changed =>
      rw [eq] at h
      obtain ⟨j,lo,hi,x,y⟩ := ih _ h
      refine ⟨j,by omega,by omega,x,?_⟩
      intro k l r
      by_cases e : k = i
      · exact e ▸ eq
      · exact y k (by omega) r

theorem three_attempts {a sys ns} (h : retry a 0 2 = .pair sys ns) :
    ∃ j, j < 3 ∧ Valid (a j) sys ns ∧ ∀ k, k < j → once (a k) = .changed := by
  obtain ⟨j,_,bound,ok,earlier⟩ := retry_valid _ _ h
  exact ⟨j,by omega,ok,fun k => earlier k (Nat.zero_le k)⟩

end TsSpec.Driver.Hub
