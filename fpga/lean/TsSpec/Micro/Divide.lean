import TsSpec.Micro.Clock

/-! Restoring divider shared by position and phase. At most 42 bits
of divisor for a 1 MHz or faster counter. -/
namespace TsSpec.Micro.Divide
structure State where
  bits : BitVec 64
  rem : BitVec 42
  divisor : BitVec 42
  left : BitVec 7

structure Input where
  resetN : Bool
  start : Bool
  numerator : BitVec 64
  denominator : BitVec 42

def initial (_ : State) := True
def busy (s : State) := s.left != 0
def trial (s : State) := s.rem ++ s.bits.extractLsb' 63 1
def digit (s : State) := (s.divisor.zeroExtend 43).ule (trial s)

def step (s : State) (e : Edges) (i : Input) : State :=
  if e.sys then
    { bits := bif i.start then i.numerator else bif busy s then
        s.bits.extractLsb' 0 63 ++ BitVec.ofBool (digit s) else s.bits
      rem := bif i.start then 0 else bif busy s then
        ((trial s) - (bif digit s then s.divisor.zeroExtend 43 else 0)).setWidth 42 else s.rem
      divisor := bif i.start then i.denominator else s.divisor
      left := bif !i.resetN then 0 else bif i.start then 64 else
        bif busy s then s.left - 1 else 0 }
  else s



def advance (s : State) := step s sys ⟨true,false,0,0⟩
def run (s : State) (n : BitVec 64) (d : BitVec 42) : Nat → State
  | 0 => step s sys ⟨true,true,n,d⟩
  | k+1 => advance (run s n d k)

/-- Account for the bit shifted out of the numerator and the quotient
bit shifted into its place, without modular arithmetic. -/
private theorem shift (s : State) (valid : s.rem < s.divisor) (on : busy s) :
    let t := advance s
    let bit := (digit s).toNat
    let high := (s.bits.extractLsb' 63 1).toNat
    t.bits.toNat + high * 2^64 = 2*s.bits.toNat + bit ∧
    t.rem.toNat + bit*s.divisor.toNat = 2*s.rem.toNat + high ∧
    t.left.toNat + 1 = s.left.toNat ∧ t.rem < s.divisor := by
  have cat {a b : Nat} (x : BitVec a) (y : BitVec b) :
      (x ++ y).toNat = x.toNat * 2^b + y.toNat := by
    rw [BitVec.toNat_append, ← Nat.shiftLeft_add_eq_or_of_lt y.isLt, Nat.shiftLeft_eq]
  have h₁ : s.rem.toNat < s.divisor.toNat := valid
  have h₂ := s.divisor.isLt
  have h₃ := s.left.isLt
  have h₄ := s.bits.isLt
  have h₅ : s.left.toNat ≠ 0 := by
    simpa [busy,← BitVec.toNat_inj] using on
  have test := congrArg BitVec.toNat (show trial s = s.rem ++ s.bits.extractLsb' 63 1 by rfl)
  rw [cat] at test
  simp only [advance,step,sys,on,Bool.cond_true,Bool.cond_false,Bool.not_true,ite_true,cat,BitVec.toNat_ofBool,
    BitVec.lt_def]
  cases h : digit s <;>
    simp [digit,BitVec.ule_eq_decide,test,BitVec.zeroExtend,Nat.shiftRight_eq_div_pow] at h ⊢ <;> omega

/-- q is the quotient prefix after k edges. The low k bits of the
shift register hold that prefix. The remaining bits hold the input tail. -/
private theorem invariant (s : State) (n : BitVec 64) (d : BitVec 42) (pos : 0 < d)
    (k : Nat) (bound : k ≤ 64) :
    let t := run s n d k
    t.divisor = d ∧ t.rem < d ∧ t.left.toNat + k = 64 ∧
    ∃ q, q < 2^k ∧ n.toNat * 2^k + q = t.bits.toNat + (t.rem.toNat + q*d.toNat)*2^64 := by
  induction k with
  | zero => exact ⟨rfl,pos,rfl,0,by decide,by simp [run,step,sys]⟩
  | succ k ih =>
    let a := run s n d k
    obtain ⟨same,small,left,q,lt,eq⟩ := ih (by omega)
    have v : a.rem < a.divisor := same.symm ▸ small
    have on : busy a := by
      simp only [busy,bne_iff_ne]; intro z
      change a.left.toNat + k = 64 at left
      rw [z] at left; simp at left; omega
    obtain ⟨bits,rem,dec,less⟩ := shift a v on
    change a.divisor = d at same
    rw [same] at rem
    change a.left.toNat + k = 64 at left
    change n.toNat * 2^k + q = a.bits.toNat + (a.rem.toNat + q*d.toNat)*2^64 at eq
    change (advance a).divisor = d ∧ (advance a).rem < d ∧ (advance a).left.toNat + (k+1) = 64 ∧ _
    refine ⟨same,?_,by omega,2*q+(digit a).toNat,?_,?_⟩
    · rw [← same]; exact less
    · rw [Nat.pow_succ]; cases digit a <;> simp <;> omega
    · rw [Nat.pow_succ,← Nat.mul_assoc,Nat.add_mul (2*q) _ d.toNat,Nat.mul_assoc 2 q]
      change n.toNat * 2^k * 2 + _ = (advance a).bits.toNat +
        ((advance a).rem.toNat + (2*(q*d.toNat) + (digit a).toNat*d.toNat))*2^64
      omega

theorem remaining (s : State) (n : BitVec 64) (d : BitVec 42) (pos : 0 < d)
    (k : Nat) (bound : k ≤ 64) : (run s n d k).left.toNat + k = 64 :=
  (invariant s n d pos k bound).2.2.1

theorem quotient (s : State) (n : BitVec 64) (d : BitVec 42) (pos : 0 < d) :
    let t := run s n d 64
    !busy t ∧ t.bits.toNat = n.toNat / d.toNat := by
  obtain ⟨_,small,left,q,lt,eq⟩ := invariant s n d pos 64 (by decide)
  let t := run s n d 64
  have h : t.rem.toNat < d.toNat := small
  have size := t.bits.isLt
  change t.left.toNat + 64 = 64 at left
  change n.toNat * 2^64 + q = t.bits.toNat + (t.rem.toNat + q*d.toNat)*2^64 at eq
  have result : t.bits.toNat = q := by omega
  change !busy t ∧ t.bits.toNat = _
  constructor
  · simp [busy,← BitVec.toNat_inj]; omega
  · rw [result]; symm
    apply Nat.div_eq_of_lt_le
    · omega
    · rw [Nat.add_mul, Nat.one_mul]; omega

end TsSpec.Micro.Divide
