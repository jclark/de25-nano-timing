import TsSpec.Service

/-! One hub mutex encloses the low-high-low GPIO sequence and both
MDIO transfers. Each MCTC snapshot uses a separate spinlock acquisition.
The hardware contract supplies one frozen pair per rising edge. -/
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
  let a ← w base
  let b ← w (base+1)
  let c ← w (base+2)
  let d ← w (base+3)
  return d ++ c ++ b ++ a

def Frozen (w : Words) (base : Nat) (tick : Ticks) :=
  ∀ i, i < 4 → ∀ v, w (base+i) = some v → v = tick.extractLsb' (16*i) 16

theorem assembled {w base tick got} (f : Frozen w base tick) (h : read64 w base = some got) :
    got = tick := by
  simp only [read64,bind,Option.bind_eq_some_iff, pure,Option.some.injEq] at h
  obtain ⟨a,ha,b,hb,c,hc,d,hd,rfl⟩ := h
  rw [f 0 (by decide) a ha, f 1 (by decide) b hb, f 2 (by decide) c hc, f 3 (by decide) d hd]
  bv_decide

structure Burst where
  before : Pair
  latch : Pair
  after : Pair
  data : Words
  system : Frozen data 0x0c latch.system
  device : Frozen data 0x10 latch.device

abbrev between (a x b : Pair) :=
  a.system ≤ x.system ∧ x.system ≤ b.system ∧ a.device ≤ x.device ∧ x.device ≤ b.device

def capture (b : Burst) : Option Pair := do
  let sys ← read64 b.data 0x0c
  let dev ← read64 b.data 0x10
  let x := Pair.mk sys dev
  if decide (between b.before x b.after) then some x else none

theorem captured {b x} (h : capture b = some x) :
    x = b.latch ∧ between b.before x b.after := by
  simp only [capture,bind,Option.bind_eq_some_iff] at h
  obtain ⟨sys,hs,dev,hd,h⟩ := h
  rw [assembled b.system hs,assembled b.device hd] at h
  split at h <;> simp_all
  subst x; exact ⟨rfl,by assumption⟩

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
