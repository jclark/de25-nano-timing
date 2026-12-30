import TsSpec.Micro.Public

/-! Exact arithmetic for the two passes over four 19-bit counts. -/
namespace TsSpec.Micro.Engine
open Driver
abbrev K := BitVec 2
abbrev P : Nat := 10737418240
abbrev Row := K → Nat
abbrev Word := BitVec 50
def line (x : Row) := [x 0,x 1,x 2,x 3]
def packed (x : Nat) : Word :=
  BitVec.ofNat 34 x ++ BitVec.ofNat 16 (Timestamp.encode P x)

structure Job where
  auto : Bool
  counts : BitVec 76
  lo : Nat → BitVec 32
  hi : Nat → BitVec 32

def Job.count (j : Job) (k : K) := j.counts.extractLsb' (19*(3-k.toNat)) 19
def Job.hist (j : Job) := line fun k => (j.count k).toNat
def Job.total (j : Job) := j.hist.sum
def Job.prior (j : Job) (k : K) :=
  (if k = 0 then 0 else (j.count 0).toNat) +
  (if k < 2 then 0 else (j.count 1).toNat) +
  (if k < 3 then 0 else (j.count 2).toNat)
def Job.mid (j : Job) (k : K) := 2*j.prior k + (j.count k).toNat
def Job.raw (j : Job) (k : K) := j.hi k.toNat ++ j.lo k.toNat
def Job.x (j : Job) (k : K) :=
  if j.auto then Setup.position P j.total (j.mid k) else (j.raw k).toNat
def Job.HasData (j : Job) := j.auto → 4096 ≤ j.total ∧ j.total < 524288
def Good (x : Row) (k : K) := x k < P ∧ (k = 0 ∨ x (k-1) ≤ x k)
def Job.OK (j : Job) := j.HasData ∧ ∀ k, Good j.x k

theorem four (k : K) : k = 0 ∨ k = 1 ∨ k = 2 ∨ k = 3 := by bv_decide

theorem pick_eq {n} (v : Nat → BitVec n) (k : K) : Centers.pick v k = v k.toNat := by
  rcases four k with rfl|rfl|rfl|rfl <;> rfl

theorem prefix_count (j : Job) (k : K) :
    j.prior k + (j.count k).toNat = (if k = 3 then j.total else j.prior (k+1)) ∧
    j.prior k + (j.count k).toNat ≤ j.total ∧ j.total < 2^26 := by
  have a := (j.count 0).isLt
  have b := (j.count 1).isLt
  have c := (j.count 2).isLt
  have d := (j.count 3).isLt
  rcases four k with rfl|rfl|rfl|rfl <;>
    simp [Job.prior, Job.total, Job.hist, line] <;> omega

theorem valid_iff (x : Row) : CalPort.valid 4 P (line x) ↔ ∀ k, Good x k := by
  simp [CalPort.valid,line,List.pairwise_cons]
  constructor
  · intro h k
    rcases four k with rfl|rfl|rfl|rfl <;> simp [Good] <;> omega
  · intro h
    have a := h 0
    have b := h 1
    have c := h 2
    have d := h 3
    simp [Good] at a b c d
    omega

theorem automatic_line (j : Job) (auto : j.auto) :
    line j.x = Setup.centersFrom P j.total 0 j.hist := by
  simp [line,Job.x,auto,Job.mid,Job.prior,Setup.centersFrom,Job.hist]

theorem phase_word (x : BitVec 34) (q : BitVec 64)
    (bound : x.toNat < P) (eq : q.toNat = (x.toNat * 65536 + P/2)/P) :
    (x ++ (bif q.getLsbD 16 then 65535#16 else q.setWidth 16)) = packed x.toNat := by
  have top : q.getLsbD 16 = decide (65536 ≤ q.toNat) := by
    have lim : q.toNat ≤ 65536 := by unfold P at *; omega
    have a : q.ule 65536 := by simpa [BitVec.ule_eq_decide] using lim
    rw [← show (65536#64).ule q = decide (65536 ≤ q.toNat) by simp [BitVec.ule_eq_decide]]
    bv_decide
  unfold packed Timestamp.encode
  rw [top,← eq, BitVec.ofNat_toNat]
  by_cases h : 65536 ≤ q.toNat
  · simp [h,Nat.min_eq_right (show 65535 ≤ q.toNat by omega)]
  · simp [h,Nat.min_eq_left (show q.toNat ≤ 65535 by omega),BitVec.ofNat_toNat]


/-- The controller starts the divider once, then observes BUSY until
the last quotient bit has arrived. Operand pins may change while waiting. -/
def Computing (v : Divide.State) (answer : Nat) :=
  ∃ s n d k, 0 < d ∧ k ≤ 64 ∧ v = Divide.run s n d k ∧ answer = n.toNat / d.toNat

theorem start_div (v : Divide.State) (n : BitVec 64) (d : BitVec 42) (pos : 0 < d) :
    Computing (Divide.step v sys ⟨true,true,n,d⟩) (n.toNat / d.toNat) :=
  ⟨v,n,d,0,pos,by decide,rfl,rfl⟩

theorem Computing.waiting {v q} (run : Computing v q) (busy : Divide.busy v) :
    Computing (Divide.advance v) q ∧ (Divide.advance v).left.toNat < v.left.toNat := by
  obtain ⟨s,n,d,k,pos,lim,rfl,rfl⟩ := run
  have old := Divide.remaining s n d pos k lim
  have nz : (Divide.run s n d k).left.toNat ≠ 0 := by
    simpa [Divide.busy,← BitVec.toNat_inj] using busy
  have b : k+1 ≤ 64 := by omega
  exact ⟨⟨s,n,d,k+1,pos,b,rfl,rfl⟩,by
    have next := Divide.remaining s n d pos (k+1) b
    rw [Divide.run] at next
    omega⟩

theorem Computing.finished {v q} (run : Computing v q) (done : Divide.busy v = false) :
    v.bits.toNat = q ∧ Divide.advance v = v := by
  constructor
  · obtain ⟨s,n,d,k,pos,lim,rfl,rfl⟩ := run
    have old := Divide.remaining s n d pos k lim
    have z : (Divide.run s n d k).left.toNat = 0 := by
      simpa [Divide.busy,← BitVec.toNat_inj] using done
    obtain rfl : k = 64 := by omega
    exact (Divide.quotient s n d pos).2
  · have z : v.left = 0 := by simpa [Divide.busy] using done
    simp [Divide.advance,Divide.step,sys,done,← z]

end TsSpec.Micro.Engine
