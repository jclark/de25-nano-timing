import TsSpec.Progress
import TsSpec.ClockBus

/-! Locked driver transactions. The lock excludes other software
accesses, including CLEAR, but never prevents autonomous activity.
Time spent stalled before accepting NOW_LO belongs to the preceding gap. -/
namespace TsSpec.Driver
open Bus Registers

inductive During (d : Device) : State → State → Prop where
  | stop (s) : During d s s
  | next {s t} (x : Background) (src : Nat → Source) (ok : x.Legal d s src)
      (rest : During d (x.advance false s) t) : During d s t
  | reset {s t u} (sticky : u.resetSeen = true) (rest : During d u t) : During d s t

variable {d : Device} {s t : State}

theorem During.frame (g : During d s t) :
    (s.resetSeen → t.resetSeen) ∧ (t.resetSeen = false →
      t.snapshot = s.snapshot ∧ t.queue.latch = s.queue.latch ∧
      t.enable = s.enable ∧ t.falling = s.falling ∧
      (s.nowFailed → t.nowFailed) ∧ (s.lost → t.lost)) := by
  induction g with
  | stop => simp
  | next x src ok rest ih =>
    obtain ⟨r, h⟩ := ih
    refine ⟨r, fun clean => ?_⟩
    obtain ⟨a,b,c,e,f,l⟩ := h clean
    exact ⟨a,b,c,e,f,fun old => l (by simp [Background.advance, old])⟩
  | reset sticky rest ih =>
    have r := ih.1 sticky
    simp [r]

theorem During.healthy (g : During d s t) (h : Protocol.healthy t.status) :
    s.resetSeen = false ∧ s.nowFailed = false ∧ s.lost = false ∧
    t.snapshot = s.snapshot ∧ t.queue.latch = s.queue.latch := by
  rw [Protocol.status_ok] at h
  simp only [Bool.and_eq_true_iff, Bool.not_eq_true'] at h
  have f := g.frame
  obtain ⟨a,b,_,_,c,e⟩ := f.2 h.2
  exact ⟨by grind, by grind, by grind, a,b⟩

theorem During.join {u : State} (a : During d s t) (b : During d t u) :
    During d s u := by
  induction a with
  | stop => exact b
  | next x src ok _ ih => exact .next x src ok (ih b)
  | reset sticky _ ih => exact .reset sticky (ih b)

def readStatus (d : Device) (s : State) := Protocol.healthy (read d s STATUS).1

/-- A *successful* mctc_pop. Empty and failed reads take separate
branches below. Every data word is obtained through the offset decoder. -/
structure Record (d : Device) (s l h t : State) (r : Event.Event) : Prop where
  header : unpack (read d s EVT).1 = some r.header
  low : During d (read d s EVT).2 l
  high : During d (read d l EVT_LO).2 h
  status : During d (read d h EVT_HI).2 t
  good : readStatus d t
  tick : r.tick = (read d h EVT_HI).1 ++ (read d l EVT_LO).1

theorem Record.head {l h : State} {r : Event.Event} (got : Record d s l h t r)
    (valid : ∀ e ∈ s.queue.fifo, d.valid e) :
    ∃ xs, s.queue.fifo = r :: xs ∧ t.queue.latch = r.tick := by
  have good : Protocol.healthy t.status := got.good
  have hi := got.status.healthy good
  have lo := (During.join (t := h) got.high got.status).healthy good
  have all := (got.low.join (During.join (t := h) got.high got.status)).healthy good
  have latch : r.tick = (read d s EVT).2.queue.latch := by
    rw [got.tick]
    change h.queue.latch.extractLsb' 32 32 ++ l.queue.latch.extractLsb' 0 32 = (read d s EVT).2.queue.latch
    have a : t.queue.latch = h.queue.latch := hi.2.2.2.2
    have b : t.queue.latch = l.queue.latch := lo.2.2.2.2
    rw [← a, ← b, ← all.2.2.2.2]
    bv_decide
  have hdr := got.header
  change unpack (pack (Event.evt s.queue).1) = _ at hdr
  change r.tick = (Event.evt s.queue).2.latch at latch
  obtain ⟨q, eq⟩ : ∃ q, s.queue = q := ⟨_, rfl⟩
  rw [eq] at valid hdr latch ⊢
  cases q with
  | mk fifo old =>
    cases fifo with
    | nil => simp [Event.evt, pack, unpack] at hdr
    | cons e xs =>
      have v := valid e (by simp)
      change unpack (pack (some e.header)) = _ at hdr
      rw [Registers.header _ (Nat.lt_of_lt_of_le v.1 d.channelsOK.2)
        (Nat.lt_trans v.2 (Nat.lt_succ_of_le (d.binsOK _ v.1).2))] at hdr
      have same := Option.some.inj hdr
      change r.tick = e.tick at latch
      have st : t.queue.latch = (Event.evt s.queue).2.latch := all.2.2.2.2
      rw [eq] at st
      exact ⟨xs, by simp [show e = r by cases e; cases r; simp_all], st.trans latch.symm⟩

/-- Per-channel selection is changed under the same lock as the drain.
Ordinary channel changes preserve all unrelated shadow mask bits. -/
structure Config where
  rise : Word
  fall : Word
  since : Nat → BitVec 64
  missed : Nat → BitVec 8

def Config.off (c : Config) (k : Nat) : Config :=
  {c with rise := c.rise &&& ~~~((1 : Word) <<< k), fall := c.fall &&& ~~~((1 : Word) <<< k)}

def Config.set (c : Config) (k : Nat) (up down : Bool)
    (tick : BitVec 64) (miss : Word) : Config :=
  let a := c.off k
  { rise := a.rise ||| (bif up then (1 : Word) <<< k else 0)
    fall := a.fall ||| (bif down then (1 : Word) <<< k else 0)
    since := fun j => if j = k then tick else c.since j
    missed := fun j => if j = k then miss.extractLsb' (8 * (k % 4)) 8 else c.missed j }

def Config.selection (c : Config) (k : Nat) : Accounting.Selection :=
  ⟨c.rise.getLsbD k, c.fall.getLsbD k, c.since k⟩

structure WriteEdges (d : Device) (s t : State) (c : Config) : Prop where
  writes : ∃ m, During d (write d s ENABLE c.rise).2 m ∧
    During d (if d.falling then (write d m FALLING c.fall).2 else m) t

/-- Model successive poll reads. The CPU timeout bounds elapsed time
rather than imposing a fixed number of MMIO accesses. -/
inductive Poll (d : Device) (k : Nat) : State → State → Bool → Prop where
  | hit {s : State} (ok : (read d s IDLE).1.getLsbD k) : Poll d k s s true
  | timeout {s : State} (miss : (read d s IDLE).1.getLsbD k = false) : Poll d k s s false
  | again {s t u : State} {ok : Bool} (miss : (read d s IDLE).1.getLsbD k = false)
      (gap : During d (read d s IDLE).2 t) (rest : Poll d k t u ok) : Poll d k s u ok

theorem Poll.result {k : Nat} {ok : Bool} (p : Poll d k s t ok) :
    During d s t ∧ (t.idle d).getLsbD k = ok := by
  induction p with
  | hit h | timeout h => exact ⟨.stop _, h⟩
  | again _ gap _ ih => exact ⟨(During.join gap ih.1), ih.2⟩

structure Snapshot (d : Device) (s h t : State) (reply : Response) : Prop where
  high : During d (read d s NOW_LO reply).2 h
  check : During d (read d h NOW_HI).2 t

def now (d : Device) (s h : State) (reply : Response) :=
  (read d h NOW_HI).1 ++ (read d s NOW_LO reply).1

theorem Snapshot.success {h : State} {r : Response} (x : Snapshot d s h t r)
    (good : readStatus d t) :
    r.tag = s.serial ∧ r.elapsed < Job.snapshot.limit ∧ s.switching = false ∧
    now d s h r = r.tick := by
  have clean := (x.high.join (t := h) x.check).healthy good
  have valid : r.elapsed < 10000 ∧ r.tag = s.serial ∧ s.switching = false := by
    have ok := clean.2.1
    change (snapshotRead s r).2.nowFailed = false at ok
    unfold snapshotRead at ok
    split at ok
    · rename_i test
      simp at test
      exact ⟨test.2, test.1.2, test.1.1⟩
    · contradiction
  obtain ⟨time,tag,run⟩ := valid
  have a : h.snapshot = (read d s NOW_LO r).2.snapshot :=
    ((x.check.healthy good).2.2.2.1).symm.trans clean.2.2.2.1
  refine ⟨tag,time,run,?_⟩
  change h.snapshot.extractLsb' 32 32 ++ (read d s NOW_LO r).1 = r.tick
  rw [a]
  exact (Bus.now_ok d s r run tag time).1

def missedWord (d : Device) (s : State) (k : Nat) (m : Response) :=
  (read d s (MISSED + 4 * (k / 4)) m).1

/-- The changed-selection branch of mctc_enable. The caller has already
checked capabilities, device health and calibration exclusion. -/
inductive Change (d : Device) (c : Config) (k : Nat) (up down : Bool)
    (s : State) : State → Config → Option (State × Interval) → Prop where
  | timeout {p t} (off : WriteEdges d s p (c.off k)) (poll : Poll d k p t false) :
      Change d c k up down s t (c.off k) none
  | failed {p a b h t u m r} (off : WriteEdges d s p (c.off k)) (poll : Poll d k p a true)
      (gap : During d (read d a IDLE).2 b)
      (miss : During d (read d b (MISSED + 4 * (k / 4)) m).2 h)
      (snap : Snapshot d h t u r) (bad : readStatus d u = false) :
      Change d c k up down s u {c with rise := 0, fall := 0} none
  | success {p a b h t u v w m r} {boundary : Nat} (off : WriteEdges d s p (c.off k))
      (poll : Poll d k p a true) (gap : During d (read d a IDLE).2 b)
      (miss : During d (read d b (MISSED + 4 * (k / 4)) m).2 h)
      (snap : Snapshot d h t u r) (good : readStatus d u)
      (clock : boundary ≤ r.tick.toNat)
      (before : During d (read d u STATUS).2 v)
      (on : WriteEdges d v w (c.set k up down (now d h t r) (missedWord d b k m))) :
      Change d c k up down s w (c.set k up down (now d h t r) (missedWord d b k m))
        (some (a, ⟨boundary, r.tick, clock⟩))

theorem Change.installed {c c' : Config} {k : Nat} {up down : Bool} {w : Interval} {atIdle : State}
    (ok : Change d c k up down s t c' (some (atIdle, w))) (bound : k < 32) :
    c'.selection k = ⟨up, down, w.tick⟩ ∧
    (read d atIdle IDLE).1.getLsbD k ∧
      atIdle.enable.getLsbD k = false ∧ atIdle.falling.getLsbD k = false := by
  cases ok with
  | success off poll gap miss snap good clock before on =>
    constructor
    · have tick := (snap.success good).2.2.2
      simp [Config.selection, Config.set, Config.off, tick, bound]
      <;> cases up <;> cases down <;> simp
    · have idle := poll.result.2
      refine ⟨idle, ?_⟩
      simp [State.idle] at idle
      grind

theorem Change.failed_off {c c' : Config} {k : Nat} {up down : Bool}
    (bad : Change d c k up down s t c' none) (bound : k < 32) :
    c'.rise.getLsbD k = false ∧ c'.fall.getLsbD k = false := by
  cases bad <;> simp [Config.off, bound]

def report (d : Device) (c : Config) (bad : Bool) (r : Event.Event) :=
  !bad && decide (r.header.channel < d.channels) && Accounting.deliver (c.selection r.header.channel) r

/-- A failed status read invalidates every later report. The C driver
also turns off the masks on this path. Omitting those writes while bad
only enlarges the set of records it might discard. Timestamp conversion
can reject a good record for range reasons. -/
inductive Drain (d : Device) (c : Config) :
    Nat → Bool → State → State → Nat → List Event.Event → Bool → Prop where
  | limit {bad s} : Drain d c 0 bad s s 0 [] bad
  | empty {n bad s} (none : unpack (read d s EVT).1 = none) :
      Drain d c (n+1) bad s (read d s EVT).2 0 [] bad
  | fault {n bad s l h u v t count out failed}
      (someHeader : (read d s EVT).1.getLsbD 31)
      (low : During d (read d s EVT).2 l)
      (high : During d (read d l EVT_LO).2 h)
      (check : During d (read d h EVT_HI).2 u)
      (err : readStatus d u = false) (gap : During d (read d u STATUS).2 v)
      (rest : Drain d c n true v t count out failed) :
      Drain d c (n+1) bad s t (count+1) out failed
  | pop {n bad s l h u v t r count out failed} (converted : Bool)
      (readOK : Record d s l h u r)
      (valid : ∀ e ∈ s.queue.fifo, d.valid e)
      (gap : During d (read d u STATUS).2 v)
      (rest : Drain d c n bad v t count out failed) :
      Drain d c (n+1) bad s t (count+1)
        (if report d c bad r && converted then r :: out else out) failed

theorem Drain.sound {c : Config} {n bad count out failed}
    (run : Drain d c n bad s t count out failed) :
    count ≤ n ∧ out.length ≤ count ∧
    ∀ r ∈ out, report d c bad r ∧
      ∃ a b : State, ∃ xs, a.queue.fifo = r :: xs ∧ b.queue.latch = r.tick := by
  induction run with
  | limit | empty => simp
  | fault _ _ _ _ _ _ _ ih =>
    refine ⟨by omega, by omega, ?_⟩
    intro r mem
    have ok := (ih.2.2 r mem).1
    simp [report] at ok
  | @pop n bad a l h u v t r count out failed converted readOK valid _ _ ih =>
    obtain ⟨xs, head, latch⟩ := readOK.head valid
    split
    · rename_i sending
      refine ⟨by omega, by simp; omega, ?_⟩
      intro e mem
      rcases List.mem_cons.mp mem with rfl | tail
      · exact ⟨(Bool.and_eq_true_iff.mp sending).1, a, u, xs, head, latch⟩
      · exact ih.2.2 e tail
    · exact ⟨by omega, by omega, ih.2.2⟩

def drainLimit (depth : Nat) := min (2 * depth) 128

/-- The pre-drain STATUS check also runs on an empty interrupt.
Periodic output service is independent of the event latch. -/
def irqResult (d : Device) (c : Config) (bad : Bool) (entry t : State)
    (count : Nat) (out : List Event.Event) (failed : Bool) :=
  ∃ start, During d (read d entry STATUS).2 start ∧
    Drain d c (drainLimit d.depth) (bad || !readStatus d entry) start t count out failed

def irq (d : Device) (c : Config) (bad : Bool) (entry t : State)
    (count : Nat) (out : List Event.Event) :=
  ∃ failed, irqResult d c bad entry t count out failed

theorem irq_bound {c : Config} {count : Nat} {bad : Bool} {out : List Event.Event}
    (run : irq d c bad s t count out) : count ≤ 2 * d.depth ∧ count ≤ 128 := by
  obtain ⟨_,_,_,drain⟩ := run
  have limit := drain.sound.1
  unfold drainLimit at limit
  omega

theorem irq_after_change {c c' : Config} {k count : Nat} {up down bad : Bool}
    {w : Interval} {atIdle : State} {entry final : State} {out : List Event.Event}
    (change : Change d c k up down s t c' (some (atIdle, w))) (bound : k < d.channels)
    (run : irq d c' bad entry final count out) :
    count ≤ 2 * d.depth ∧ out.length ≤ count ∧
      ∀ r ∈ out, r.header.channel = k →
        (if r.header.falling then down else up) ∧ w.tick.toNat ≤ r.tick.toNat ∧ ¬w.old r := by
  obtain ⟨_,_,_,drain⟩ := run
  obtain ⟨fuel, len, good⟩ := drain.sound
  refine ⟨Nat.le_trans fuel (Nat.min_le_left ..), len, ?_⟩
  intro r sent ch
  have pass := (good r sent).1
  have sel := (change.installed (Nat.lt_of_lt_of_le bound d.channelsOK.2)).1
  have h := (Bool.and_eq_true_iff.mp pass).2
  rw [ch, sel] at h
  have ok := Bool.and_eq_true_iff.mp h
  have new : w.tick.toNat ≤ r.tick.toNat := of_decide_eq_true ok.2
  exact ⟨ok.1, new, fun old => Nat.not_lt_of_le new (w.earlier r old)⟩

theorem irq_off {c : Config} {k count : Nat} {bad : Bool} {out : List Event.Event}
    (off : c.rise.getLsbD k = false ∧ c.fall.getLsbD k = false)
    (run : irq d c bad s t count out) :
    ∀ r ∈ out, r.header.channel ≠ k := by
  obtain ⟨_,_,_,drain⟩ := run
  intro r mem eq
  have pass := (drain.sound.2.2 r mem).1
  simp [report, Accounting.deliver, Accounting.selected, Config.selection, eq, off.1, off.2] at pass

theorem irq_bad {c : Config} {count : Nat} {bad : Bool} {out : List Event.Event}
    (fault : bad || !readStatus d s) (run : irq d c bad s t count out) : out = [] := by
  obtain ⟨_,_,_,drain⟩ := run
  cases out with
  | nil => rfl
  | cons r xs =>
    have pass := (drain.sound.2.2 r (List.mem_cons_self ..)).1
    simp [report, fault] at pass

def calBusy (st : Word) (k : Nat) :=
  st.getLsbD 9 && st.extractLsb' 0 5 == BitVec.ofNat 5 k

/-- Even after a software timeout the hardware can still mask writes. -/
theorem cal_available {k : Nat} (bound : k < d.channels) (present : d.mask.getLsbD k)
    (free : calBusy (read d s CAL).1 k = false) : (s.allowed d).getLsbD k := by
  unfold calBusy at free
  rw [(cal_flags ..).1, (cal_flags ..).2.2] at free
  by_cases busy : s.cal.busy
  · have ne : k ≠ s.cal.channel := by
      intro eq
      simp [busy, eq] at free
    have size := d.channelsOK
    simp [State.allowed, busy, present, BitVec.getLsbD_shiftLeft]
    omega
  · simp [State.allowed, busy, present]

/-- Background activity may release a calibration reservation but
cannot acquire a new one while the lock is held. -/
theorem During.allowed {k : Nat} (g : During d s t) (clean : t.resetSeen = false)
    (ok : (s.allowed d).getLsbD k) : (t.allowed d).getLsbD k := by
  induction g with
  | stop => exact ok
  | next x _ _ _ ih =>
    apply ih clean
    cases done : x.calEnd
    · exact (by simpa only [Background.advance, Background.calibration, done,
                    Bool.false_eq_true, ite_false, State.allowed] using ok)
    · have present : d.mask.getLsbD k := by
        unfold State.allowed at ok
        split at ok
        · simp at ok; exact ok.1
        · exact ok
      simp [State.allowed, Background.advance, Background.calibration, done, present]
  | reset sticky rest _ =>
    have fault := rest.frame.1 sticky
    simp [clean] at fault

/-- The final hardware masks agree with the shadow bits for any
writable channel. If the device lacks falling capture only ENABLE is written. -/
theorem WriteEdges.applied {c : Config} {k : Nat} (w : WriteEdges d s t c)
    (clean : t.resetSeen = false) (allowed : (s.allowed d).getLsbD k) :
    t.enable.getLsbD k = c.rise.getLsbD k ∧
    (d.falling → t.falling.getLsbD k = c.fall.getLsbD k) := by
  obtain ⟨m, a, b⟩ := w.writes
  have last := b.frame.2 clean
  have seen : m.resetSeen = false := by
    cases cap : d.falling <;> simp only [cap, ite_true, Bool.false_eq_true, ite_false] at b
    all_goals
      cases v : m.resetSeen
      · rfl
      · have err := b.frame.1 v
        simp [clean] at err
  have first := (a.frame.2 seen).2.2.1
  have more := a.allowed (k := k) seen allowed
  change m.enable = c.rise &&& s.allowed d at first
  rw [last.2.2.1, last.2.2.2.1]
  cases cap : d.falling <;> simp only [ite_true, Bool.false_eq_true, ite_false]
  · simp [first, allowed]
  · change m.enable.getLsbD k = _ ∧
      (True → (if d.falling then c.fall &&& m.allowed d else 0).getLsbD k = _)
    simp [first, allowed, cap, more]

/-- The off branch does not need to empty the FIFO. A later IRQ may
still pop one of these records, but cannot report it. -/
theorem irq_after_disable {c : Config} {k count : Nat} {bad : Bool} {out : List Event.Event}
    {entry final : State} (off : WriteEdges d s t (c.off k))
    (bound : k < d.channels) (clean : t.resetSeen = false) (allowed : (s.allowed d).getLsbD k)
    (run : irq d (c.off k) bad entry final count out) :
    t.enable.getLsbD k = false ∧ (d.falling → t.falling.getLsbD k = false) ∧
    ∀ r ∈ out, r.header.channel ≠ k := by
  have clear : (c.off k).rise.getLsbD k = false ∧ (c.off k).fall.getLsbD k = false := by
    simp [Config.off, Nat.lt_of_lt_of_le bound d.channelsOK.2]
  have written := off.applied clean allowed
  rw [clear.1, clear.2] at written
  exact ⟨written.1, written.2, irq_off clear run⟩

end TsSpec.Driver
