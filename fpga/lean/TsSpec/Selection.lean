import TsSpec.CalPort
import TsSpec.Memory
import TsSpec.Missed

namespace TsSpec.Driver
open Bus Registers Memory

/-- Shared RAM as seen by the holder of the MCTC lock. The enabled
cache is kept separately so agreement with both edge masks is a goal. -/
structure Shared where
  cfg : Config
  enabled : Word := 0
  reserved : Word := 0
  ready : Bool := false
  bad : Bool := false
  tables : Nat → List Nat := fun _ => [] -- logical view of the active FPGA banks
  skew : Nat → Int := fun _ => 0

def Shared.port (m : Shared) : CalPort.State := {active := m.tables, skew := m.skew}

def Shared.setSkew (m : Shared) (k : Nat) (x : BitVec 64) :=
  {m with skew := fun i => if i = k then x.toInt else m.skew i}

def Shared.canSetSkew (m : Shared) (d : Device) (s : State) (k : Nat) :=
  k < d.channels ∧ m.ready ∧ !m.bad ∧ readStatus d s ∧
  !(m.reserved ||| m.enabled).getLsbD k ∧ !calBusy (read d s CAL).1 k ∧
  (read d s IDLE).1.getLsbD k

def Shared.Sane (m : Shared) := m.enabled = m.cfg.rise ||| m.cfg.fall

def Shared.Valid (m : Shared) (d : Device) (s : State) :=
  m.Sane ∧ (s.resetSeen = false → Run d s m.cfg m.reserved)

def Shared.off (m : Shared) (k : Nat) :=
  {m with cfg := m.cfg.off k, enabled := m.enabled &&& ~~~(1#32 <<< k)}

def Shared.fail (m : Shared) :=
  {m with cfg := {m.cfg with rise := 0, fall := 0}, enabled := 0, bad := true}

structure Request where
  on : Bool
  rising : Bool
  falling : Bool

def Request.up (q : Request) := q.rising || !q.falling

def matchesEdges (c : Config) (k : Nat) (q : Request) :=
  c.rise.getLsbD k == q.up && c.fall.getLsbD k == q.falling

/-- These observations are evaluated only along the branch that needs
them. STATUS and CAL are side-effect free and may see different states. -/
def inspect (d : Device) (m : Shared) (k : Nat) (q : Request) (s u : State) :=
  decideEnable (q.falling && !d.falling) q.on m.ready (!m.bad && readStatus d s)
    (m.reserved.getLsbD k) (calBusy (read d u CAL).1 k) (matchesEdges m.cfg k q) true true

def Shared.select (m : Shared) (k : Nat) (q : Request) (tick : BitVec 64) (miss : Word) :=
  {m with cfg := m.cfg.set k q.up q.falling tick miss, enabled := m.enabled ||| (1#32 <<< k)}

variable {d : Device} {s t u : State} {m n : Shared} {q : Request} {k : Nat}

theorem present (valid : k < d.channels) : d.mask.getLsbD k := by
  have small := Nat.lt_of_lt_of_le valid d.channelsOK.2
  simp [Device.mask, BitVec.getLsbD_ofNat, Nat.testBit_two_pow_sub_one, small, valid]

theorem Shared.Valid.gap (v : m.Valid d s) (gap : During d s t) : m.Valid d t :=
  ⟨v.1, fun clean => .gap (v.2 (gap.keeps clean).1) gap clean⟩

theorem Shared.Valid.localStep (v : m.Valid d s)
    (rise : t.enable = s.enable) (fall : t.falling = s.falling)
    (allow : t.allowed d = s.allowed d) (reset : t.resetSeen = s.resetSeen) :
    m.Valid d t :=
  ⟨v.1, fun clean => .localStep (v.2 (reset ▸ clean)) rise fall allow⟩

theorem Shared.Valid.snapshot {h : State} {resp : Response} (v : m.Valid d s)
    (shot : Snapshot d s h t resp) : m.Valid d t := by
  have next : m.Valid d (read d s NOW_LO resp).2 := by
    change m.Valid d (snapshotRead s resp).2
    unfold snapshotRead
    split <;> exact v.localStep rfl rfl rfl rfl
  exact (next.gap shot.high).gap shot.check

theorem Shared.Valid.agree (v : m.Valid d s) (clean : s.resetSeen = false) :
    Agree d s m.cfg ∧ Owned d s m.cfg m.reserved := (v.2 clean).invariant

def Grant (d : Device) (m n : Shared) (s : State) :=
  ∀ j, active n.cfg j → active m.cfg j ∨
    (j < d.channels ∧ ∃ origin a b c e f g h, Keeps d origin s ∧
      decideEnable a b c e (m.reserved.getLsbD j) (calBusy (read d origin CAL).1 j)
        f g h = .install)

theorem Shared.Valid.edges (v : m.Valid d s) (writes : Edges d s t n.cfg)
    (same : n.reserved = m.reserved) (sane : n.Sane) (grant : Grant d m n s) :
    n.Valid d t := by
  obtain ⟨b,g,w⟩ := writes.accepted
  refine ⟨sane, fun clean => ?_⟩
  rw [same]
  apply Run.masks ((v.gap g).2 (w.keeps clean).1) _ w clean
  intro j on
  rcases grant j on with old | ⟨valid,o,a,b,c,e,f,h,i,keep,ok⟩
  · exact .inl old
  · exact .inr ⟨valid,present valid,o,a,b,c,e,f,h,i,keep.trans g.keeps,ok⟩

theorem Shared.Valid.off (v : m.Valid d s) (w : Edges d s t (m.off k).cfg) :
    (m.off k).Valid d t := by
  apply v.edges w rfl
  · simp only [Shared.Sane, Shared.off, Config.off]
    rw [show m.enabled = _ from v.1]
    exact BitVec.and_or_distrib_right
  · intro j on
    left
    simp [active, Shared.off, Config.off] at *
    grind

theorem elsewhere {j : Nat} (ne : j ≠ k) : (1#32 <<< k).getLsbD j = false := by
  simp [BitVec.getLsbD_shiftLeft]; omega

theorem Shared.Valid.install (v : (m.off k).Valid d s)
    (ok : inspect d m k q u t = .install) (valid : k < d.channels)
    (keep : Keeps d t s) {f : State} {tick : BitVec 64} {miss : Word}
    (writes : Edges d s f (m.select k q tick miss).cfg) (old : m.Sane) :
    (m.select k q tick miss).Valid d f := by
  apply v.edges writes rfl
  · simp only [Shared.Sane, Shared.select, Config.set, Config.off]
    rw [show m.enabled = _ from old]
    have both : q.up || q.falling := by simp [Request.up]; grind
    apply BitVec.eq_of_getLsbD_eq
    intro j lt
    cases up : q.up <;> cases down : q.falling <;>
      simp only [BitVec.getLsbD_or,BitVec.getLsbD_and, BitVec.getLsbD_not,lt] <;> grind
  · intro j on
    by_cases eq : j = k
    · subst j
      right
      exact ⟨valid,t,_,_,_,_,_,true,true,keep,ok⟩
    · left
      simp only [Shared.select, Config.set, active] at on
      simp only [Shared.off, active]
      cases up : q.up <;> cases down : q.falling <;> simpa [up,down,elsewhere eq] using on

/-- A new fault shuts off input masks and, if present, the output. -/
structure Stop (d : Device) (m : Shared) (s t : State) : Prop where
  writes : ∃ a, Edges d s a m.fail.cfg ∧
    (if d.perout then Store d a PEROUT 0 STATUS t else a = t)

theorem Stop.valid (h : Stop d m s t) (v : m.Valid d s) : m.fail.Valid d t := by
  obtain ⟨a,w,last⟩ := h.writes
  have x : m.fail.Valid d a := v.edges w rfl (by simp [Shared.Sane,Shared.fail])
    (by intro j on; simp [Shared.fail,active] at on)
  split at last
  · obtain ⟨b,g,f⟩ := Store.split last (by decide) (by decide)
    have y : m.fail.Valid d (write d b PEROUT 0).2 := by
      cases cap : d.perout <;>
        simp only [write,controls,List.mem_cons,
          or_true, true_or, ite_true, update, cap, Bool.false_eq_true,ite_false]
      all_goals first | exact x.gap g | exact (x.gap g).localStep rfl rfl rfl rfl
    exact y.gap f
  · exact last ▸ x

/-- The successful arm of the locked operation. Witnesses are acceptance
states, except for the first two issue states. -/
structure Capture (d : Device) (m : Shared) (k : Nat) (q : Request)
    (s t : State) (n : Shared) where
  idle : State
  offState : State
  missed : State
  low : State
  high : State
  check : State
  issueOn : State
  response : Response
  off : Edges d s offState (m.off k).cfg
  poll : Poll d k offState idle true
  gap : During d (read d idle IDLE).2 missed
  sample : During d (read d missed (MISSED + 4*(k/4))).2 low
  snapshot : Snapshot d low high check response
  good : readStatus d check
  before : During d (read d check STATUS).2 issueOn
  update : n = m.select k q (now d low high response) (missedWord d missed k {})
  writes : Edges d issueOn t n.cfg

theorem Capture.change (x : Capture d m k q s t n)
    (boundary : Nat) (clock : boundary ≤ x.response.tick.toNat) :
    ∃ b, During d s b ∧ Change d m.cfg k q.up q.falling b t n.cfg
      (some (x.idle,⟨boundary,x.response.tick,clock⟩)) := by
  obtain ⟨b,g,w⟩ := x.off.accepted
  obtain ⟨a,h,y⟩ := x.writes.accepted
  have e := congrArg Shared.cfg x.update
  rw [e] at y ⊢
  exact ⟨b,g,.success w x.poll x.gap x.sample x.snapshot x.good
    (boundary := boundary) clock (x.before.join h) y⟩

theorem Capture.valid (x : Capture d m k q s t n) (v : m.Valid d s)
    (ok : inspect d m k q u s = .install) (valid : k < d.channels) : n.Valid d t := by
  have sample := x.sample
  rw [read_frame _ _ _ _ (by unfold MISSED EVT; omega) (by unfold MISSED NOW_LO; omega)] at sample
  have g := (x.poll.result.1.join (t := x.idle) x.gap).join sample
  obtain ⟨b,start,off⟩ := x.off.accepted
  have keep := start.keeps.trans (off.keeps.trans (g.keeps.trans
    (x.snapshot.keeps.trans x.before.keeps)))
  have last := (((v.off x.off).gap g).snapshot x.snapshot).gap x.before
  have y := x.writes
  rw [congrArg Shared.cfg x.update] at y
  rw [x.update]
  exact last.install ok valid keep y v.1

/-- One external timestamp invocation. A cache hit still goes through
the reservation checks. Already bad clocks do not repeat fault shutdown. -/
inductive Enable (d : Device) (m : Shared) (k : Nat) (q : Request) (s : State) :
    State → Shared → Decision → Prop where
  | noWrite {a r} (gap : During d s a) (test : inspect d m k q s a = r)
      (skip : r = .unsupported ∨ r = .waitReady ∨ r = .busy ∨ r = .unchanged ∨
        r = .fault ∧ m.bad) : Enable d m k q s a m r
  | fault {a t : State} (gap : During d s a) (test : inspect d m k q s a = .fault)
      (fresh : m.bad = false) (stop : Stop d m a t) : Enable d m k q s t m.fail .fault
  | disable {t : State} (test : inspect d m k q s s = .disable)
      (off : Edges d s t (m.off k).cfg) : Enable d m k q s t (m.off k) .disable
  | timeout {a b t : State} (gap : During d s a) (test : inspect d m k q s a = .install)
      (off : Edges d a b (m.off k).cfg) (poll : Poll d k b t false) :
      Enable d m k q s t (m.off k) .timeout
  | failed {a b i j l h u t : State} {r : Response} (gap : During d s a) (test : inspect d m k q s a = .install)
      (off : Edges d a b (m.off k).cfg) (poll : Poll d k b i true)
      (idle : During d (read d i IDLE).2 j)
      (sample : During d (read d j (MISSED + 4*(k/4))).2 l)
      (snap : Snapshot d l h u r) (bad : readStatus d u = false)
      (stop : Stop d (m.off k) u t) :
      Enable d m k q s t (m.off k).fail .snapshotFault
  | success {a t : State} {n : Shared} (gap : During d s a) (test : inspect d m k q s a = .install)
      (seq : Capture d m k q a t n) : Enable d m k q s t n .install

variable {r : Decision}

theorem Enable.valid (x : Enable d m k q s t n r) (v : m.Valid d s)
    (bound : k < d.channels) : n.Valid d t := by
  cases x with
  | noWrite gap => exact v.gap gap
  | fault gap _ _ stop => exact stop.valid (v.gap gap)
  | disable _ w => exact v.off w
  | timeout gap _ w poll => exact ((v.gap gap).off w).gap poll.result.1
  | failed gap _ w poll idle sample snap _ stop =>
    rw [read_frame _ _ _ _ (by unfold MISSED EVT; omega) (by unfold MISSED NOW_LO; omega)] at sample
    exact stop.valid ((((v.gap gap).off w).gap
      ((poll.result.1.join idle).join sample)).snapshot snap)
  | success gap test seq => exact seq.valid (v.gap gap) test bound

theorem Enable.reservation (x : Enable d m k q s t n r) : n.reserved = m.reserved := by
  cases x with
  | success _ _ seq => rw [seq.update]; rfl
  | _ => rfl

def Decision.errno : Decision → Int
  | .unsupported => -95
  | .waitReady => -11
  | .fault | .snapshotFault => -5
  | .busy => -16
  | .timeout => -110
  | .disable | .unchanged | .install => 0

theorem Enable.success_masks (x : Enable d m k q s t n r) (v : m.Valid d s)
    (bound : k < d.channels) (ok : r.errno = 0) (clean : t.resetSeen = false) :
    t.enable.getLsbD k = (q.on && q.up) ∧
    (d.falling → t.falling.getLsbD k = (q.on && q.falling)) := by
  have a := ((x.valid v bound).agree clean).1 k
  suffices e : n.cfg.rise.getLsbD k = (q.on && q.up) ∧
      n.cfg.fall.getLsbD k = (q.on && q.falling) from
    ⟨a.1.trans e.1, fun cap => (a.2 cap).trans e.2⟩
  have small := Nat.lt_of_lt_of_le bound d.channelsOK.2
  cases x with
  | noWrite _ test skip =>
    rcases skip with rfl|rfl|rfl|rfl|⟨rfl,_⟩ <;> try contradiction
    unfold inspect decideEnable at test
    simp [matchesEdges] at test
    grind
  | disable test _ =>
    have off : q.on = false := by unfold inspect decideEnable at test; grind
    simp [Shared.off, Config.off, off, small]
  | success _ test seq =>
    have on : q.on := by unfold inspect decideEnable at test; grind
    rw [seq.update]
    cases up : q.up <;> cases down : q.falling <;>
      simp [Shared.select,Config.set,Config.off,on,up,down,small]
  | _ => contradiction

theorem Enable.reports {entry final : State} {count : Nat} {out : List Event.Event}
    (x : Enable d m k q s t n .install) (bound : k < d.channels)
    (drain : irq d n.cfg n.bad entry final count out) :
    (∃ a, ∃ seq : Capture d m k q a t n, During d s a ∧ n.cfg.missed k = seq.missed.missed k) ∧
    ∀ e ∈ out, e.header.channel = k →
      (if e.header.falling then q.falling else q.up) ∧ n.cfg.since k ≤ e.tick := by
  cases x with
  | noWrite _ _ skip => simp at skip
  | success gap _ seq =>
    obtain ⟨b,_,change⟩ := seq.change 0 (Nat.zero_le _)
    constructor
    · refine ⟨_,seq,gap,?_⟩
      rw [congrArg Shared.cfg seq.update]
      simpa [Shared.select, Config.set] using byte_read d seq.missed k bound {}
    · intro e sent ch
      have good := (irq_after_change change bound drain).2.2 e sent ch
      have tick := (change.installed (Nat.lt_of_lt_of_le bound d.channelsOK.2)).1
      have since := congrArg Accounting.Selection.since tick
      exact ⟨good.1, by change n.cfg.since k = seq.response.tick at since
                        rw [since]; exact good.2.1⟩

end TsSpec.Driver
