import TsSpec.Device

/-!
# Accepted full-word MCTC accesses

Hardware transitions run between accesses. A NOW_LO access includes its
bounded wait. The environment supplies the reply, or an arbitrary word
for a register whose contents are outside this abstraction.
-/
namespace TsSpec.Bus
open TsSpec.Registers

inductive Pulse where
  | idle | armed | cancelling | returning
  deriving DecidableEq

structure Output where
  phase : Pulse := .idle
  en : Bool := false
  ie : Bool := false
  fired : Bool := false
  pend : Bool := false
  level : Bool := false
  count : BitVec 8 := 0
  target : BitVec 64 := 0
  width : BitVec 64 := 0

def Output.word (p : Output) : Word :=
  0#8 ++ p.count ++ 0#9 ++ BitVec.ofBool p.pend ++ BitVec.ofBool p.ie ++
    BitVec.ofBool p.level ++ BitVec.ofBool p.fired ++
    BitVec.ofBool (p.phase == .cancelling || p.phase == .returning) ++
    BitVec.ofBool p.en ++ BitVec.ofBool (p.phase == .armed)

def Output.command (p : Output) (w : Word) (ready : Bool) : Output :=
  if w.getLsbD 6 then {p with pend := false}
  else
    let en := w.getLsbD 1 && ready
    let q := {p with en, ie := w.getLsbD 5, pend := en && p.pend, level := en && p.level}
    if w.getLsbD 1 && w.getLsbD 0 then
      if ready && p.phase == .idle then {q with phase := .armed, fired := false} else p
    else {q with phase := if p.phase == .armed then .cancelling else p.phase}

/-- A start crossing back may win the race with cancellation. Once it
has been counted, a second start is impossible until a new arming. -/
def Output.rise (p : Output) : Output :=
  if p.phase == .armed || p.phase == .cancelling then
    {p with phase := .returning, fired := true, level := p.en, pend := p.en, count := p.count + 1}
  else p

def Output.ack (p : Output) : Output :=
  if p.phase == .armed then p else {p with phase := .idle}

structure Calibration where
  channel : Nat := 0
  busy : Bool := false
  done : Bool := false
  counts : Nat → Word := fun _ => 0

def Calibration.word (c : Calibration) : Word :=
  0#21 ++ BitVec.ofBool c.done ++ BitVec.ofBool c.busy ++ 0#4 ++ BitVec.ofNat 5 c.channel

structure State where
  queue : Event.State := Event.reset
  irq : Bool := false
  enable : Word := 0
  falling : Word := 0
  disabled : Word := 0
  div : Nat → BitVec 24 := fun _ => 0
  remaining : Nat → Nat := fun _ => 0
  ch : Nat := 0
  calbin : Nat := 0
  cal : Calibration := {}
  pulse : Output := {}
  locked : Bool := false
  switching : Bool := false
  requested : BitVec 3 := 0
  active : BitVec 3 := 0
  failed : Bool := false
  lost : Bool := false
  measured : Bool := false
  resetSeen : Bool := true
  nowFailed : Bool := false
  snapshot : BitVec 64 := 0
  serial : Nat := 0
  missed : Nat → BitVec 8 := fun _ => 0
  uncertain : Word := 0

def State.ready (s : State) := s.locked && !s.switching

/-- Loss of lock outside a requested switch disables the output and
aborts an active calibration. Restoring lock leaves the sticky fault. -/
def State.loseLock (s : State) : State :=
  {s with
    locked := false, lost := true
    pulse := s.pulse.command 0 false
    cal := if s.cal.busy then {channel := s.cal.channel} else s.cal}

def State.status (s : State) : Word :=
  0#3 ++ BitVec.ofNat 13 s.queue.fifo.length ++ 0#6 ++ BitVec.ofBool s.resetSeen ++
    BitVec.ofBool s.measured ++ BitVec.ofBool s.nowFailed ++ s.active ++
    BitVec.ofBool s.lost ++ BitVec.ofBool s.failed ++ BitVec.ofBool s.switching ++
    BitVec.ofBool s.locked

def State.idle (s : State) (d : Device) := s.disabled &&& d.mask &&& ~~~(s.enable ||| s.falling)

def State.allowed (s : State) (d : Device) : Word :=
  if s.cal.busy then d.mask &&& ~~~((1 : Word) <<< s.cal.channel) else d.mask

def State.canSwitch (s : State) (d : Device) (ref : BitVec 3) :=
  decide (0 < d.refs ∧ ref.toNat ≤ d.refs) && !s.switching && !s.cal.busy &&
    !s.pulse.en && s.enable == 0 && s.falling == 0 && (!s.locked || s.idle d == d.mask)

def State.canStart (s : State) (d : Device) (i : Nat) :=
  s.ready && !s.cal.busy && d.canCal i && (s.idle d).getLsbD i

/-- The tag is a logical request number. It abstracts waiting out any
late reply before issuing the next hardware toggle. Time is in ns. -/
structure Response where
  other : Word := 0
  tag : Nat := 0
  elapsed : Nat := 10000
  tick : BitVec 64 := 0

def snapshotRead (s : State) (r : Response) : Word × State :=
  if !s.switching && r.tag == s.serial && r.elapsed < 10000 then
    (r.tick.extractLsb' 0 32, {s with snapshot := r.tick, serial := s.serial + 1})
  else (0, {s with snapshot := 0, nowFailed := true, serial := s.serial + 1})

def State.bank (s : State) (d : Device) (k : Nat) : Word :=
  let byte := fun i => if i < d.channels then s.missed i else 0
  if 4*k ≥ d.channels then 0 else byte (4*k+3) ++ byte (4*k+2) ++ byte (4*k+1) ++ byte (4*k)

def data (d : Device) (s : State) (o : Nat) (other : Word) : Word :=
  match o with
  | ID => 0x4d435431
  | VERSION => d.version
  | INFO => d.info
  | FREQ => d.freq
  | STATUS => s.status
  | CTRL => BitVec.ofNat 32 s.irq.toNat
  | CLEAR => 0
  | ENABLE => s.enable
  | FALLING => s.falling
  | INTERNAL => d.internal &&& d.mask
  | NOW_HI => s.snapshot.extractLsb' 32 32
  | EVT_LO => Event.lo s.queue
  | EVT_HI => Event.hi s.queue
  | CLKSEL => s.requested.zeroExtend 32
  | DIVMASK => d.divMask &&& d.mask
  | IDLE => s.idle d
  | CHSEL => BitVec.ofNat 32 s.ch
  | CHINFO => d.chinfo s.ch
  | DIV => if (d.divMask &&& d.mask).getLsbD s.ch then (s.div s.ch).zeroExtend 32 else 0
  | PEROUT => if d.perout then s.pulse.word else 0
  | TARGET_LO => if d.perout then s.pulse.target.extractLsb' 0 32 else 0
  | TARGET_HI => if d.perout then s.pulse.target.extractLsb' 32 32 else 0
  | WIDTH_LO => if d.perout then s.pulse.width.extractLsb' 0 32 else 0
  | WIDTH_HI => if d.perout then s.pulse.width.extractLsb' 32 32 else 0
  | CAL => s.cal.word
  | CALBIN => BitVec.ofNat 32 s.calbin
  | CAL_COUNT => if s.cal.done && s.calbin < d.bins s.cal.channel then s.cal.counts s.calbin else 0
  | UNCERTAIN => s.uncertain
  | _ => if MISSED ≤ o ∧ o < MISSED + 32 ∧ o % 4 = 0 then s.bank d ((o-MISSED)/4) else other

def read (d : Device) (s : State) (o : Nat) (r : Response := {}) : Word × State :=
  if o = EVT then
    let (h, q) := Event.evt s.queue
    (pack h, {s with queue := q})
  else if o = NOW_LO then snapshotRead s r
  else (data d s o r.other, s)

def controls : List Nat :=
  [CTRL, CLEAR, ENABLE, CLKSEL, FALLING, PEROUT, TARGET_LO, TARGET_HI,
   WIDTH_LO, WIDTH_HI, CHSEL, DIV, CAL, CALBIN]

def program (s : State) (o : Nat) (w : Word) : State :=
  let p := s.pulse
  if o = PEROUT then {s with pulse := p.command w s.ready}
  else if p.phase != .idle then s
  else
    let replaceHalf (x : BitVec 64) (low : Bool) :=
      if low then x.extractLsb' 32 32 ++ w else w ++ x.extractLsb' 0 32
    if o = TARGET_LO ∨ o = TARGET_HI then
      {s with pulse := {p with target := replaceHalf p.target (o == TARGET_LO)}}
    else {s with pulse := {p with width := replaceHalf p.width (o == WIDTH_LO)}}

def update (d : Device) (s : State) (o : Nat) (w : Word) : State :=
  let i := (w.extractLsb' 0 5).toNat
  match o with
  | CTRL => {s with irq := w.getLsbD 0}
  | CLEAR => if w.getLsbD 0 then
      {s with queue := Event.clear s.queue, missed := fun _ => 0, uncertain := 0, resetSeen := false, nowFailed := false, lost := false}
    else s
  | ENABLE =>
    let m := w &&& s.allowed d
    {s with enable := m, disabled := s.disabled &&& ~~~m}
  | FALLING =>
    let m := if d.falling then w &&& s.allowed d else 0
    {s with falling := m, disabled := s.disabled &&& ~~~m}
  | CHSEL => {s with ch := i}
  | DIV =>
    if (s.idle d).getLsbD s.ch && d.divMask.getLsbD s.ch then
      {s with div := fun j => if j = s.ch then w.extractLsb' 0 24 else s.div j}
    else s
  | CLKSEL =>
    let ref := w.extractLsb' 0 3
    if s.canSwitch d ref then {s with requested := ref, switching := true} else s
  | CAL =>
    if w.getLsbD 8 && s.canStart d i then {s with cal := {channel := i, busy := true}}
    else s
  | CALBIN => {s with calbin := (w.extractLsb' 0 16).toNat}
  | _ => if d.perout then program s o w else s

def write (d : Device) (s : State) (o : Nat) (w : Word) : Word × State :=
  (0, if o ∈ controls then update d s o w else s)

theorem read_frame (d : Device) (s : State) (o : Nat) (r : Response)
    (ev : o ≠ EVT) (now : o ≠ NOW_LO) : (read d s o r).2 = s := by simp [read, ev, now]

theorem write_frame (d : Device) (s : State) (o : Nat) (w : Word)
    (h : o ∉ controls) : (write d s o w).2 = s := by simp [write, h]

theorem writable : ((rawLayout.filter fun r => decide (r.access ≠ .ro)).map Register.offset) =
    controls := by decide

/-- Unspecified read data may differ at each access. These offsets
are deliberately abstract, even where the implementation returns zero. -/
theorem unspecified (d : Device) (s : State) (r : Response) :
    ∀ o ∈ [REFOK, REFINFO, REFFREQ],
      read d s o r = (r.other, s) ∧ ∀ w, write d s o w = (0, s) := by
  intro o h
  simp only [List.mem_cons, List.not_mem_nil, or_false] at h
  rcases h with rfl | rfl | rfl <;>
    exact ⟨rfl, fun _ => rfl⟩

end TsSpec.Bus
