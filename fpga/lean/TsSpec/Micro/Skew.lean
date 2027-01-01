import TsSpec.Micro.Clock
import TsSpec.Registers

/-! Optional skew source. The command and calibration share one write port.
Mode 1 varies the divider, 3 holds it fixed. A fault overrides ownership. -/
namespace TsSpec.Micro.Skew

structure State where
  mode : BitVec 2
  reply : BitVec 2

structure Input where
  resetN : Bool
  healthy : Bool
  idle : Bool
  busy : Bool
  write : Bool
  data : BitVec 2

def initial (s : State) := s.mode = 0
def running (s : State) := s.mode.getLsbD 0

def step (s : State) (e : Edges) (i : Input) : State :=
  if e.sys then
    ⟨bif !i.resetN || !i.healthy then 0 else
      bif i.write && i.idle && !i.busy then
        (bif i.data.getLsbD 0 then i.data else 0) else s.mode, s.mode⟩
  else s

theorem fault (s : State) (i : Input) (h : !i.resetN || !i.healthy) :
    (step s sys i).mode = 0 := by simp [step, sys, h]

theorem guard (s : State) (i : Input) (ok : i.resetN && i.healthy)
    (changed : (step s sys i).mode ≠ s.mode) :
    i.write && i.idle && !i.busy := by
  simp only [step,sys,ite_true] at *
  bv_decide

theorem exclude (s : State) (i : Input) (cal : i.write = false)
    (accepted : running s = false) : running (step s sys i) = false := by
  simp only [step,sys,ite_true,running] at *
  bv_decide

def version : BitVec 32 := 3
def info (base : BitVec 32) := base ||| 0x800000

end TsSpec.Micro.Skew
