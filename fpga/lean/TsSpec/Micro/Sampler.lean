import TsSpec.Micro.Clock
import TsSpec.Multiphase

/-! One channel, with separate strobes for each sampling and alignment edge.
Stage j of lane k clocks at quarter max(0, floor((k-1)/(n/4)) - j).
This includes the final padding registers on the counter clock. -/
namespace TsSpec.Micro.Sampler

structure Clock where
  sample : Nat → Bool
  align : Bool
  rise90 : Bool
  fall : Bool
  fall90 : Bool

def Clock.atQuarter (e : Clock) (q : Nat) :=
  match q with
  | 0 => e.align
  | 1 => e.rise90
  | 2 => e.fall
  | _ => e.fall90

structure State (n w : Nat) where
  a : Nat → Bool
  stage : Nat → Nat → Bool
  v1 : Edge.Samples
  v2 : Edge.Samples
  last : Bool
  bin : BitVec w
  history : Nat → BitVec 64

structure Input where
  sample : Bool
  counter : BitVec 64

variable {n w : Nat}

def cleared (s : State n w) : Nat → Prop
  | 0 => s.last = false
  | k+1 => cleared s k ∧ s.a k = false ∧ s.stage k 0 = false ∧
    s.stage k 1 = false ∧ s.stage k 2 = false ∧ s.stage k 3 = false

def initial (s : State n w) := cleared s n

def hit (s : State n w) := s.v2 (n-1) != s.last
def tick (s : State n w) := bif s.bin == BitVec.ofNat w (n-1) then s.history 6 else s.history 5

def count (old : Bool) (x : Edge.Samples) : Nat → BitVec w
  | 0 => 0
  | k+1 => count old x k + (bif x k == old then 1 else 0)

def locate (n : Nat) (old : Bool) (x : Edge.Samples) : BitVec w :=
  let q : BitVec w := count old x (n-1)
  bif q == 0 then BitVec.ofNat w (n-1) else q-1

def step (s : State n w) (e : Clock) (i : Input) : State n w :=
  { a := fun k => bif e.sample k then i.sample else s.a k
    stage := fun k j => bif e.atQuarter ((k-1)/(n/4)-j) then
      (if j = 0 then s.a k else s.stage k (j-1)) else s.stage k j
    v1 := fun k => bif e.align then s.stage k 3 else s.v1 k
    v2 := fun k => bif e.align then s.v1 k else s.v2 k
    last := bif e.align then s.v2 (n-1) else s.last
    bin := bif e.align then locate n (s.v2 (n-1)) s.v1 else s.bin
    history := fun k => bif e.align then
      (if k = 0 then i.counter else s.history (k-1)) else s.history k }

def sweep (s : State n w) (cnt : BitVec 64) (x : Edge.Samples) : Nat → State n w
  | 0 => s
  | k+1 => step (sweep s cnt x k)
      ⟨fun j => j == k, k == 0, k == n/4, k == n/2, k == 3*(n/4)⟩ ⟨x k, cnt⟩

def period (s : State n w) (cnt : BitVec 64) (x : Edge.Samples) := sweep s cnt x n

/-- cnt is the counter just before a starts. Tick cnt+2 starts with x. -/
def pipeline (s : State n w) (cnt : BitVec 64) (a x : Edge.Samples) (rest : Nat → Edge.Samples) :=
  let p := period (period s cnt a) (cnt+1) x
  let q := period (period p (cnt+2) (rest 0)) (cnt+3) (rest 1)
  let r := period (period q (cnt+4) (rest 2)) (cnt+5) (rest 3)
  period (period r (cnt+6) (rest 4)) (cnt+7) (rest 5)

theorem count_eq (old : Bool) (x : Edge.Samples) (k : Nat) :
    count old x k = BitVec.ofNat w (Edge.countOld old x k) := by
  induction k with
  | zero => rfl
  | succ k ih =>
    rw [count, Edge.countOld, ih, BitVec.ofNat_add]
    cases x k == old <;> rfl

theorem bin_index (old : Bool) (x : Edge.Samples) (size : n ≤ 2^w) (pos : 0 < n) :
    (locate n old x : BitVec w).toNat = Timestamp.binOf n (Edge.countOld old x (n-1)) := by
  have h := Edge.bound old x (n-1)
  unfold locate Timestamp.binOf
  rw [count_eq]
  generalize Edge.countOld old x (n-1) = q at *
  have eq : (BitVec.ofNat w q).toNat = q := by rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt (by omega)]
  by_cases hz : q = 0
  · subst q; simp [Nat.mod_eq_of_lt (show n-1 < 2^w by omega)]
  · have nz : BitVec.ofNat w q ≠ 0 := by intro z; rw [z] at eq; simp at eq; omega
    have one : (1 : BitVec w).toNat = 1 := by
      change 1 % 2^w = 1
      exact Nat.mod_eq_of_lt (by omega)
    have le : (1 : BitVec w) ≤ BitVec.ofNat w q := by change (1 : BitVec w).toNat ≤ _; omega
    dsimp only
    rw [show (BitVec.ofNat w q == 0) = false from beq_eq_false_iff_ne.mpr nz, Bool.cond_false,
        BitVec.toNat_sub_of_le le, one, eq]
    split <;> simp_all

def aligned (s : State n w) (cnt : BitVec 64) (a x : Edge.Samples)
    (rest : Nat → Edge.Samples) (ch : Nat) :=
  let p := pipeline s cnt a x rest
  let fall := a (n-1)
  hit p = (x (n-1) != fall) ∧
    (⟨⟨ch, p.last, p.bin.toNat⟩, tick p⟩ : Event.Event) =
      Timestamp.decode n ch fall (cnt+8) (Edge.countOld fall x (n-1))

set_option maxRecDepth 4096
set_option maxHeartbeats 4000000

private theorem finish (s : State n w) (cnt : BitVec 64) (a x : Edge.Samples)
    (rest : Nat → Edge.Samples) (ch : Nat) (size : n ≤ 2^w) (pos : 0 < n)
    (data : let p := pipeline s cnt a x rest
            p.v2 (n-1) = x (n-1) ∧ p.last = a (n-1) ∧ p.bin = locate n (a (n-1)) x ∧
            p.history 6 = cnt+1 ∧ p.history 5 = cnt+2) :
    aligned s cnt a x rest ch := by
  obtain ⟨v,l,b,h6,h5⟩ := data
  simp only [aligned, hit, tick, v, l, b, h6, h5, Timestamp.decode, ← bin_index _ _ size pos]
  have test (z : BitVec w) : (z == BitVec.ofNat w (n-1)) = (z.toNat == n-1) := by
    apply Bool.eq_iff_iff.mpr
    simp [← BitVec.toNat_inj, Nat.mod_eq_of_lt (show n-1 < 2^w by omega)]
  rw [test]
  cases ((locate n (a (n-1)) x : BitVec w).toNat == n-1) <;> simp <;> bv_decide

/-- Every lane reaches the same window, even for a waveform with
multiple transitions. No initial register values are assumed. -/
theorem lanes (s : State 12 4) (cnt : BitVec 64) (a x : Edge.Samples)
    (rest : Nat → Edge.Samples) :
    ∀ k : Fin 12, (pipeline s cnt a x rest).v2 k = x k := by
  simp only [Fin.forall_fin_succ, Fin.forall_fin_zero]
  repeat' first | constructor | rfl

theorem alignment (s : State 12 4) (cnt : BitVec 64) (a x : Edge.Samples)
    (rest : Nat → Edge.Samples) (ch : Nat) : aligned s cnt a x rest ch := by
  apply finish _ _ _ _ _ _ (by decide) (by decide)
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

/-- Directly relate either polarity of the raw input to the event at
the capture port. Tick t starts with sample base. Its preceding window
can be arbitrary apart from the last level. -/
theorem transition (s : State 12 4) (t : BitVec 64) (a input : Edge.Samples)
    (rest : Nat → Edge.Samples) (ch base k : Nat) (hk : k < 12)
    (previous : a 11 = Edge.prev input base) (spaced : Edge.apart input 12)
    (change : Edge.trans input (base+k)) :
    let p := pipeline s (t-2) a (fun j => input (base+j)) rest
    hit p = true ∧
      (⟨⟨ch, p.last, p.bin.toNat⟩, tick p⟩ : Event.Event) =
        ⟨⟨ch, Edge.prev input (base+k), if k = 0 then 11 else k-1⟩,
          if k = 0 then t-1 else t⟩ := by
  obtain ⟨old,new,q⟩ := Edge.window input spaced base (base+k) (by omega) (by omega) change
  rw [show base+12-1 = base+11 by omega] at new
  rw [show base+k-base = k by omega] at q
  obtain ⟨h,event⟩ := alignment s (t-2) a (fun j => input (base+j)) rest ch
  simp only [show 12-1 = 11 by decide, previous, new, show t-2+8 = t+6 by bv_decide] at h event q
  rw [q, Timestamp.history _ _ _ _ _ hk, old] at event
  rw [old] at h
  exact ⟨h.trans (bne_iff_ne.mpr (Ne.symm change)), event⟩

theorem reduced (s : State 4 2) (cnt : BitVec 64) (a x : Edge.Samples)
    (rest : Nat → Edge.Samples) (ch : Nat) : aligned s cnt a x rest ch := by
  apply finish _ _ _ _ _ _ (by decide) (by decide)
  exact ⟨rfl,rfl,rfl,rfl,rfl⟩

end TsSpec.Micro.Sampler
