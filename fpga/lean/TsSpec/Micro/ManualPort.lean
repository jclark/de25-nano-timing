import TsSpec.Micro.Port
import TsSpec.Micro.Array

namespace TsSpec.Micro.ManualPort
open Registers

def dock (skew : Bool) : Bus.Device where
  channels := if skew then 9 else 8
  logDepth := 6
  bins := fun _ => 14
  freq := 100000000
  calibrates := fun _ => false
  internal := if skew then 256 else 0
  version := if skew then 3 else 2
  skewSource := skew
  channelsOK := by cases skew <;> decide
  depthOK := by decide
  freqOK := by decide
  binsOK := by intros; decide

theorem dimensions (skew : Bool) (k : Nat) (valid : k < (dock skew).channels) :
    (dock skew).depth = 64 ∧ (dock skew).channels + 2 = (if skew then 11 else 10) ∧
    (dock skew).info = (if skew then 0xb00609 else 0x300608) ∧
    (dock skew).chinfo k = 14 := by
  rw [Bus.Device.chinfo, ite_eq_left valid]
  cases skew <;> refine ⟨by decide, by decide, by decide, ?_⟩ <;>
    change 0#15 ++ BitVec.ofBool false ++ BitVec.ofNat 16 14 = 14
  all_goals decide

abbrev State := Port.State
abbrev Input := Port.Input
def initial (_ : State) := True
def requested := Port.requested
def sel := Port.sel
def write := Port.write
def rawData := Port.rawData
def result := Port.result
def command (i : Input) := bif i.data.getLsbD 8 then 0 else Port.command i
def rawWrite (i : Input) :=
  i.wr && !(i.busy && sel i CLKSEL) && !sel i CAL
def step (s : State) (e : Edges) (i : Input) :=
  Port.step s e {i with wr := i.wr && !i.data.getLsbD 8}

theorem manual (i : Input) :
    command i ≠ 1 ∧ (sel i CAL → rawWrite i = false) ∧
    (Port.command i = 2 ∨ Port.command i = 4 → command i = Port.command i) := by
  simp only [command, rawWrite, Port.command, Port.write, sel]
  bv_decide

end TsSpec.Micro.ManualPort
