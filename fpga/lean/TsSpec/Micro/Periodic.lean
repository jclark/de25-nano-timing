import TsSpec.Micro.Clock
import TsSpec.Periodic

namespace TsSpec.Micro.Periodic

structure Input where
  resetN : Bool
  pll : Bool
  locked : Bool
  switching : Bool
  ctrl : Bool
  targetLo : Bool
  targetHi : Bool
  widthLo : Bool
  widthHi : Bool
  value : BitVec 32
  mask : BitVec 32

structure State where
  target : BitVec 64
  width : BitVec 64
  finish : BitVec 64
  arm : Bool
  enable : Bool
  request : Bool
  toFast : Sync Bool
  enabled : Sync Bool
  ack : Sync Bool
  back : Sync Bool
  started : Bool
  startSys : Sync Bool
  seen : Bool
  count : BitVec 8
  fired : Bool
  pend : Bool
  ie : Bool
  ahead : BitVec 64
  riseEq : BitVec 8
  fallEq : BitVec 8
  riseHit : Bool
  fallHit : Bool
  consumed : Bool
  deadline : BitVec 64
  pin : Bool
  copy : Bool
  level : Sync Bool

def initial (s : State) : Prop :=
  s.target = 0 ∧ s.width = 0 ∧ s.finish = 0 ∧ s.arm = false ∧ s.enable = false ∧
  s.request = false ∧ s.toFast.first = false ∧ s.toFast.last = false ∧
  s.enabled.first = false ∧ s.enabled.last = false ∧ s.ack.first = false ∧
  s.ack.last = false ∧ s.back.first = false ∧ s.back.last = false ∧
  s.started = false ∧ s.startSys.first = false ∧ s.startSys.last = false ∧
  s.seen = false ∧ s.count = 0 ∧ s.fired = false ∧ s.pend = false ∧ s.ie = false ∧
  s.ahead = 3 ∧ s.riseEq = 0 ∧ s.fallEq = 0 ∧ s.riseHit = false ∧ s.fallHit = false ∧
  s.consumed = false ∧ s.deadline = 0 ∧ s.pin = false ∧ s.copy = false ∧
  s.level.first = false ∧ s.level.last = false

def idle (s : State) := !s.arm && !s.request && !s.back.last
def fire (s : State) := s.riseHit && s.toFast.last && s.enabled.last && !s.consumed
def reported (s : State) := s.startSys.last != s.seen

def status (s : State) :=
  0#8 ++ s.count ++ 0#9 ++ BitVec.ofBool s.pend ++ BitVec.ofBool s.ie ++
  BitVec.ofBool s.level.last ++ BitVec.ofBool s.fired ++ BitVec.ofBool (!s.arm && !idle s) ++
  BitVec.ofBool s.enable ++ BitVec.ofBool s.arm

def view (s : State) : Bus.Output :=
  { phase := if s.arm then .armed else if idle s then .idle else
      if s.fired then .returning else .cancelling
    en := s.enable, ie := s.ie, fired := s.fired, pend := s.pend
    level := s.level.last, count := s.count, target := s.target, width := s.width }

theorem status_read (s : State) (b : Bus.State) (d : Bus.Device) (has : d.perout) :
    (Bus.read d {b with pulse := view s} Registers.PEROUT).1 = status s := by
  rw [Bus.output_status _ _ has]
  change (view s).word = _
  cases a : s.arm <;> cases t : idle s <;> cases f : s.fired <;>
    simp [view, Bus.Output.word, status, a, t, f] <;> rfl

def lanes (a b : BitVec 64) :=
  let eq := fun k => BitVec.ofBool (a.extractLsb' k 8 == b.extractLsb' k 8)
  eq 56 ++ eq 48 ++ eq 40 ++ eq 32 ++ eq 24 ++ eq 16 ++ eq 8 ++ eq 0

theorem comparison (a b : BitVec 64) : (lanes a b == 255) = (a == b) := by
  unfold lanes
  bv_decide

def program (i : Input) (allow lo hi : Bool) (x : BitVec 64) :=
  let part := fun wr (old : BitVec 32) =>
    bif allow && wr then (old &&& ~~~i.mask) ||| (i.value &&& i.mask) else old
  bif i.resetN then part hi (x.extractLsb' 32 32) ++ part lo (x.extractLsb' 0 32) else 0#64

def step (s : State) (e : Edges) (i : Input) : State :=
  let rise := fire s
  let notice := reported s
  let want := i.value.getLsbD 1 && i.value.getLsbD 0
  let ctrl := i.ctrl && !i.value.getLsbD 6 && (!want || (idle s && i.locked && !i.switching))
  let en := bif ctrl then i.value.getLsbD 1 else s.enable
  let accept := ctrl && want
  let ready := i.resetN && i.locked && !i.switching
  let drive := fun old => i.pll && (bif e.fast then
    s.enabled.last && (rise || (!s.fallHit && old)) else old)
  { target := bif e.sys then program i (idle s) i.targetLo i.targetHi s.target else s.target
    width := bif e.sys then program i (idle s) i.widthLo i.widthHi s.width else s.width
    finish := bif e.sys then s.target + (bif s.width.ult 4 then 4 else s.width) else s.finish
    arm := bif e.sys then ready && !notice && (accept || (s.arm && !ctrl)) else s.arm
    enable := bif e.sys then ready && en else s.enable
    request := bif e.sys then s.arm || (s.request && !s.back.last) else s.request
    toFast := if e.fast then s.toFast.push s.request else s.toFast
    enabled := ⟨i.pll && (bif e.fast then s.enable else s.enabled.first),
                i.pll && (bif e.fast then s.enabled.first else s.enabled.last)⟩
    ack := if e.sys then s.ack.push s.toFast.last else s.ack
    back := if e.sys then s.back.push s.ack.last else s.back
    started := s.started ^^ (e.fast && rise)
    startSys := if e.sys then s.startSys.push s.started else s.startSys
    seen := bif e.sys then s.startSys.last else s.seen
    count := bif !e.sys then s.count else bif !i.resetN then 0 else
      bif notice then s.count + 1 else s.count
    fired := bif e.sys then i.resetN && (notice || (s.fired && !accept)) else s.fired
    pend := bif e.sys then ready && en && s.enable &&
      (notice || (s.pend && !(i.ctrl && i.value.getLsbD 6))) else s.pend
    ie := bif e.sys then i.resetN && (bif ctrl then i.value.getLsbD 5 else s.ie) else s.ie
    ahead := bif e.fast then s.ahead + 1 else s.ahead
    riseEq := bif e.fast then lanes s.ahead s.target else s.riseEq
    fallEq := bif !e.fast then s.fallEq else bif rise then 0 else lanes s.ahead s.deadline
    riseHit := bif e.fast then s.riseEq == 255 else s.riseHit
    fallHit := bif e.fast then !rise && s.fallEq == 255 else s.fallHit
    consumed := bif e.fast then s.toFast.last && (s.consumed || rise) else s.consumed
    deadline := bif e.fast && rise then s.finish else s.deadline
    pin := drive s.pin
    copy := drive s.copy
    level := if e.sys then s.level.push s.copy else s.level }

/-- A reported start wins over a simultaneous write-one-to-clear.
The pin level has its own synchroniser and can lag the count. -/
theorem notice (s : State) (i : Input) (run : i.resetN) (lock : i.locked)
    (stable : i.switching = false) (armed : s.arm) (en : s.enable)
    (rise : reported s) (normal : i.ctrl → i.value.getLsbD 6) :
    let a := step s sys i
    let b := (view s).rise
    (view a).phase = b.phase ∧ a.fired = b.fired ∧ a.pend = b.pend ∧ a.count = b.count := by
  simp [view, Bus.Output.rise, step, sys, idle, run, lock, stable, armed, en, rise]
  bv_decide

theorem aligned (s : State) (i j : Input) :
    (step (step s fast i) fast j).riseHit = (s.ahead == s.target) := by
  exact comparison _ _

/-- Cancellation cannot leave a request stranded. The system side
waits for the outbound arm to return high before dropping it. -/
def period (s : State) (i : Input) (aligned : Bool) :=
  let a := step (step (step s fast i) fast i) fast i
  if aligned then step a both i else step (step a sys i) fast i

def periods (i : Input) (aligned : Bool) : Nat → State → State
  | 0, s => s
  | n+1, s => period (periods i aligned n s) i aligned

theorem cancel (s : State) (i : Input) (write : i.ctrl) (word : i.value = 0x22) :
    (step s sys i).arm = false := by
  simp [step, write, word, sys]

structure Return where
  request : Bool
  a : Bool
  b : Bool
  c : Bool
  d : Bool

def handshake (s : State) : Return :=
  ⟨s.request, s.ack.first, s.ack.last, s.back.first, s.back.last⟩

def advance (r : Return) : Return :=
  ⟨r.request && !r.d, r.request, r.a, r.b, r.c⟩

def advanceN (r : Return) : Nat → Return
  | 0 => r
  | n+1 => advance (advanceN r n)

theorem drain (s : State) (i : Input) (aligned : Bool) (n : Nat)
    (off : s.arm = false) (stable : i.ctrl = false) :
    (periods i aligned n s).arm = false ∧
    handshake (periods i aligned n s) = advanceN (handshake s) n := by
  induction n with
  | zero => exact ⟨off, rfl⟩
  | succ n ih =>
    rw [periods, advanceN, ← ih.2]
    generalize eq : periods i aligned n s = a at *
    cases aligned <;> simp [period, handshake, advance, step, fast, sys, both, Sync.push,
      ih.1, stable]

theorem cancel_bound (s : State) (i : Input) (aligned : Bool)
    (off : s.arm = false) (stable : i.ctrl = false) :
    idle (periods i aligned 9 s) = true := by
  have ⟨low, ret⟩ := drain s i aligned 9 off stable
  have ends (r : Return) : (advanceN r 9).request = false ∧ (advanceN r 9).d = false := by
    simp [advanceN, advance]
    <;> bv_decide
  have h := ends (handshake s)
  rw [← ret] at h
  simp [idle, low, show (periods i aligned 9 s).request = false from h.1,
    show (periods i aligned 9 s).back.last = false from h.2]

end TsSpec.Micro.Periodic
