import TsSpec.Micro.Clock

/-! Publication on clk_s. The active pointer toggles only after the
last inactive entry has been written. Reset selects the constant ROM. -/
namespace TsSpec.Micro.Banks

structure State where
  active : BitVec 2
  custom : BitVec 2

structure Input where
  resetN : Bool
  publish : Bool
  restore : Bool
  channel : BitVec 5

def initial (_ : State) := True
def mask (i : Input) := 1#2 <<< i.channel
def step (s : State) (e : Edges) (i : Input) : State :=
  if e.sys then
    {active := bif !i.resetN then 0 else bif i.publish then s.active ^^^ mask i else s.active
     custom := bif !i.resetN then 0 else bif i.restore then s.custom &&& ~~~mask i else
       bif i.publish then s.custom ||| mask i else s.custom}
  else s

theorem isolated (s : State) (i : Input) (run : i.resetN) :
    let t := step s sys i
    (t.active ^^^ s.active) &&& ~~~mask i = 0 ∧
      (t.custom ^^^ s.custom) &&& ~~~mask i = 0 := by
  simp only [step,sys,mask,run,ite_true]; bv_decide

end TsSpec.Micro.Banks
