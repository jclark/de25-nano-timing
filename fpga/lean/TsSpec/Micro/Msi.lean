import TsSpec.Micro.Clock

namespace TsSpec.Micro.Msi

structure State where
  armed : Bool
  busy : Bool
  req : Bool

structure Input where
  reset : Bool
  wr : Bool
  arm : Bool
  irq : Bool
  ack : Bool

def initial (_ : State) : Prop := True

def send (s : State) (i : Input) := !i.wr && s.armed && !s.busy && i.irq

def step (s : State) (e : Edges) (i : Input) : State :=
  if e.sys then
    if i.reset then ⟨false,false,false⟩ else
    ⟨bif i.wr then i.arm else s.armed && !send s i,
     send s i || (s.busy && !i.ack), send s i⟩
  else s

theorem consumes (s : State) (i : Input) (sent : (step s sys i).req) :
    s.armed ∧ !s.busy ∧ i.irq ∧ !i.wr ∧ !(step s sys i).armed ∧ (step s sys i).busy := by
  simp only [step, sys, ite_true, send] at *
  bv_decide

theorem disarmed (s : State) (i : Input) (off : !s.armed) (noArm : !(i.wr && i.arm)) :
    !(step s sys i).armed ∧ !(step s sys i).req := by
  simp only [step, sys, ite_true, send] at *
  bv_decide

/-- Waiting for an acknowledgement preserves the software arm. -/
theorem waiting (s : State) (i : Input) (live : !i.reset && !i.wr && s.busy) :
    (step s sys i).armed = s.armed ∧ (step s sys i).busy = !i.ack := by
  simp only [step, sys, ite_true, send] at *
  bv_decide

theorem progress (s : State) (i : Input) (live : !i.reset && !i.wr && i.irq)
    (ready : s.armed && !s.busy) : (step s sys i).req := by
  simp only [step, sys, ite_true, send] at *
  bv_decide

/-- A write wins over the pending interrupt. It cannot cancel a message
already in flight. The acknowledgement may arrive on the write edge. -/
theorem write (s : State) (value irq ack : Bool) :
    step s sys ⟨false,true,value,irq,ack⟩ = ⟨value,s.busy && !ack,false⟩ := by
  simp [step, sys, send]

/-- Any number of intervening IRQ level changes while waiting for ACK. -/
def wait (s : State) (levels : List Bool) : State :=
  levels.foldl (fun a irq => step a sys ⟨false,false,false,irq,false⟩) s

theorem held (value : Bool) (levels : List Bool) :
    wait ⟨value,true,false⟩ levels = ⟨value,true,false⟩ := by
  induction levels with
  | nil => rfl
  | cons irq rest ih =>
    simpa [wait, step, sys, send] using ih

/-- An early rearm survives until ACK, even if the level changes. A mask
stays in force through the same sequence. -/
theorem after_ack (s : State) (busy : s.busy) (value irq atAck : Bool)
    (levels : List Bool) :
    let written := step s sys ⟨false,true,value,irq,false⟩
    let ready := step (wait written levels) sys ⟨false,false,false,atAck,true⟩
    ready = ⟨value,false,false⟩ ∧
      (step ready sys ⟨false,false,false,true,false⟩).req = value := by
  simp [write, busy, held]
  cases value <;> exact ⟨rfl, rfl⟩

end TsSpec.Micro.Msi
