import TsSpec.Micro.Clock

namespace TsSpec.Micro.PcieRx

structure Input where
  reset : Bool
  ready : Bool
  sop : Bool
  eop : Bool
  lanes : BitVec 8
  err : BitVec 8
  bar : BitVec 6
  rx : BitVec 256

structure State where
  full : Bool
  data : BitVec 32
  word : BitVec 8
  requester : BitVec 32
  store : Bool
  tc : BitVec 3
  attr : BitVec 2

def initial (_ : State) : Prop := True

def wide (i : Input) := i.rx.getLsbD 253
def store (i : Input) := i.rx.getLsbD 254
def addr (i : Input) :=
  bif wide i then i.rx.extractLsb' 128 20 else i.rx.extractLsb' 160 20
def payload (i : Input) :=
  bif wide i then i.rx.extractLsb' 96 32 else i.rx.extractLsb' 128 32
def lanes (i : Input) : BitVec 8 :=
  bif wide i then (bif store i then 0xf8 else 0xf0) else (bif store i then 0xf0 else 0xe0)

/-- One complete memory request, with no translation, processing hint,
poison or digest. Preserve TC and the two low attribute bits. -/
def accept (i : Input) :=
  i.sop && i.eop && i.err == 0 && i.lanes == lanes i &&
    (i.rx.extractLsb' 224 32 &&& 0x9f8fcfff) == 1

/-- Check the full 1 MiB BAR offset before narrowing it. Inert words
retain bits 6:2 for the completion's lower address. -/
def offset (bar : BitVec 6) (a : BitVec 20) (be : BitVec 8) : BitVec 10 :=
  if bar = 1 ∧ a < 512 ∧ a &&& 3 = 0 ∧ be = 15
  then a.truncate 10 else 512 ||| (a.truncate 10 &&& 124)

def decode (i : Input) := offset i.bar (addr i) (i.rx.extractLsb' 192 8)

def load (i : Input) : State :=
  ⟨true, payload i, (decode i).extractLsb' 2 8, i.rx.extractLsb' 192 32,
    store i, i.rx.extractLsb' 244 3, i.rx.extractLsb' 236 2⟩

def blocked (s : State) (i : Input) := i.reset || s.full
def valid (s : State) (i : Input) := !i.reset && s.full

def step (s : State) (e : Edges) (i : Input) : State :=
  if e.sys then
    if i.reset then {s with full := false}
    else if s.full then {s with full := !i.ready}
    else if accept i then load i else s
  else s

def packet (s : State) : BitVec 128 :=
  s.data ++ 0#22 ++ s.word ++ 0#2 ++ s.requester ++
  0#1 ++ BitVec.ofBool s.store ++ 0#7 ++ s.tc ++ 0#6 ++ s.attr ++ 1#12

theorem held (s : State) (i : Input) (v : valid s i) (stall : !i.ready) :
    step s sys i = s := by
  simp [valid] at v
  simp [step, sys, v.1, v.2, show i.ready = false by simpa using stall]
  rw [← v.2]

theorem no_alias (bar a be) (live : offset bar a be < 512) :
    bar = 1 ∧ be = 15 ∧ (offset bar a be).zeroExtend 20 = a ∧ a &&& 3 = 0 := by
  unfold offset at *
  bv_decide

theorem lower (bar a be) :
    (offset bar a be).extractLsb' 2 5 = a.extractLsb' 2 5 := by
  unfold offset
  bv_decide

theorem submitted (s : State) (i : Input) (free : !blocked s i) :
    (step s sys i).full = accept i ∧
    (accept i → (packet (step s sys i)).extractLsb' 64 32 = (decode i).zeroExtend 32 ∧
      (packet (step s sys i)).extractLsb' 96 32 = payload i ∧
      (packet (step s sys i)).extractLsb' 32 32 = i.rx.extractLsb' 192 32 ∧
      (packet (step s sys i)).getLsbD 30 = store i ∧
      (packet (step s sys i)).getLsbD 29 = false) := by
  simp [blocked] at free
  simp only [step, sys, free.1, free.2, ite_true, Bool.false_eq_true, ite_false]
  cases h : accept i <;> simp [load, free.2]
  unfold packet decode offset
  bv_decide

end TsSpec.Micro.PcieRx
