import TsSpec.Micro.Skew
import TsSpec.Micro.Snapshot

/-! Serialized sysfs operation, under the same lock as channel enables.
A command can outlive its caller, so check hardware busy as well as RAM. -/
namespace TsSpec.Driver.Skew
open TsSpec.Micro

structure View where
  ready : Bool
  healthy : Bool
  enabled : Bool
  reserved : Bool
  busy : Bool
  idle : Bool
  readback : BitVec 2
  finalHealth : Bool

inductive Result where
  | io | busy | timeout | success
  deriving DecidableEq

def store (v : View) (mode : BitVec 2) : Option (BitVec 2) × Result :=
  if !v.ready || !v.healthy then (none, .io)
  else if v.enabled || v.reserved || v.busy then (none, .busy)
  else if !v.idle then (none, .timeout)
  else (some mode, if v.finalHealth && v.readback == mode then .success else .io)

theorem authorized (v : View) (m : BitVec 2) (w : (store v m).1 = some m) :
    v.ready ∧ v.healthy ∧ !v.enabled ∧ !v.reserved ∧ !v.busy ∧ v.idle := by
  simp [store] at w
  split at w <;> simp_all
  split at w <;> simp_all
  split at w <;> simp_all

theorem landed (v : View) (m : BitVec 2) (h : (store v m).2 = .success) :
    (store v m).1 = some m ∧ v.readback = m ∧ v.finalHealth := by
  unfold store at *
  split <;> simp_all
  split <;> simp_all
  split <;> simp_all

theorem blocked (v : View) (m : BitVec 2) (h : v.busy || v.reserved || v.enabled) :
    (store v m).1 = none := by
  unfold store
  have b : (v.enabled || v.reserved || v.busy) = true := by simp only [Bool.or_eq_true] at *; grind
  split <;> simp_all

theorem applied (v : View) (m : BitVec 2) (s : Micro.Skew.State)
    (w : (store v m).1 = some m) (valid : m = 0 ∨ m.getLsbD 0) :
    (Micro.Skew.step s sys ⟨true,v.healthy,v.idle,v.busy,true,m⟩).mode = m := by
  obtain ⟨_,good,_,_,free,idle⟩ := authorized v m w
  cases valid with
  | inl h => subst m; simp [Micro.Skew.step,sys,good,free,idle]
  | inr h => simp only [Micro.Skew.step,sys,ite_true,good,free,idle,h]; simp_all

/-- Forced release after disabling both edges. On IDLE timeout request a
snapshot, then retry the idle-guarded write only if the source is still on. -/
inductive Release where
  | finished | snapshot | disable
  deriving DecidableEq

def release (running timedOut sampled : Bool) : Release :=
  if !running then .finished
  else if timedOut && !sampled then .snapshot else .disable

theorem stopped (s : Snapshot.State) (i : Snapshot.Input) (mode : Micro.Skew.State)
    (ctrl : Micro.Skew.Input) (read : i.read) (run : i.resetN) (clear : !i.clear)
    (expired : Snapshot.expired s) :
    release true true false = .snapshot ∧
    let failed := (Snapshot.step s sys i).failed
    let next := Micro.Skew.step mode sys {ctrl with healthy := ctrl.healthy && !failed}
    next.mode = 0 ∧ release (Micro.Skew.running next) true true = .finished := by
  simp [Snapshot.step, sys, read, run, show i.clear = false by simpa using clear,
    expired, Micro.Skew.step, Micro.Skew.running, release]

end TsSpec.Driver.Skew
