import TsSpec.Micro.Clock

/-! Sequencer for the histogram, two uses of the divider, and atomic
publication. The two passes share the same index. -/
namespace TsSpec.Micro.CalControl
structure State where
  phase : BitVec 4
  auto : Bool
  done : Bool
  channel : BitVec 5

structure Input where
  resetN : Bool
  ready : Bool
  idle : Bool
  command : BitVec 3 -- replace, default, start
  channel : BitVec 5
  complete : Bool
  counting : Bool
  measured : Bool
  enough : Bool
  valid : Bool
  dividing : Bool
  last : Bool

def initial (_ : State) := True
def busy (s : State) := s.phase != 0
def accept (s : State) (i : Input) :=
  !busy s && i.idle && i.ready && (i.command == 1 || i.command == 2 || i.command == 4)
def publish (s : State) (i : Input) := i.ready && s.phase == 9 && i.last
def restore (s : State) (i : Input) := i.ready && s.phase == 10
def advance (s : State) (i : Input) :=
  bif s.phase == 0 then
    bif !accept s i then 0 else bif i.command == 1 then 1 else
    bif i.command == 2 then 10 else bif i.complete then 3 else 0
  else bif !i.ready then 0
  else bif s.phase == 1 then (bif i.counting then 1 else bif i.measured then 2 else 0)
  else bif s.phase == 2 then (bif i.last then 3 else 2)
  else bif s.phase == 3 then (bif !s.auto then 6 else bif i.enough then 4 else 0)
  else bif s.phase == 4 then 5
  else bif s.phase == 5 then (bif i.dividing then 5 else 6)
  else bif s.phase == 6 then (bif i.valid then 7 else 0)
  else bif s.phase == 7 then 8
  else bif s.phase == 8 then (bif i.dividing then 8 else 9)
  else bif s.phase == 9 && !i.last then 3 else (0 : BitVec 4)

def step (s : State) (e : Edges) (i : Input) : State :=
  if e.sys then
    { phase := bif i.resetN then advance s i else 0
      auto := bif accept s i then i.command == 1 else s.auto
      done := i.resetN && (publish s i || restore s i || (s.done && !busy s && !accept s i))
      channel := bif !i.resetN then 0 else bif accept s i then i.channel else s.channel }
  else s

theorem abort (s : State) (i : Input) (active : busy s) (lost : !i.ready) :
    let t := step s sys i
    !busy t && !t.done && !publish s i && !restore s i := by
  simp only [step,sys,advance,busy,publish,restore,accept] at *
  bv_decide
end TsSpec.Micro.CalControl
