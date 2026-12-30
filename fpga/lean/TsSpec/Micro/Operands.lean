import TsSpec.Micro.Memory

namespace TsSpec.Micro.Engine
open Driver

def Job.position (j : Job) (k : K) := (j.mid k * P + j.total)/(2*j.total)
def Job.phase (j : Job) (k : K) := (j.x k * 65536 + P/2)/P

theorem sum_step (j : Job) (k : K) (v : BitVec 26) (eq : v.toNat = j.prior k) :
    (v + (j.count k).zeroExtend 26).toNat = if k = 3 then j.total else j.prior (k+1) := by
  obtain ⟨h,a,b⟩ := prefix_count j k
  rw [← h]
  simp [BitVec.toNat_add,eq]
  omega

theorem load_step (j : Job) (k : K) (v : BitVec 19) (eq : v.toNat = j.prior k)
    (small : j.total < 524288) :
    ((v ++ 0#1) + (j.count k).zeroExtend 20).toNat = j.mid k ∧
    (k ≠ 3 → (v + j.count k).toNat = j.prior (k+1)) := by
  obtain ⟨h,a,_⟩ := prefix_count j k
  simp [BitVec.toNat_add,BitVec.toNat_append,Nat.shiftLeft_eq,eq,Job.mid]
  constructor
  · rw [Nat.mod_eq_of_lt (by omega), Nat.mul_comm]
  · intro ne
    simp [ne] at h
    rw [Nat.mod_eq_of_lt (by omega)]
    exact h

def start (s : State) (i : Input) :=
  Divide.step s.v sys ⟨true,true,Centers.numerator s.d (wires s i),Centers.denominator s.d (wires s i)⟩

theorem position_start (s : State) (i : Input) (j : Job) (p : s.c.phase = 4)
    (m : s.d.midpoint.toNat = j.mid s.d.k) (t : s.d.total.toNat = j.total)
    (nz : 4096 ≤ j.total) : Computing (start s i) (j.position s.d.k) := by
  have dn : (Centers.denominator s.d (wires s i)).toNat = 2*j.total := by
    simp [Centers.denominator,wires,data,p,BitVec.toNat_shiftLeft,Nat.shiftLeft_eq,← t]
    omega
  have num : (Centers.numerator s.d (wires s i)).toNat = j.mid s.d.k * P + j.total := by
    have arith (x : BitVec 20) (y : BitVec 26) :
        (x.zeroExtend 64 * Centers.period + y.zeroExtend 64).toNat = x.toNat * P + y.toNat := by
      rw [BitVec.toNat_add,BitVec.toNat_mul]
      simp [Centers.period,P]
      omega
    have ph : (wires s i).phase = 4 := p
    unfold Centers.numerator
    rw [ph]
    have h := arith s.d.midpoint s.d.total
    rw [m,t] at h
    exact h
  have pos : 0 < Centers.denominator s.d (wires s i) := by
    rw [BitVec.lt_def,dn]; simp; omega
  have res := start_div s.v (Centers.numerator s.d (wires s i)) _ pos
  rw [dn,num] at res
  exact res

theorem phase_start (s : State) (i : Input) (j : Job) (p : s.c.phase = 7)
    (x : s.d.center.toNat = j.x s.d.k) : Computing (start s i) (j.phase s.d.k) := by
  have dn : (Centers.denominator s.d (wires s i)).toNat = P := by
    simp [Centers.denominator,wires,data,p,Centers.period,P]
  have num : (Centers.numerator s.d (wires s i)).toNat = j.x s.d.k * 65536 + P/2 := by
    have arith (z : BitVec 34) :
        ((z.zeroExtend 64 <<< 16) + 5368709120#64).toNat = z.toNat * 65536 + P/2 := by
      rw [BitVec.toNat_add,BitVec.toNat_shiftLeft,Nat.shiftLeft_eq]
      simp only [BitVec.zeroExtend,BitVec.toNat_setWidth]
      change (z.toNat % 2^64 * 2^16 % 2^64 + 5368709120) % 2^64 = _
      unfold P
      omega
    have h := arith s.d.center
    rw [x] at h
    have ph : (wires s i).phase = 7 := p
    unfold Centers.numerator
    rw [ph]
    exact h
  have pos : 0 < Centers.denominator s.d (wires s i) := by
    rw [BitVec.lt_def,dn]; decide
  have res := start_div s.v (Centers.numerator s.d (wires s i)) _ pos
  rw [dn,num] at res
  exact res

def cand (s : State) := bif s.c.auto then
  (bif s.v.bits.ult Centers.period then s.v.bits else Centers.period - 1) else s.d.manual

theorem computed (s : State) (j : Job) (a : s.c.auto) (b : j.auto)
    (q : s.v.bits.toNat = j.position s.d.k) : (cand s).toNat = j.x s.d.k := by
  simp [cand,a,Job.x,b,Setup.position,Centers.period,BitVec.ult,q,Job.position,P]
  split
  · rename_i h
    exact q.trans (Nat.min_eq_left (Nat.le_of_lt_succ h)).symm
  · rename_i h
    exact (Nat.min_eq_right (Nat.le_trans (by decide : 10737418239 ≤ 10737418240) (Nat.le_of_not_gt h))).symm

theorem check (s : State) (i : Input) (j : Job) (x : (cand s).toNat = j.x s.d.k)
    (prev : s.d.k ≠ 0 → s.d.center.toNat = j.x (s.d.k-1)) :
    Centers.valid s.d (data s i) ↔ Good j.x s.d.k := by
  change ((cand s).ult Centers.period && (s.d.k == 0 ||
    (s.d.center.zeroExtend 64).ule (cand s))) = true ↔ _
  by_cases z : s.d.k = 0
  · simp [Good,BitVec.ult,Centers.period,x,z,P]
  · simp [Good,BitVec.ult,BitVec.ule,Centers.period,x,P]
    have lim := s.d.center.isLt
    rw [Nat.mod_eq_of_lt (show s.d.center.toNat < 18446744073709551616 by omega),prev z]
    simp

end TsSpec.Micro.Engine
