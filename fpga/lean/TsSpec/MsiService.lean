import TsSpec.Session
import TsSpec.Micro.Msi

namespace TsSpec.Driver.MsiService
open Micro Micro.Msi

/-- An arbitrary number of clocks while software drains the FIFO.
Each pair supplies the IRQ level and the endpoint acknowledgement.
The attachment serialises writes under the IRQ lock. -/
def drain (s : State) (xs : List (Bool × Bool)) :=
  xs.foldl (fun a x => step a sys ⟨false,false,false,x.1,x.2⟩) s

theorem masked (busy : Bool) (xs : List (Bool × Bool)) :
    drain ⟨false,busy,false⟩ xs = ⟨false,busy && !xs.any Prod.snd,false⟩ := by
  induction xs generalizing busy with
  | nil => simp [drain]
  | cons x xs ih =>
    change drain (step ⟨false,busy,false⟩ sys ⟨false,false,false,x.1,x.2⟩) xs = _
    simp [step, sys, send, ih, Bool.and_assoc]

theorem order (ready bad : Bool) :
    irqActions true ready bad =
      (bif ready && !bad then [.mask,.service,.rearm] else [.mask,.service]) := by
  cases ready <;> cases bad <;> rfl

/-- Observe the mask write, then the clocks of service, then the
optional rearm write. With no rearm the last clock is idle. The IRQ
level and ACK may change even on the two boundary clocks. -/
def service (s : State) (xs : List (Bool × Bool)) (first last : Bool × Bool)
    (actions : List IRQAction) :=
  let maskedState := step s sys ⟨false,decide (.mask ∈ actions),false,first.1,first.2⟩
  step (drain maskedState xs) sys ⟨false,decide (.rearm ∈ actions),true,last.1,last.2⟩

theorem result (s : State) (xs : List (Bool × Bool)) (first last : Bool × Bool)
    (ready bad : Bool) :
    service s xs first last (irqActions true ready bad) =
      ⟨ready && !bad, s.busy && !first.2 && !xs.any Prod.snd && !last.2,false⟩ := by
  rw [order]
  cases ready <;> cases bad <;>
    simp [service, write, masked] <;> simp [step, sys, send]

/-- A pending level causes a new request after the last of service and
acknowledgement, precisely when the post-service session allows rearm.
If still busy, allow arbitrary IRQ changes up to the eventual ACK. -/
theorem pending {d period p b} (session : Session d period p b)
    (s : State) (xs : List (Bool × Bool)) (first last : Bool × Bool)
    (levels : List Bool) (atAck : Bool) :
    let t := service s xs first last (irqActions true b.ram.ready b.ram.bad)
    let available := bif t.busy then
        step (wait t levels) sys ⟨false,false,false,atAck,true⟩ else t
    (step available sys ⟨false,false,false,true,false⟩).req = true ↔
      Lifetime.Stage.ready.level ≤ b.life.stage.level ∧
      b.life.halted = false ∧ b.ram.bad = false := by
  have gate := session.rearm true
  simp only [eq_self, true_and] at gate
  rw [← gate]
  simp only [result]
  cases (s.busy && !first.2 && !xs.any Prod.snd && !last.2) <;>
    cases b.ram.ready <;> cases b.ram.bad <;>
    simp [irqActions, held, step, sys, send]

end TsSpec.Driver.MsiService
