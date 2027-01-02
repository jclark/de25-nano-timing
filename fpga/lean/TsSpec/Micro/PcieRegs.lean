import TsSpec.Micro.PcieRx

namespace TsSpec.Micro.PcieRegs

structure State where
  extra : Bool
  selector : BitVec 3
  status : BitVec 2

structure Input where
  reset : Bool
  addr : BitVec 10
  rd : Bool
  wr : Bool
  bytes : BitVec 4
  stall : Bool
  armed : Bool
  busy : Bool
  reply : Bool
  data : BitVec 32
  image : BitVec 128

def initial (_ : State) : Prop := True
def core (i : Input) := i.addr < 256 && (i.addr &&& 3) == 0
def read (i : Input) := !i.reset && i.rd && core i
def write (i : Input) := !i.reset && i.wr && core i && i.bytes == 15
def control (i : Input) :=
  !i.reset && !i.stall && i.wr && i.addr == 0x108 && i.bytes == 15

def select (a : BitVec 10) : BitVec 3 :=
  if a = 0x100 then 1 else if a = 0x104 then 2 else if a = 0x108 then 3 else
  if a = 0x110 then 4 else if a = 0x114 then 5 else if a = 0x118 then 6 else
  if a = 0x11c then 7 else 0

def step (s : State) (e : Edges) (i : Input) : State :=
  if e.sys then
    ⟨!i.reset && i.rd && !core i && !i.stall, select i.addr,
     BitVec.ofBool i.busy ++ BitVec.ofBool i.armed⟩
  else s

def valid (s : State) (i : Input) := s.extra || i.reply
def result (s : State) (i : Input) : BitVec 32 :=
  if !s.extra then i.data else
  if s.selector = 1 then 0x4d534931 else if s.selector = 2 then 1 else
  if s.selector = 3 then s.status.zeroExtend 32 else
  if s.selector = 4 then i.image.extractLsb' 96 32 else
  if s.selector = 5 then i.image.extractLsb' 64 32 else
  if s.selector = 6 then i.image.extractLsb' 32 32 else
  if s.selector = 7 then i.image.extractLsb' 0 32 else 0

/-- Reads outside the core use their own one-cycle reply. MSI status
reflects the state at acceptance. The image ID is constant across cycles. -/
theorem response (s : State) (i j : Input) (load : !i.reset && i.rd && !i.stall)
    (other : core i = false) (fixed : j.image = i.image) :
    let t := step s sys i
    valid t j ∧ result t j =
      (if i.addr = 0x100 then 0x4d534931 else if i.addr = 0x104 then 1 else
       if i.addr = 0x108 then (BitVec.ofBool i.busy ++ BitVec.ofBool i.armed).zeroExtend 32
       else if i.addr = 0x110 then i.image.extractLsb' 96 32
       else if i.addr = 0x114 then i.image.extractLsb' 64 32
       else if i.addr = 0x118 then i.image.extractLsb' 32 32
       else if i.addr = 0x11c then i.image.extractLsb' 0 32 else 0) := by
  simp only [step, sys, ite_true, valid, result, select, other, fixed]
  bv_decide

/-- All three ways to reach live state require a checked BAR0 word.
The bridge carries the normalized address unchanged through AXI. -/
theorem access (i : Input) (bar addr be)
    (mapped : i.addr = PcieRx.offset bar addr be)
    (live : read i || write i || control i) :
    bar = 1 ∧ be = 15 ∧ i.addr.zeroExtend 20 = addr ∧ addr &&& 3 = 0 := by
  have h : i.addr < 512 := by
    unfold read write control core at live
    bv_decide
  rw [mapped] at h ⊢
  exact PcieRx.no_alias bar addr be h

theorem exclusive (i : Input) (wr : control i) :
    write i = false ∧ read i = false ∧ i.bytes = 15 ∧ i.stall = false := by
  unfold control at wr
  unfold write read core
  bv_decide

end TsSpec.Micro.PcieRegs
