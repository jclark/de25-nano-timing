import TsSpec.Micro.Clock
import TsSpec.CalPort

/-! Public port. The raw engine and table unit both see the same pre-edge
FIFO head. These inputs include the outputs of both children. -/
namespace TsSpec.Micro.Port
open Registers

structure State where
  reply : BitVec 6
  described : Bool
  histogram : Bool
  flags : BitVec 7

structure Input where
  resetN : Bool
  addr : BitVec 8
  wr : Bool
  data : BitVec 32
  bytes : BitVec 4
  raw : BitVec 32
  idle : BitVec 2
  ch : BitVec 5
  index : BitVec 16
  evt : BitVec 32
  counting : Bool
  measured : Bool
  counts : BitVec 76
  ready : Bool
  accept : Bool
  busy : Bool
  done : Bool
  channel : BitVec 5
  value : BitVec 64
  fraction : BitVec 16
  fault : Bool

def initial (_ : State) := True
def sel (i : Input) (o : Nat) := (i.addr &&& 0xfc) == BitVec.ofNat 8 o
def write (i : Input) (o : Nat) := i.wr && sel i o
def requested (i : Input) := i.data.extractLsb' 0 5
def command (i : Input) :=
  bif write i CAL && i.bytes &&& 3 == 3 then
    i.data.extractLsb' 11 2 ++ i.data.extractLsb' 8 1 else 0
def rawWrite (i : Input) :=
  i.wr && !(i.busy && sel i CLKSEL) && (!sel i CAL || (i.accept && command i == 1))
def rawData (i : Input) :=
  bif i.busy && (sel i ENABLE || sel i FALLING) then i.data &&& ~~~(1#32 <<< i.channel)
  else i.data

def step (s : State) (e : Edges) (i : Input) : State :=
  if e.sys then
    {reply := i.addr.extractLsb' 2 6
     described := i.ch.ult 2
     histogram := i.resetN && (bif i.accept then command i == 1 else s.histogram)
     flags := BitVec.ofBool i.done ++ BitVec.ofBool i.busy ++ i.channel}
  else s

def result (s : State) (i : Input) : BitVec 32 :=
  let addr := s.reply ++ 0#2
  let word := fun (o : Nat) => addr == BitVec.ofNat 8 o
  bif word EVT && i.raw.getLsbD 31 then i.raw.extractLsb' 16 16 ++ i.fraction else
  bif word CAL then 0#21 ++ s.flags.extractLsb' 5 2 ++ 0#4 ++ s.flags.extractLsb' 0 5 else
  bif word CAL_COUNT && !(s.histogram && s.flags.getLsbD 6) then 0 else
  bif word CAL_LO then i.value.extractLsb' 0 32 else
  bif word CAL_HI then i.value.extractLsb' 32 32 else
  bif word CAL_NAME0 then (bif s.described then 0x5f6e6962 else 0) else
  bif word CAL_NAME1 then (bif s.described then 0x746e6563 else 0) else
  bif word CAL_NAME2 then (bif s.described then 0x00737265 else 0) else
  bif word CAL_NAME3 then 0 else i.raw

theorem reserved (i : Input) (busy : i.busy) (edge : sel i ENABLE || sel i FALLING) :
    rawData i &&& (1#32 <<< i.channel) = 0 := by
  simp only [rawData,edge,busy]; bv_decide

end TsSpec.Micro.Port
