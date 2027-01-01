import TsSpec.Micro.Contract
import TsSpec.Micro.Port
import TsSpec.Micro.Centers
import TsSpec.Micro.CalControl
import TsSpec.Micro.Divide
import TsSpec.Micro.Banks

/-! Clocked composition of the public port, raw register engine and
calibration datapath. All children sample the same pre-edge state. -/
namespace TsSpec.Micro.Engine

structure State where
  c : CalControl.State
  d : Centers.State
  b : Banks.State
  v : Divide.State

structure Input where
  resetN : Bool
  idle : Bool
  ready : Bool
  command : BitVec 3
  requested : BitVec 5
  counting : Bool
  measured : Bool
  counts : BitVec 76
  selectCh : Bool
  wrLo : Bool
  wrHi : Bool
  data : BitVec 32
  ch : BitVec 5
  index : BitVec 16
  pop : Bool
  eventCh : BitVec 5
  eventBin : BitVec 2

def data (s : State) (i : Input) : Centers.Input :=
  ⟨i.resetN,i.idle,i.ready,i.command,i.requested,i.counting,i.measured,i.counts,
   i.selectCh,i.wrLo,i.wrHi,i.data,i.ch,i.index,i.pop,i.eventCh,i.eventBin,
   s.c.phase,s.c.auto,CalControl.busy s.c,s.c.done,false,false,false,s.c.channel,
   s.b.active,s.b.custom,s.v.bits,Divide.busy s.v⟩

def control (s : State) (i : Input) : CalControl.Input :=
  ⟨i.resetN,i.ready,i.idle,i.command,i.requested,Centers.complete s.d (data s i),
   i.counting,i.measured,Centers.enough s.d,Centers.valid s.d (data s i),
   Divide.busy s.v,s.d.k == 3⟩

def go (s : State) (i : Input) := CalControl.accept s.c (control s i)
def wires (s : State) (i : Input) : Centers.Input :=
  {data s i with accept := go s i, publish := CalControl.publish s.c (control s i),
                 restore := CalControl.restore s.c (control s i)}

def step (s : State) (i : Input) : State :=
  let w := wires s i
  ⟨CalControl.step s.c sys (control s i), Centers.step s.d sys w,
   Banks.step s.b sys ⟨i.resetN,w.publish,w.restore,s.c.channel⟩,
   Divide.step s.v sys ⟨i.resetN,s.c.phase == 4 || s.c.phase == 7,
     Centers.numerator s.d w,Centers.denominator s.d w⟩⟩

end TsSpec.Micro.Engine

namespace TsSpec.Micro.Public
open Registers
abbrev Input := Integrated.Input

structure State where
  raw : Integrated.State
  port : Port.State
  eng : Engine.State

theorem address (i : Input) (v : Bus.Word) :
    ({i.a with value := v} : System.Access).address = i.a.address := rfl

def initial (s : State) := Integrated.initial s.raw

def pins (s : State) (i : Input) : Port.Input :=
  let r := s.raw
  ⟨i.resetN,i.a.address,i.active && i.a.wr,i.a.value,15,r.reg.result,System.idle r i.p,
   r.reg.ch,r.reg.index,Ring.header r.fifo,r.cal.busy,r.cal.done,r.cal.packed,
   Fabric.lock r.reg && !Fabric.busy r.reg,false,CalControl.busy s.eng.c,s.eng.c.done,
   s.eng.c.channel,Centers.value s.eng.d,Centers.fraction s.eng.d,
   r.reg.lost || Fabric.lostNow r.reg || r.snap.failed⟩

def table (s : State) (i : Input) : Engine.Input :=
  let p := pins s i
  ⟨p.resetN,(p.idle &&& (1#2 <<< Port.requested p)) != 0,p.ready,Port.command p,Port.requested p,
   p.counting,p.measured,p.counts,Port.write p CHSEL,Port.write p CAL_LO,Port.write p CAL_HI,
   p.data,p.ch,p.index,Port.sel p EVT,p.evt.extractLsb' 16 5,p.evt.extractLsb' 0 2⟩

def portIn (s : State) (i : Input) :=
  {pins s i with accept := Engine.go s.eng (table s i)}

def rawIn (s : State) (i : Input) : Integrated.Input :=
  let p := portIn s i
  {i with active := (i.active && !i.a.wr) || Port.rawWrite p,
          a := {i.a with value := Port.rawData p}}

def step (s : State) (e : Edges) (i : Input) : State :=
  ⟨Integrated.step s.raw e (rawIn s i),Port.step s.port e (portIn s i),
   if e.sys then Engine.step s.eng (table s i) else s.eng⟩

def result (s : State) (i : Input) := Port.result s.port (pins s i)

end TsSpec.Micro.Public
