import TsSpec.Histogram

/-! The part of Linux RAM ordering used by the channel protocol.
Publication is per lock. Unrelated CPU views may stay arbitrarily stale.
The owner or IRQ handler alone can use its protected view. -/
namespace TsSpec.Driver.Lock
open Bus Registers

inductive Field where
  | ready | bad | enabled | rising | falling | reserved
  | missed (ch : Fin 32)
  | since (ch : Fin 32)
  | center (ch : Fin 32) (bin : Nat)

def Field.width : Field → Nat
  | .ready | .bad | .missed _ => 8
  | .since _ | .center .. => 64
  | _ => 32

def Field.load (m : Shared) : (f : Field) → Option (BitVec f.width)
  | .ready => some (BitVec.ofNat 8 m.ready.toNat)
  | .bad => some (BitVec.ofNat 8 m.bad.toNat)
  | .enabled => some m.enabled
  | .rising => some m.cfg.rise
  | .falling => some m.cfg.fall
  | .reserved => some m.reserved
  | .missed k => some (m.cfg.missed k)
  | .since k => some (m.cfg.since k)
  | .center k b => (m.tables k)[b]?.map (BitVec.ofNat 64)

structure Holder where
  cpu : Nat
  saved : Bool

structure RAM where
  published : Shared
  view : Nat → Shared
  irqMasked : Nat → Bool
  holder : Option Holder := none

def replace {α} (f : Nat → α) (i : Nat) (v : α) := fun j => if j = i then v else f j

def acquire (r : RAM) (cpu : Nat) :=
  {r with view := replace r.view cpu r.published
          holder := some ⟨cpu,r.irqMasked cpu⟩
          irqMasked := replace r.irqMasked cpu true}

def release (r : RAM) (h : Holder) :=
  {r with published := r.view h.cpu, holder := none
          irqMasked := replace r.irqMasked h.cpu h.saved}

def current (r : RAM) : Shared :=
  match r.holder with
  | none => r.published
  | some h => r.view h.cpu

/-- Acquire on any CPU after a release publishes even a multiword
table. Nothing here requires simultaneous visibility to a third CPU. -/
theorem handoff (r : RAM) (h : Holder) (cpu : Nat) (f : Field) :
    f.load ((acquire (release r h) cpu).view cpu) = f.load (r.view h.cpu) := by
  simp [acquire, release, replace]

theorem restore (r : RAM) (cpu : Nat) :
    (release (acquire r cpu) ⟨cpu,r.irqMasked cpu⟩).irqMasked = r.irqMasked := by
  funext j
  by_cases eq : j = cpu <;> simp [acquire,release,replace,eq]

theorem stale (r : RAM) (h : Holder) (cpu : Nat)
    (old : (r.view cpu).reserved ≠ (r.view h.cpu).reserved) :
    ((release r h).view cpu).reserved ≠ (release r h).published.reserved ∧
    ((acquire (release r h) cpu).view cpu).reserved = (release r h).published.reserved := by
  exact ⟨old,by simp [acquire,replace]⟩

/-- Unlocked work cannot access protected RAM. It uses the private
calibration continuation, immutable dimensions and the device only. -/
inductive Outside (d : Device) (period : Nat) :
    State → Option JobState → State → Option JobState → Prop where
  | gap {s t j} (g : During d s t) : Outside d period s j t j
  | poll {s k p} (expired : Bool) :
      Outside d period s (some ⟨k,p,.polling⟩) s (some ⟨k,p,pollCal s d k expired⟩)
  | selectBin {s t k p xs} (post : Memory.Store d s CALBIN (BitVec.ofNat 32 xs.length) STATUS t) :
      Outside d period s (some ⟨k,p,.selectBin xs⟩) t (some ⟨k,p,.readBin xs⟩)
  | readBin {s k p xs} :
      Outside d period s (some ⟨k,p,.readBin xs⟩) s (some ⟨k,p,collect d s k period xs⟩)

variable {d : Device} {period : Nat} {s t : State} {j l : Option JobState} {r z : RAM}

theorem Outside.step (o : Outside d period s j t l) (m : Shared) :
    Step d period s m j t m l := by
  cases o with
  | gap g => exact .hardware g
  | poll exp => exact .poll exp
  | selectBin w => exact .selectBin w
  | readBin => exact .readBin

/-- A call under the spinlock cannot enter the sleeping poll. -/
inductive Locked (d : Device) (period : Nat) :
    State → Shared → Option JobState → State → Shared → Option JobState → Prop where
  | enable {s t m n j k q result} (bound : k < d.channels) (op : Enable d m k q s t n result) :
      Locked d period s m j t n j
  | reject {s t m n j k p result} (op : Begin d m k p s t n result) (fail : result ≠ .pending) :
      Locked d period s m j t n j
  | start {s t m n j k p} (op : Begin d m k p s t n .pending) :
      Locked d period s m j t n (some ⟨k,p,.polling⟩)
  | finish {s t m n k p result cs ret} (op : EndCal d m k p s result cs t n ret) :
      Locked d period s m (some ⟨k,p,.finish result cs⟩) t n none
  | missed {s t m j} (bank : Nat) (g : During d s t) :
      Locked d period s m j t (account d s t m bank) j
  | manual {s j k xs} {m : Shared} (valid : k < d.channels) (table : TableOK d k period xs)
      (free : (m.reserved ||| m.enabled).getLsbD k = false) :
      Locked d period s m j s {m with tables := fun i => if i = k then xs else m.tables i} j
  | ready {s m j} (live : Bool) : Locked d period s m j s {m with ready := live} j
  | unregister {s t m j} (op : Stop d m s t) : Locked d period s m j t m.quiet j
  | shutdown {s t m j} (op : Halt d m s t) : Locked d period s m j t m.quiet j
  | service {s t : State} {m j} (rise : t.enable = s.enable) (fall : t.falling = s.falling)
      (cal : t.cal = s.cal) (selector : t.calbin = s.calbin) (reset : t.resetSeen = s.resetSeen) :
      Locked d period s m j t m j

theorem Locked.step {m n} (o : Locked d period s m j t n l) :
    Step d period s m j t n l := by
  cases o with
  | enable b op => exact .enable b op
  | reject op fail => exact .refused op fail
  | start op => exact .beginCal op
  | finish op => exact .finish op
  | missed bank g => exact .missed bank g
  | manual b table free => exact .manual b table free
  | ready live => exact .ready _ live
  | unregister op => exact .unregister op
  | shutdown op => exact .shutdown op
  | service a b c e f => exact .service a b c e f

inductive Execution (d : Device) (period : Nat) : State → RAM → Option JobState → Prop where
  | boot {s : State} {r : RAM} (init : History d period s r.published none)
      (free : r.holder = none) : Execution d period s r none
  | enter {s : State} {r : RAM} {j : Option JobState} (prev : Execution d period s r j)
      (cpu : Nat) (free : r.holder = none) : Execution d period s (acquire r cpu) j
  | run {s t : State} {r : RAM} {j : Option JobState} {n : Shared} {h : Holder}
      (prev : Execution d period s r j) (owns : r.holder = some h)
      (op : Locked d period s (r.view h.cpu) j t n j) :
      Execution d period t {r with view := replace r.view h.cpu n} j
  | leave {s : State} {r : RAM} {j : Option JobState} {h : Holder}
      (prev : Execution d period s r j) (owns : r.holder = some h) :
      Execution d period s (release r h) j
  /-- A changed continuation becomes runnable only at the release. -/
  | publish {s t : State} {r : RAM} {j l : Option JobState} {n : Shared} {h : Holder}
      (prev : Execution d period s r j) (owns : r.holder = some h)
      (op : Locked d period s (r.view h.cpu) j t n l) :
      Execution d period t (release {r with view := replace r.view h.cpu n} h) l
  | outside {s t : State} {r : RAM} {j l : Option JobState} (prev : Execution d period s r j)
      (cpu : Nat) (available : ∀ h, r.holder = some h → cpu ≠ h.cpu)
      (op : Outside d period s j t l) : Execution d period t r l
  | hardware {s t : State} {r : RAM} {j : Option JobState} (prev : Execution d period s r j)
      (g : During d s t) : Execution d period t r j

theorem Execution.serial (x : Execution d period s r j) :
    History d period s (current r) j ∧
      ∀ h, r.holder = some h → r.irqMasked h.cpu := by
  induction x with
  | boot init free => simp [current,free,init]
  | enter _ cpu free ih =>
    simp only [current,free] at ih
    simpa [current,acquire,replace] using ih.1
  | run _ owns op ih =>
    have old := ih.1
    simp only [current,owns] at old
    refine ⟨?_,ih.2⟩
    simpa [current,owns,replace] using History.next old op.step
  | leave _ owns ih =>
    have old := ih.1
    simp only [current,owns] at old
    simpa [current,release] using old
  | publish _ owns op ih =>
    have old := ih.1
    simp only [current,owns] at old
    simpa [current,release,replace] using History.next old op.step
  | outside _ _ _ op ih => exact ⟨.next ih.1 (op.step _),ih.2⟩
  | hardware _ g ih => exact ⟨.next ih.1 (.hardware g),ih.2⟩

/-- Even while another CPU holds the lock, the continuation owns the
published reservation. The sleeping thread need not load that RAM. -/
theorem Execution.published (x : Execution d period s r j) (pos : 0 < period) :
    Owner d period r.published j := by
  induction x with
  | boot init _ => exact (init.safe pos).2
  | enter _ _ _ ih | run _ _ _ ih | hardware _ _ ih => exact ih
  | leave prev owns _ =>
    have h := (prev.serial.1.safe pos).2
    simpa [current,release,owns] using h
  | publish prev owns op _ =>
    have h := prev.serial.1
    simp only [current,owns] at h
    simpa [release,replace] using ((History.next h op.step).safe pos).2
  | @outside _ _ r j _ prev _ _ op ih =>
    have safe := prev.serial.1.safe pos
    have same : r.published.reserved = (current r).reserved := by
      cases j with
      | none =>
        exact (show r.published.reserved = 0 from ih).trans
          (show (current r).reserved = 0 from safe.2).symm
      | some task => exact ih.1.trans safe.2.1.symm
    exact ((op.step _).safe safe pos).2.same same

theorem Execution.visible (x : Execution d period s r j) (free : r.holder = none)
    (pos : 0 < period) (clean : s.resetSeen = false) (cpu : Nat) :
    let m := (acquire r cpu).view cpu
    Agree d s m.cfg ∧ Owned d s m.cfg m.reserved ∧ (m.reserved = 0 ↔ j = none) := by
  have h := x.serial.1.boundary pos clean
  simpa [current,free,acquire,replace] using h

end TsSpec.Driver.Lock
