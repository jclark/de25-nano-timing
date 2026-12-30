import TsSpec.Micro.Clock
import TsSpec.ClockBus

/-! Register block and interconnect. Two inputs, two FIFO entries, four
references and both dividers. Child outputs are arbitrary, so a register
check does not depend on the sampler or the behaviour of the PLL. -/
namespace TsSpec.Micro.Fabric
open TsSpec.Registers

structure State where
  counter : BitVec 64
  locked : BitVec 2
  received : Sync Bool
  done : Bool
  seen : Bool
  current : Sync (BitVec 3)
  failure : Sync Bool
  present : Sync (BitVec 7)
  health : Sync (BitVec 2)
  active : BitVec 3
  failed : Bool
  selection : BitVec 3
  request : Bool
  restore : Bool
  resetSeen : Bool
  lost : Bool
  wasLocked : Bool
  wasLost : Bool
  ch : BitVec 5
  index : BitVec 16
  enable : BitVec 2
  falling : BitVec 2
  dividers : BitVec 48
  irqEnable : Bool
  irq : Bool
  valid : Bool
  result : BitVec 32

def initial (s : State) : Prop :=
  s.counter = 0 ∧ s.received.first = false ∧ s.received.last = false ∧
  s.done = false ∧ s.seen = false ∧ s.current.first = 0 ∧ s.current.last = 0 ∧
  s.failure.first = false ∧ s.failure.last = false ∧ s.present.first = 0 ∧
  s.present.last = 0 ∧ s.health.first = 0 ∧ s.health.last = 0 ∧ s.active = 0 ∧
  s.failed = false ∧ s.selection = 0 ∧ s.request = false ∧ s.restore = false ∧
  s.resetSeen = true ∧ s.lost = false ∧ s.wasLocked = false ∧ s.wasLost = false ∧
  s.enable = 0 ∧ s.falling = 0 ∧ s.dividers = 0

structure Input where
  resetN : Bool
  addr : BitVec 8
  rd : Bool
  wr : Bool
  value : BitVec 32
  bytes : BitVec 4
  pll : Bool
  done : Bool
  current : BitVec 3
  failure : Bool
  lost : Bool
  present : BitVec 7
  measured : Bool
  pins : BitVec 2
  calIn : Bool
  hit : BitVec 2
  fall : BitVec 2
  ticks : BitVec 128
  bins : BitVec 4
  -- Child outputs. Unpacked arrays have element zero at the top.
  idle : BitVec 2
  edge : BitVec 2
  miss : BitVec 8
  req : BitVec 2
  payload : BitVec 132
  ack : BitVec 2
  empty : Bool
  level : BitVec 2
  evt : BitVec 32
  latch : BitVec 64
  missed : BitVec 16
  stall : Bool
  nowBad : Bool
  nowLo : BitVec 32
  nowHi : BitVec 32
  status : BitVec 32
  pend : Bool
  output : Bool
  target : BitVec 64
  width : BitVec 64
  calBusy : Bool
  calDone : Bool
  calChannel : BitVec 5
  counts : BitVec 76
  mask : BitVec 2
  mux : BitVec 2
  calRun : Bool

/-- The external calibration source replaces only the selected inputs. -/
def sampleData (pins mux : BitVec 2) (calIn : Bool) :=
  (pins &&& ~~~mux) ||| (bif calIn then mux else 0)

theorem sampleData_channels (pins mux : BitVec 2) (calIn : Bool) :
    sampleData pins mux calIn &&& ~~~mux = pins &&& ~~~mux ∧
    sampleData pins mux calIn &&& mux = (bif calIn then mux else 0) := by
  unfold sampleData
  bv_decide

def addr (i : Input) (offset : Nat) := (i.addr &&& 0xfc) == BitVec.ofNat 8 offset
def write (i : Input) (offset : Nat) := i.wr && addr i offset
def control (i : Input) (offset : Nat) := write i offset && i.bytes.getLsbD 0
def clear (i : Input) := control i CLEAR && i.value.getLsbD 0
def busy (s : State) := s.restore || s.request != s.seen
def resync (s : State) := s.done != s.seen
def lock (s : State) := s.locked.getLsbD 1
def lostNow (s : State) :=
  !busy s && ((s.wasLocked && !lock s) || (s.health.last.getLsbD 0 && !s.wasLost))

def mask (i : Input) :=
  let byte := fun k => bif i.bytes.getLsbD k then 255#8 else 0#8
  byte 3 ++ byte 2 ++ byte 1 ++ byte 0

def status (s : State) (i : Input) :=
  0#14 ++ i.level ++ 0#6 ++ BitVec.ofBool s.resetSeen ++ s.health.last.extractLsb' 1 1 ++
  BitVec.ofBool i.nowBad ++ s.active ++ BitVec.ofBool (s.lost || lostNow s) ++
  BitVec.ofBool s.failed ++ BitVec.ofBool (busy s) ++ BitVec.ofBool (lock s)

def calCount (s : State) (i : Input) : BitVec 32 :=
  let value := bif s.index == 0 then i.counts.extractLsb' 57 19 else
    bif s.index == 1 then i.counts.extractLsb' 38 19 else
    bif s.index == 2 then i.counts.extractLsb' 19 19 else i.counts.extractLsb' 0 19
  bif i.calDone && s.index.ult 4 then value.zeroExtend 32 else 0

def divisor (s : State) := bif s.ch == 0 then s.dividers.extractLsb' 24 24 else
  bif s.ch == 1 then s.dividers.extractLsb' 0 24 else 0

def data (s : State) (i : Input) : BitVec 32 :=
  bif addr i ID then 0x4d435431 else
  bif addr i INFO then 0x740102 else
  bif addr i FREQ then 400000000 else
  bif addr i STATUS then status s i else
  bif addr i CTRL then (BitVec.ofBool s.irqEnable).zeroExtend 32 else
  bif addr i ENABLE then s.enable.zeroExtend 32 else
  bif addr i FALLING then s.falling.zeroExtend 32 else
  bif addr i NOW_LO then i.nowLo else bif addr i NOW_HI then i.nowHi else
  bif addr i EVT then i.evt else
  bif addr i EVT_LO then i.latch.extractLsb' 0 32 else
  bif addr i EVT_HI then i.latch.extractLsb' 32 32 else
  bif addr i CLKSEL then s.selection.zeroExtend 32 else
  bif addr i REFOK then (s.present.last.extractLsb' 0 4).zeroExtend 32 else
  bif addr i MISSED then 0#16 ++ i.missed.extractLsb' 0 8 ++ i.missed.extractLsb' 8 8 else
  bif addr i REFFREQ then 10000000 else bif addr i DIVMASK then 3 else
  bif addr i PEROUT then i.status else
  bif addr i TARGET_LO then i.target.extractLsb' 0 32 else
  bif addr i TARGET_HI then i.target.extractLsb' 32 32 else
  bif addr i WIDTH_LO then i.width.extractLsb' 0 32 else
  bif addr i WIDTH_HI then i.width.extractLsb' 32 32 else
  bif addr i VERSION then 2 else bif addr i IDLE then i.idle.zeroExtend 32 else
  bif addr i CHSEL then s.ch.zeroExtend 32 else
  bif addr i CHINFO && s.ch.ult 2 then 0x10004 else
  bif addr i DIV then (divisor s).zeroExtend 32 else
  bif addr i CAL then 0#21 ++ BitVec.ofBool i.calDone ++ BitVec.ofBool i.calBusy ++ 0#4 ++ i.calChannel else
  bif addr i CALBIN then s.index.zeroExtend 32 else
  bif addr i CAL_COUNT then calCount s i else 0

def merge {n : Nat} (i : Input) (old : BitVec n) :=
  (old &&& ~~~(mask i).setWidth n) ||| ((i.value &&& mask i).setWidth n)

def setDiv (s : State) (i : Input) (j : Nat) :=
  let old := s.dividers.extractLsb' (24*(1-j)) 24
  bif !i.resetN then 0 else bif write i DIV && i.idle.getLsbD j && s.ch == BitVec.ofNat 5 j
    then merge i old else old

def step (s : State) (e : Edges) (i : Input) : State :=
  let sel := i.value.extractLsb' 0 3
  let restore := s.restore && s.request == s.seen
  let switch := control i CLKSEL && !busy s && !i.calBusy && !i.status.getLsbD 1 &&
    s.enable == 0 && s.falling == 0 && (!lock s || i.idle == 3) && sel.ule 4
  let a := {s with counter := bif e.fast then s.counter + 1 else s.counter}
  if e.sys then
    {a with
      locked := s.locked.extractLsb' 0 1 ++ BitVec.ofBool i.pll
      received := s.received.push i.done
      done := s.received.last
      seen := s.done
      current := s.current.push i.current
      failure := s.failure.push i.failure
      present := s.present.push i.present
      health := s.health.push (BitVec.ofBool i.measured ++ BitVec.ofBool i.lost)
      active := bif resync s then s.current.last else s.active
      failed := bif resync s then s.failure.last else s.failed
      selection := bif !i.resetN then s.selection else bif restore then 0 else
        bif switch then sel else s.selection
      request := s.request ^^ (i.resetN && (restore || switch))
      restore := bif i.resetN then s.restore && !restore else
        s.request != s.seen || s.selection != 0 || s.failed || s.active != 0
      wasLocked := lock s
      wasLost := s.health.last.getLsbD 0
      resetSeen := !i.resetN || (s.resetSeen && !clear i)
      lost := i.resetN && (lostNow s || (s.lost && !clear i))
      ch := bif !i.resetN then 0 else bif control i CHSEL then i.value.extractLsb' 0 5 else s.ch
      index := bif !i.resetN then 0 else bif write i CALBIN then merge i s.index else s.index
      enable := bif !i.resetN then 0 else bif write i ENABLE then merge i s.enable &&& ~~~i.mask else s.enable
      falling := bif !i.resetN then 0 else bif write i FALLING then merge i s.falling &&& ~~~i.mask else s.falling
      dividers := setDiv s i 0 ++ setDiv s i 1
      irqEnable := i.resetN && (bif control i CTRL then i.value.getLsbD 0 else s.irqEnable)
      irq := i.resetN && s.irqEnable && (!i.empty || i.pend)
      valid := i.resetN && i.rd && !i.stall
      result := data s i}
  else a

theorem response (s : State) (i : Input) (run : i.resetN) (rd : i.rd) (ok : !i.stall) :
    let a := step s sys i
    a.valid = true ∧ a.result = data s i := by
  simp [step, sys, run, rd, ok]

theorem evt (s : State) (i : Input) (h : i.addr = 0x28) :
    (step s sys i).result = i.evt := by
  simp [step, sys, data, addr, h]
  rfl

/-- Clock result publication is one system edge after the synchronised
done toggle. The lock bit follows its own synchroniser. -/
theorem publication (s : State) (i : Input) (b : Bus.State) (outcome : Bus.SwitchResult)
    (run : i.resetN) (ordinary : s.restore = false) (switching : b.switching)
    (fresh : resync s) (matchReq : s.request = s.done)
    (ref : s.current.last = (Bus.complete b outcome).active)
    (fail : s.failure.last = (Bus.complete b outcome).failed) :
    let a := step s sys i
    let r := Bus.complete b outcome
    busy a = r.switching ∧ a.active = r.active ∧ a.failed = r.failed := by
  have wait : busy s = true := by simp [busy, matchReq, show s.done ≠ s.seen by simpa [resync] using fresh]
  have finished : (Bus.complete b outcome).switching = false := by
    cases outcome <;> simp [Bus.complete, switching]
  simp only [step, sys, fresh, run, ordinary, ref, fail, finished, wait, matchReq, ite_true]
  simp [busy]

end TsSpec.Micro.Fabric
