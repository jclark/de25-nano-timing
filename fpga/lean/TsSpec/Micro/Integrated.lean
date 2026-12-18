import TsSpec.Micro.Refinement

/-! Representation of the flattened ts instance. One disable handshake
serves both channels. The instance has no oscillator, so the unused
calibration run bit disappears in synthesis. -/
namespace TsSpec.Micro.Integrated

abbrev State := System.State

structure Input where
  p : System.Pins
  a : System.Access
  resetN : Bool
  active : Bool

/-- With neither strobe asserted no child sees a command. A write to
the read-only ID has exactly those enables. The read data register
still samples the data selected by the actual address pins. -/
def noop : System.Access := ⟨0, true, 0⟩

theorem noop_address : (⟨0, true, 0⟩ : System.Access).address = 0 := rfl

def command (i : Input) := if i.active then i.a else noop

def shared (s : State) : State :=
  {s with b := {s.b with ping := s.a.ping, outward := s.a.outward,
                          pong := s.a.pong, inward := s.a.inward}}

def initial (s : State) :=
  Fabric.initial s.reg ∧ Ring.initial s.fifo ∧ Snapshot.initial s.snap ∧
  Calibration.initial {s.cal with run := false} ∧ Periodic.initial s.pulse ∧
  Capture.initial s.a ∧ Capture.initial (shared s).b

def step (s : State) (e : Edges) (i : Input) :=
  let t := System.step (shared s) i.p (command i) e i.resetN
  let word := Fabric.data s.reg (System.wires (shared s) i.p i.a)
  {t with reg := {t.reg with result := bif e.sys && !i.active then word else t.reg.result}}

theorem consistent (s : State) (e : Edges) (i : Input) :
    shared (step s e i) = step s e i := by
  cases h : e.fast <;> cases k : e.sys <;> simp [shared, step, System.step, Capture.step, h, k]

/-- The reset edge clears the pointers regardless of their configuration
values. The clock protocol survives bus reset, so for a warm reset
its incoming acknowledgement must correspond to an actual request. -/
theorem reset (s : State) (i : Input) (f : Bool) (low : i.resetN = false)
    (ack : s.reg.received.last ≠ s.reg.done → s.reg.received.last = s.reg.request) :
    let t := step s ⟨f,true⟩ i
    System.valid t ∧ System.ordered t ∧ Ring.level t.fifo = 0 ∧
      t.reg.enable = 0 ∧ t.reg.falling = 0 ∧ !t.cal.busy ∧ !t.pulse.arm ∧ !t.reg.irq := by
  simp only [System.valid, System.ordered, step, System.step, shared, low, Ring.level,
    Ring.step, Fabric.step, Calibration.step, Periodic.step, Snapshot.step, Fabric.resync, ite_true]
  bv_decide

theorem cold_reset (s : State) (i : Input) (f : Bool) (init : initial s)
    (low : i.resetN = false) :
    let t := step s ⟨f,true⟩ i
    System.valid t ∧ System.ordered t := by
  have ack : s.reg.received.last ≠ s.reg.done → s.reg.received.last = s.reg.request := by
    have r := init.1
    unfold Fabric.initial at r
    bv_decide
  have result := reset s i f low ack
  exact ⟨result.1, result.2.1⟩

/-- Refusing a command has the same effect as no control write. A
simultaneous report or loss of lock still takes its normal effect. -/
theorem refused (s : Periodic.State) (i : Periodic.Input) (e : Edges)
    (arm : i.value.getLsbD 0) (en : i.value.getLsbD 1) (cmd : i.value.getLsbD 6 = false)
    (blocked : !Periodic.idle s || !i.locked || i.switching) :
    Periodic.step s e i = Periodic.step s e {i with ctrl := false} := by
  have no : (Periodic.idle s && i.locked && !i.switching) = false := by bv_decide
  simp only [Periodic.step, cmd, arm, en, no, Bool.and_true, Bool.not_true,
    Bool.false_or, Bool.and_false, Bool.false_and]
  rfl

theorem stale_gate (c : Calibration.State) (i : Calibration.Input)
    (busy : c.busy) (openAt : c.age = 16) (stale : c.ackSys.last) :
    let t := Calibration.step c sys i
    !t.busy ∧ !t.done ∧ !t.run ∧ !t.gate ∧ t.mask = 0 := by
  simp [Calibration.step, sys, Calibration.abort, busy, openAt, stale]

/-- Complete observation of an accepted transfer in the flattened instance.
All addresses, data and command guards are covered. -/
theorem implements_bus (s : State) (i : Input) (h : System.History) (f : Bool)
    (ok : System.valid (shared s)) (order : System.ordered (shared s))
    (live : i.resetN) (active : i.active) (ready : System.accepted (shared s) i.a) :
    let b := System.view (shared s) h
    let ref := if i.a.wr then Bus.write System.device b i.a.offset i.a.value
               else Bus.read System.device b i.a.offset (System.response (shared s) h i.a)
    let t := step s ⟨f,true⟩ i
    t.reg.valid = !i.a.wr ∧
      (if i.a.wr then 0 else t.reg.result) = ref.1 ∧
      t.reg.irq = (b.irq && (!b.queue.fifo.isEmpty || (b.pulse.ie && b.pulse.pend))) ∧
      System.view t (System.remember h i.a t.reg.result) =
        (System.background (shared s) i.p f).advance i.a.clear ref.2 :=
  by
    simp only [step, live, command, active, ite_true, Bool.not_true, Bool.and_false, Bool.cond_false]
    exact System.implements_bus (shared s) i.p h i.a f ok order ready

end TsSpec.Micro.Integrated
