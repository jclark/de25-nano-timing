import TsSpec.Setup
import TsSpec.SkewDriver

namespace TsSpec.Driver.Measurement
open Bus Registers

/-- With no external clock choices the divider belongs to the input.
The slow calibration source needs every rising edge. -/
def mask (d : Device) (s : State) : Word :=
  if d.refs = 0 then (read d s DIVMASK).1 else 0

/-- After generic name validation, check the extra attribute only on
channels that expose it. -/
def distinctName (m : Word) (ch : Nat) (name : String) :=
  !m.getLsbD ch || name != "prescaler"

theorem reserved (m : Word) (ch : Nat) :
    distinctName m ch "prescaler" = !m.getLsbD ch := by simp [distinctName]

def allowed (m : Word) (ch : Nat) (on falling : Bool) :=
  !(on && falling && m.getLsbD ch)

def reload : Nat → Option Nat
  | 1 => some 0
  | 10000 => Setup.divisor 10000000 1000
  | 10000000 => Setup.divisor 10000000 1
  | _ => none

theorem risingOnly (d : Device) (s : State) (k : Nat) (localClock : d.refs = 0)
    (cap : (read d s DIVMASK).1.getLsbD k) :
    allowed (mask d s) k true true = false ∧ allowed (mask d s) k true false = true ∧
    allowed (mask d s) k false true = true := by simp [mask, allowed, localClock]; exact cap

theorem ratios (n r : Nat) (ok : reload n = some r) :
    r + 1 = n ∧ r < 2^24 := by
  unfold reload at ok
  split at ok <;> simp [Setup.divisor] at ok <;> omega

/-- The indexed access holds the calibration mutex and the enable lock.
Reservation and busy refer to the selected channel. -/
structure View where
  ready : Bool
  healthy : Bool
  enabled : Bool
  reserved : Bool
  busy : Bool
  idle : Bool
  finalHealth : Bool
  actual : Word

def store (v : View) (r : Nat) : Option Word × Skew.Result :=
  if !v.ready || !v.healthy then (none, .io)
  else if v.enabled || v.reserved || v.busy then (none, .busy)
  else if !v.idle then (none, .timeout)
  else (some (BitVec.ofNat 32 r), if v.finalHealth && v.actual.toNat == r then .success else .io)

theorem success (v : View) (r : Nat) (ok : (store v r).2 = .success) :
    v.ready ∧ v.healthy ∧ !v.enabled ∧ !v.reserved ∧ !v.busy ∧ v.idle ∧
    (store v r).1 = some (BitVec.ofNat 32 r) ∧ v.finalHealth ∧ v.actual.toNat = r := by
  unfold store at *
  split <;> simp_all
  split <;> simp_all
  split <;> simp_all

theorem period (d : Device) (s : State) (n r : Nat) (ok : reload n = some r)
    (idle : (read d s IDLE).1.getLsbD s.ch) (cap : (mask d s).getLsbD s.ch)
    (phase : s.remaining s.ch = 0) :
    let a := (write d s DIV (BitVec.ofNat 32 r)).2
    (read d a DIV).1.toNat + 1 = n ∧ (matching a s.ch).1 ∧
    skips (matching a s.ch).2 s.ch (n-1) ∧
    ∀ j, j ≠ s.ch → a.div j = s.div j ∧ (matching a s.ch).2.remaining j = s.remaining j := by
  unfold mask at cap
  split at cap
  · have h := program_divider d s (BitVec.ofNat 32 r) idle cap phase
    obtain ⟨eq, bound⟩ := ratios n r ok
    have small : ((BitVec.ofNat 32 r).extractLsb' 0 24).toNat = r := by simp; omega
    dsimp only at h ⊢
    refine ⟨?_, h.2.1, ?_, ?_⟩
    · rw [h.1]; simp; omega
    · rw [small] at h
      simpa [← eq] using h.2.2
    · intro j ne
      let w := BitVec.ofNat 32 r
      have wr : (write d s DIV w).2 =
          (if (s.idle d).getLsbD s.ch && d.divMask.getLsbD s.ch then
             {s with div := fun k => if k = s.ch then w.extractLsb' 0 24 else s.div k}
           else s) := rfl
      rw [wr]
      split <;> simp [matching, ne]
  · simp at cap

end TsSpec.Driver.Measurement
