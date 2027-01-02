import TsSpec.Shutdown
import TsSpec.Programming
import TsSpec.Hub

/-! Compose the service contracts. A Session is the projection at
critical-section boundaries. Hardware steps inside a section belong to
the individual operation. The lifetime component counts Linux entries
that can span many sections. -/
namespace TsSpec.Driver
open Bus Registers Lifetime

def Tables (d : Device) (period : Nat) (m : Shared) :=
  ∀ k, k < d.channels → TableOK d k period (m.tables k)

structure Boundary where
  hw : State
  ram : Shared
  job : Option JobState
  phc : PHC
  life : Life

def Boundary.clock (b : Boundary) (x : Life) :=
  {b with life := x, ram := {b.ram with ready := ready x}}

def mapped : Life := {stage := .mapped}

def boot (s : State) (tables : Nat → List Nat) (p : PHC) : Boundary :=
  ⟨s,Probe.initial tables,none,p,mapped⟩

inductive Call (d : Device) (period : Nat) (b : Boundary) : Client → Boundary → Prop where
  | extts {k q t n r} (bound : k < d.channels) (op : Enable d b.ram k q b.hw t n r) :
      Call d period b .ptp {b with hw := t, ram := n}
  | beginCal {k t n} (op : Begin d b.ram k false b.hw t n .pending) :
      Call d period b .bins {b with hw := t, ram := n, job := some ⟨k,false,.polling⟩}
  | reject {k t n r} (op : Begin d b.ram k false b.hw t n r) (fail : r ≠ .pending) :
      Call d period b .bins {b with hw := t, ram := n}
  | finish {k t n r cs ret} (job : b.job = some ⟨k,false,.finish r cs⟩)
      (op : EndCal d b.ram k false b.hw r cs t n ret) :
      Call d period b .bins {b with hw := t, ram := n, job := none}
  | skew {k} (allowed : b.ram.canSetSkew d b.hw k) (x : BitVec 64) :
      Call d period b .bins {b with ram := b.ram.setSkew k x}
  | manual {k} (bound : k < d.channels) (op : Manual d period b.hw b.ram k)
      (free : (b.ram.reserved ||| b.ram.enabled).getLsbD k = false) :
      Call d period b .bins {b with ram := {b.ram with tables := fun i => if i = k then op.result.active k else b.ram.tables i}}
  | missed {t} (bank : Nat) (valid : 4*bank < d.channels)
      (active : b.ram.enabled &&& (15#32 <<< (4*bank)) ≠ 0) (g : During d b.hw t) :
      Call d period b .irq {b with hw := t,ram := account d b.hw t b.ram bank}
  | drain {t count out} (op : irqResult d b.ram.cfg b.ram.bad b.hw t count out b.ram.bad) :
      Call d period b .irq {b with hw := t}
  | snapshot {h t r} (x : Snapshot d b.hw h t r) (fresh : b.ram.bad = false) (ok : readStatus d t) :
      Call d period b .ptp {b with hw := t}
  | fault {c u v t} (fresh : b.ram.bad = false) (pre : Frame d b.hw u)
      (err : readStatus d u = false) (stop : Stop d b.ram u v) (tail : Frame d v t) :
      Call d period b c {b with hw := t, ram := b.ram.fail, phc := {b.phc with on := false}}
  | adjust {h t r} (x : Snapshot d b.hw h t r) (ok : readStatus d t)
      (good : b.ram.bad = false) (op : Adjustment) (first : Int) (armed : Bool) :
      Call d period b .ptp {b with hw := t, phc := changeClock b.phc op first (now d b.hw h r).toNat armed}
  | output {c t} (caller : c = Client.work ∨ c = .irq ∨ c = .ptp)
      (accesses : Frame d b.hw t) (on : Bool) (gate : on → b.ram.ready ∧ !b.ram.bad) :
      Call d period b c {b with hw := t, phc := {b.phc with on}}

variable {d : Device} {period : Nat} {b a : Boundary} {c : Client} {p : PHC}

theorem Begin.ready_eq {s t m n k p r} (op : Begin d m k p s t n r) :
    n.ready = m.ready := by
  cases op with
  | start => split <;> rfl
  | _ => rfl

theorem Lock.Outside.job {s t j l} (op : Lock.Outside d period s j t l) :
    l ≠ none → j ≠ none := by cases op <;> simp

theorem Call.project (op : Call d period b c a) (h : History d period b.hw b.ram b.job)
    (clock : Across p b.phc) :
    History d period a.hw a.ram a.job ∧ Across p a.phc ∧ a.life = b.life ∧
    a.ram.ready = b.ram.ready := by
  cases op with
  | extts bound op =>
    refine ⟨.next h (.enable bound op),clock,rfl,?_⟩
    cases op with
    | success _ _ seq => rw [seq.update]; rfl
    | _ => rfl
  | beginCal op => exact ⟨.next h (.beginCal op),clock,rfl,op.ready_eq⟩
  | reject op fail => exact ⟨.next h (.refused op fail),clock,rfl,op.ready_eq⟩
  | finish job op =>
    rw [job] at h
    refine ⟨.next h (.finish op),clock,rfl,?_⟩
    cases op <;> rfl
  | skew a x => exact ⟨.next h (.skew a x),clock,rfl,rfl⟩
  | manual b op free => exact ⟨.next h (.manual b op.publish.1 free),clock,rfl,rfl⟩
  | missed bank _ _ g => exact ⟨.next h (.missed bank g),clock,rfl,rfl⟩
  | drain x =>
    obtain ⟨_,g,drain⟩ := x
    exact ⟨drain.frame.history (.next h (.hardware g)),clock,rfl,rfl⟩
  | snapshot x _ _ => exact ⟨x.frame.history h,clock,rfl,rfl⟩
  | fault _ pre _ stop tail =>
    exact ⟨tail.history (.next (pre.history h) (.fault stop)),.service clock _,rfl,rfl⟩
  | adjust x _ _ _ _ _ => exact ⟨x.frame.history h,.adjust clock _ _ _ _,rfl,rfl⟩
  | output _ f _ _ => exact ⟨f.history h,.service clock _,rfl,rfl⟩

/-- Removal closes sysfs and waits for sleeping calibrations before
dropping their resources. The final clock release follows disable. -/
def canLeave (b : Boundary) (x : Life) :=
  (b.job ≠ none → 0 < x.users .bins) ∧
  (b.life.stage = .clock → Stage.clock.level ≤ x.stage.level)

/-- A START completes after its owner has returned. Only the logical
bank changes. The FPGA never writes a protected driver field. -/
structure Publication (d : Device) (period : Nat) (b : Boundary) (t : State)
    (k : Nat) (xs : List Nat) : Prop where
  gap : During d b.hw t
  clean : t.resetSeen = false
  busy : b.hw.cal.busy
  channel : b.hw.cal.channel = k
  bound : k < d.channels
  free : (b.ram.reserved ||| b.ram.enabled).getLsbD k = false
  idle : t.cal.busy = false
  done : t.cal.done
  fits : (histogram t.cal (d.bins k)).sum < 524288
  row : Setup.binCenters period (histogram t.cal (d.bins k)) = some xs

theorem Publication.valid {k xs t} (x : Publication d period b t k xs) (pos : 0 < period) :
    TableOK d k period xs := by
  have eq : pollCal t d k period false = .finish .success (some xs) := by
    simp only [pollCal,Setup.finished,(cal_flags ..).1,(cal_flags ..).2.1,(cal_flags ..).2.2,
      x.idle,x.done,x.gap.stable.channel x.clean,x.channel,x.fits,x.row]
    simp
  have ok := poll_ok (s := t) (d := d) (k := k) pos false
  rw [eq] at ok
  exact ok.2

inductive Session (d : Device) (period : Nat) (p : PHC) : Boundary → Prop where
  | probe {s t : State} (clear : Probe.Clear d s t) (tables : Nat → List Nat)
      (init : Tables d period (Probe.initial tables)) :
      Session d period p (boot t tables p)
  | linux {b : Boundary} {x : Life} (prev : Session d period p b) (event : Lifetime.Event b.life x)
      (normal : x.halted = b.life.halted) (drained : canLeave b x) :
      Session d period p (b.clock x)
  | enableIRQ {b : Boundary} {t} (prev : Session d period p b)
      (line : b.life.stage = .line) (openLine : b.life.closing = false)
      (store : Memory.Store d b.hw CTRL 1 STATUS t) :
      Session d period p {b with hw := t}
  | unregister {b : Boundary} {t} (prev : Session d period p b)
      (stage : b.life.stage = .clock) (closed : b.life.closing)
      (drained : b.life.users .ptp = 0) (stop : Stop d b.ram b.hw t) :
      Session d period p {b with hw := t, ram := b.ram.quiet, phc := {b.phc with on := false}, life := {b.life with stage := .mapped, closing := false}}
  | callback {b a : Boundary} {c : Client} (prev : Session d period p b)
      (entered : 0 < b.life.users c) (op : Call d period b c a) : Session d period p a
  | outside {b : Boundary} {t j} (prev : Session d period p b)
      (op : Lock.Outside d period b.hw b.job t j) :
      Session d period p {b with hw := t,job := j}
  | publish {b : Boundary} {t k xs} (prev : Session d period p b)
      (released : b.job = none) (pos : 0 < period) (op : Publication d period b t k xs) :
      Session d period p {b with hw := t, ram := {b.ram with
        tables := fun j => if j = k then xs else b.ram.tables j}}
  | halt {b : Boundary} {t} (prev : Session d period p b)
      (live : Stage.mapped.level ≤ b.life.stage.level) (stopped : b.life.users .work = 0)
      (stop : Halt d b.ram b.hw t) :
      Session d period p {b with hw := t,ram := b.ram.quiet,phc := {b.phc with on := false}, life := {b.life with halted := true}}

structure Invariant (d : Device) (period : Nat) (p : PHC) (b : Boundary) : Prop where
  history : History d period b.hw b.ram b.job
  clock : Across p b.phc
  resources : Prefix b.life
  gate : b.ram.ready = ready b.life
  sleeping : b.job ≠ none → 0 < b.life.users .bins

theorem Session.invariant (x : Session d period p b) : Invariant d period p b := by
  induction x with
  | probe clear tables =>
    exact ⟨(Probe.start clear tables period).2.2,.start _,.next .start
      (.acquire .mapped rfl rfl rfl),rfl,by simp [boot]⟩
  | linux _ event _ drained ih =>
    exact ⟨.next ih.history (.ready _ _),ih.clock,.next ih.resources event,rfl,drained.1⟩
  | enableIRQ _ _ _ store ih =>
    obtain ⟨u,before,after⟩ := store.split (by decide) (by decide)
    have access : Frame d u (write d u CTRL 1).2 := .access rfl rfl rfl rfl rfl
    have f := ((Frame.gap before).trans access).trans (.gap after)
    exact ⟨f.history ih.history,ih.clock,ih.resources,ih.gate,ih.sleeping⟩
  | unregister _ stage closed drained stop ih =>
    have release := Lifetime.Event.release .mapped closed (by rw [stage]; rfl) (by
      intro c eq; rw [stage] at eq; cases c <;> first | exact drained | contradiction)
    exact ⟨.next ih.history (.unregister stop),.service ih.clock _,
      .next ih.resources release,rfl,ih.sleeping⟩
  | callback _ entered op ih =>
    obtain ⟨h,c,life,gate⟩ := op.project ih.history ih.clock
    refine ⟨h,c,life.symm ▸ ih.resources,by rw [life,gate,ih.gate],?_⟩
    rw [life]
    cases op <;> first | exact ih.sleeping | exact fun _ => entered
  | outside _ op ih =>
    refine ⟨.next ih.history (op.step _),ih.clock,ih.resources,ih.gate,?_⟩
    intro busy
    exact ih.sleeping (op.job busy)
  | publish _ _ pos op ih =>
    exact ⟨(ih.history.next (.hardware op.gap)).next
      (.manual op.bound (op.valid pos) op.free),ih.clock,ih.resources,ih.gate,ih.sleeping⟩
  | halt _ _ stopped stop ih =>
    exact ⟨.next ih.history (.shutdown stop),.service ih.clock _,
      .next ih.resources (.shutdown stopped),by simp [Shared.quiet,ready],ih.sleeping⟩

/- The attachment can gate interrupts around a bounded drain. The lock
covers the entire sequence. Use the fault bit *after* the last pop.
A level line has no attachment operations, even with a capture provider. -/
inductive IRQAction where
  | mask | service | rearm
  deriving DecidableEq

def irqActions (controlled ready bad : Bool) : List IRQAction :=
  if controlled then
    [.mask, .service] ++ (if ready && !bad then [.rearm] else [])
  else [.service]

theorem Session.rearm (x : Session d period p b) (controlled : Bool) :
    IRQAction.rearm ∈ irqActions controlled b.ram.ready b.ram.bad ↔
      controlled ∧ Stage.ready.level ≤ b.life.stage.level ∧
      b.life.halted = false ∧ b.ram.bad = false := by
  rw [x.invariant.gate]
  cases controlled <;> simp [irqActions, ready, and_assoc]

theorem Session.safe (x : Session d period p b) (pos : 0 < period) :
    (b.hw.resetSeen = false → Agree d b.hw b.ram.cfg ∧ Owned d b.hw b.ram.cfg b.ram.reserved) ∧
    Honest d period b.hw b.job ∧
    (b.job ≠ none → Stage.mapped.level ≤ b.life.stage.level) ∧
    (b.life.halted → b.ram.ready = false ∧ b.life.users .work = 0) ∧
    (∀ c, 0 < b.life.users c → Stage.clock.level ≤ b.life.stage.level) := by
  have h := x.invariant
  exact ⟨(h.history.safe pos).1.agree,(h.history.histogram pos).2,
    fun live => (h.resources.live _ (h.sleeping live)).1,
    fun off => ⟨h.gate.trans (h.resources.quiet off).2.2,(h.resources.quiet off).1⟩,
    fun c active => (h.resources.live c active).2.1⟩

theorem Lifetime.Event.crossing {x y : Life} (e : Lifetime.Event x y)
    (separate : x.stage = .clock → Stage.clock.level ≤ y.stage.level)
    (below : y.stage.level < Stage.clock.level) :
    x.stage.level < Stage.clock.level := by
  have ne : x.stage ≠ .clock := fun eq => (Nat.not_le_of_lt below) (separate eq)
  have diff : x.stage.level ≠ Stage.clock.level := fun eq => ne (Stage.unique eq)
  cases e with
  | acquire _ _ _ order | release _ _ order _ => simp only at below; omega
  | _ => exact below

theorem Session.offline (x : Session d period p b)
    (low : b.life.stage.level < Stage.clock.level) : b.ram.enabled = 0 := by
  induction x with
  | probe => rfl
  | linux _ event _ gate ih => exact ih (event.crossing gate.2 low)
  | callback prev entered op _ =>
    have same := (op.project prev.invariant.history prev.invariant.clock).2.2.1
    rw [same] at low
    exact ((Nat.not_le_of_lt low) (prev.invariant.resources.live _ entered).2.1).elim
  | enableIRQ _ _ _ _ ih | outside _ _ ih | publish _ _ _ _ ih => exact ih low
  | unregister | halt => rfl

theorem Session.removed (x : Session d period p b) (pos : 0 < period)
    (low : b.life.stage.level < Stage.clock.level) :
    b.ram.enabled = 0 ∧ (∀ c, b.life.users c = 0) ∧ b.job = none ∧
    (b.hw.resetSeen = false → b.hw.enable = 0 ∧ (d.falling → b.hw.falling = 0)) := by
  have off := x.offline low
  have noUsers : ∀ c, b.life.users c = 0 := by
    intro c
    apply Nat.eq_zero_of_not_pos
    intro live
    exact Nat.not_le_of_lt low ((x.invariant.resources.live _ live).2.1)
  have done : b.job = none := by
    by_cases e : b.job = none
    · exact e
    · have live := x.invariant.sleeping e
      rw [noUsers] at live; contradiction
  refine ⟨off,noUsers,done,fun clean => ?_⟩
  have v := (x.invariant.history.safe pos).1
  have agree := (v.agree clean).1
  have bits (i : Nat) : b.ram.cfg.rise.getLsbD i = false ∧
      b.ram.cfg.fall.getLsbD i = false := by
    have e := congrArg (fun w : Word => w.getLsbD i) ((show b.ram.enabled = _ from v.1).symm.trans off)
    simpa using e
  constructor
  · apply BitVec.eq_of_getLsbD_eq
    intro i _; simp [(agree i).1,(bits i).1]
  · intro cap; apply BitVec.eq_of_getLsbD_eq
    intro i _; simp [(agree i).2 cap,(bits i).2]

end TsSpec.Driver
