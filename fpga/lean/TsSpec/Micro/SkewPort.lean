import TsSpec.Micro.Port
import TsSpec.Micro.Skew

/-! The optional source at the public register boundary. Child outputs are
arbitrary, including the mode sampled for the previous bus transaction. -/
namespace TsSpec.Micro.SkewPort
open Registers

abbrev State := Port.State
def initial (_ : State) := True

structure Input extends base : Port.Input where
  mode : BitVec 2
  readback : BitVec 2

def requested (i : Input) := Port.requested i.base
def sel (i : Input) := Port.sel i.base
def write (i : Input) := Port.write i.base
def rawData (i : Input) := Port.rawData i.base
def active (i : Input) := i.mode.getLsbD 0
def command (i : Input) := bif active i then 0 else Port.command i.base
def rawWrite (i : Input) :=
  i.wr && !((i.busy || active i) && sel i CLKSEL) && (!sel i CAL || (i.accept && command i == 1))

def step (s : State) (e : Edges) (i : Input) :=
  Port.step s e { i.base with wr := i.wr && !active i }

def result (s : State) (i : Input) : BitVec 32 :=
  let addr := s.reply ++ 0#2
  bif addr == BitVec.ofNat 8 INFO then Skew.info i.raw else
  bif addr == BitVec.ofNat 8 VERSION then Skew.version else
  bif addr == BitVec.ofNat 8 SKEW then i.readback.zeroExtend 32 else Port.result s i.base

theorem exclusive (i : Input) (on_ : active i) :
    command i = 0 ∧ (sel i CLKSEL → rawWrite i = false) := by
  simp [command, rawWrite, on_]
  grind

end TsSpec.Micro.SkewPort
