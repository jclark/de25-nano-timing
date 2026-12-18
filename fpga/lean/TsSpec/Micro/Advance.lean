import TsSpec.Micro.Read
import TsSpec.Background

namespace TsSpec.Micro.System

def offer (s : State) : Ring.Input :=
  ⟨true, false, Fabric.busy s.reg, Fabric.resync s.reg, false,
    pair s.a.wireReq.last s.b.wireReq.last, pair s.a.edge s.b.edge,
    Capture.delta s.a ++ Capture.delta s.b, s.a.data ++ s.b.data⟩

def arriving (s : State) : Option Event.Event :=
  let i := offer s
  if Ring.put s.fifo i then some (Ring.decode (Ring.incoming i (Ring.winner s.fifo i))) else none

def ending (s : State) := s.cal.busy && (!Fabric.lock s.reg || Fabric.busy s.reg ||
    (s.cal.age == 16 && s.cal.ackSys.last) || (s.cal.age == 65552 && !s.cal.ackSys.last) || s.cal.age == 65576)

def success (s : State) := s.cal.busy && Fabric.lock s.reg && !Fabric.busy s.reg &&
    s.cal.age == 65576 && !s.cal.ackSys.last

def background (s : State) (p : Pins) (fastEdge : Bool) : Bus.Background :=
  let left := Capture.step s.a ⟨fastEdge,true⟩ (captureIn s p 0)
  let right := Capture.step s.b ⟨fastEdge,true⟩ (captureIn s p 1)
  let r := s.reg
  { increments := fun k => if k < 2 then
      (if k = 0 then Capture.delta s.a else Capture.delta s.b).zeroExtend 8 +
        (bif Fabric.resync r && (Ring.pending s.fifo (offer s)).getLsbD k then 1 else 0)
      else 0
    unreliable := 0
    arrival := arriving s
    idle := (pair left.idle right.idle).zeroExtend 32
    remaining := fun k => if k = 0 then left.remaining.toNat else if k = 1 then right.remaining.toNat else 0
    notice := Periodic.reported s.pulse, enabled := s.pulse.enable
    ready := Fabric.lock r && !Fabric.busy r
    returning := s.pulse.arm || (s.pulse.request && !s.pulse.back.last) || s.pulse.back.first
    level := s.pulse.level.first
    calEnd := ending s
    counts := if success s then some (fun k => (s.cal.live k).zeroExtend 32) else none
    locked := r.locked.getLsbD 0, measured := r.health.first.getLsbD 1
    fault := Fabric.lostNow r
    newLoss := (Fabric.lock r && !r.locked.getLsbD 0) ||
      (r.health.first.getLsbD 0 && !r.health.last.getLsbD 0)
    restore := r.restore && r.request == r.seen, restoring := r.restore
    publish := Fabric.resync r, active := r.current.last, failed := r.failure.last }

abbrev expected (s : State) (p : Pins) (h : History) (a : Access) (f : Bool) :=
  (background s p f).advance a.clear (effects (view s h) (response s h a) a)

end TsSpec.Micro.System
