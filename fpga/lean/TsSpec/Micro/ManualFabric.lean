import TsSpec.Micro.Fabric

namespace TsSpec.Micro.ManualFabric
open Registers

abbrev State := Fabric.State
abbrev Input := Fabric.Input
def initial := Fabric.initial
def lock := Fabric.lock
def busy := Fabric.busy
def lostNow := Fabric.lostNow
def control := Fabric.control
def clear := Fabric.clear
def addr := Fabric.addr
def write := Fabric.write
def resync := Fabric.resync
def mask := Fabric.mask

/-- Turning off the source changes discovery and makes histogram reads
zero. The counter, automatic command responder and other children have
the same clock and reset connections. The START input is tied low. -/
def step (s : State) (e : Edges) (i : Input) :=
  let t := Fabric.step s e i
  let value :=
    bif addr i INFO then 0x340102 else
    bif addr i CHINFO then (bif s.ch.ult 2 then 4 else 0) else
    bif addr i CAL_COUNT then 0 else t.result
  {t with result := bif e.sys then value else t.result}

theorem no_counts (s : State) (i : Input) (a : i.addr = 0xa0) :
    (step s sys i).result = 0 := by
  simp [step, sys, addr, Fabric.addr, a, INFO, CHINFO, CAL_COUNT]

end TsSpec.Micro.ManualFabric
