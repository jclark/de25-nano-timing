import TsSpec.Tables

/-! Probe restores every default array before it starts any automatic
calibration. A calibration can time out and leave the engine busy, and a
busy engine refuses DEFAULT. In this order no channel depends on the
calibration of another, and a failed calibration does not stop the probe. -/
namespace TsSpec.Driver.Startup
open Bus Registers

variable {d : Device} {period : Nat}

def defaultWord (k : Nat) : Word := 0x800#32 ||| BitVec.ofNat 32 k

/-- The first pass, one complete DEFAULT for each channel. -/
def restore (d : Device) (b : State) (s : CalPort.State) : List Nat → State × CalPort.State
  | [] => (b,s)
  | k :: ks =>
    let r := CalPort.execute d b s (defaultWord k) none true
    restore d r.1 r.2 ks

theorem busy_refuses (b : State) (s : CalPort.State) (cmd : Word) (hist : Option (List Nat))
    (live : Bool) (busy : b.cal.busy) : CalPort.execute d b s cmd hist live = (b,s) := by
  simp [CalPort.execute,busy]

private theorem word (k : Nat) (h : k < 32) :
    defaultWord k &&& 0x1900 = 0x800 ∧ (defaultWord k).getLsbD 8 = false ∧
    (defaultWord k).getLsbD 11 ∧ ((defaultWord k).extractLsb' 0 5).toNat = k :=
  (by decide : ∀ f : Fin 32, defaultWord f.val &&& 0x1900 = 0x800 ∧
    (defaultWord f.val).getLsbD 8 = false ∧ (defaultWord f.val).getLsbD 11 ∧
    ((defaultWord f.val).extractLsb' 0 5).toNat = f.val) ⟨k,h⟩

theorem default_done (b : State) (s : CalPort.State) (k : Nat) (bound : k < d.channels)
    (wide : d.bins k < periodQ32 d.freq)
    (ready : b.ready) (free : b.cal.busy = false) (idle : (b.idle d).getLsbD k) :
    let r := CalPort.execute d b s (defaultWord k) none true
    r.1 = {b with cal := r.1.cal} ∧ r.1.cal.done ∧ r.1.cal.busy = false ∧
    r.2.active = (fun i => if i = k then (CalPort.reset d).active k else s.active i) ∧
    r.2.skew = s.skew := by
  obtain ⟨op,start,dflt,which⟩ := word k (Nat.lt_of_lt_of_le bound d.channelsOK.2)
  obtain ⟨len,order,range⟩ := equal_valid (d.bins k) wide
  have good : CalPort.valid (d.bins k) (periodQ32 d.freq) ((CalPort.reset d).active k) := by
    simp only [CalPort.valid,CalPort.reset,len,order,BEq.rfl,decide_true,Bool.and_self,
      Bool.true_and,List.all_eq_true,decide_eq_true_eq]
    exact range
  have cand : CalPort.candidate d s k (defaultWord k) none = some ((CalPort.reset d).active k) := by
    simp only [CalPort.candidate,start,dflt,Bool.false_eq_true,ite_false,ite_true]
  simp only [CalPort.execute,op,which,ready,free,idle,cand,CalPort.finish]
  simp [good,CalPort.stage,CHSEL]

/-- Every DEFAULT of the first pass is accepted, whatever values and
command results an earlier module left behind. -/
theorem restored (ks : List Nat) (b : State) (s : CalPort.State)
    (ok : ∀ k ∈ ks, k < d.channels ∧ d.bins k < periodQ32 d.freq ∧ (b.idle d).getLsbD k)
    (ready : b.ready) (free : b.cal.busy = false) :
    let r := restore d b s ks
    r.1 = {b with cal := r.1.cal} ∧ r.1.cal.busy = false ∧
    r.2.active = (fun i => if i ∈ ks then (CalPort.reset d).active i else s.active i) ∧
    r.2.skew = s.skew := by
  induction ks generalizing b s with
  | nil => simp [restore,free]
  | cons k ks ih =>
    obtain ⟨bound,wide,idle⟩ := ok k (by simp)
    obtain ⟨frame,_,free',active,skew⟩ := default_done b s k bound wide ready free idle
    simp only [restore]
    generalize CalPort.execute d b s (defaultWord k) none true = r at *
    have same : r.1.idle d = b.idle d := by rw [frame]; rfl
    have ready' : r.1.ready := by rw [frame]; exact ready
    obtain ⟨f,bz,a,sk⟩ := ih r.1 r.2
      (fun j mem => by rw [same]; exact ok j (by simp [mem])) ready' free'
    refine ⟨?_,bz,?_,sk.trans skew⟩
    · rw [f,frame]
    · rw [a,active]
      funext i
      by_cases e : i = k
      · subst i; by_cases mem : k ∈ ks <;> simp [mem]
      · simp [e]

theorem restored_tables (b : State) (s : CalPort.State) (m : Shared)
    (wide : ∀ k, k < d.channels → d.bins k < periodQ32 d.freq)
    (idle : ∀ k, k < d.channels → (b.idle d).getLsbD k)
    (ready : b.ready) (free : b.cal.busy = false) :
    Tables d (periodQ32 d.freq)
      {m with tables := (restore d b s (List.range d.channels)).2.active} := by
  intro k bound
  have x := (restored (List.range d.channels) b s
    (fun k mem => have h := List.mem_range.mp mem; ⟨h,wide k h,idle k h⟩) ready free).2.2.1
  simp only [x,List.mem_range,bound,ite_true]
  exact equal_valid _ (wide k bound)

/-- One START in the second pass, with its result. -/
inductive Attempt (d : Device) (period k : Nat) (s : State) (m : Shared) :
    State → Shared → CalResult → Prop where
  | refused {t n r} (op : Begin d m k true s t n r) (fail : r ≠ .pending) :
      Attempt d period k s m t n r
  | ran {a b t n o expired r cs ret} (op : Begin d m k true s a n .pending) (gap : During d a b)
      (seen : pollCal b d k period expired = .finish r cs)
      (last : EndCal d n k true b r cs t o ret) : Attempt d period k s m t o ret

/-- The second pass. The driver warns about a failure and goes on to the
next channel. It gives up only when the counter's clock has failed. -/
inductive Attempts (d : Device) (period : Nat) : List Nat → State → Shared → State → Shared → Prop where
  | done {s m} : Attempts d period [] s m s m
  | next {k ks s m t n u o r} (one : Attempt d period k s m t n r) (good : n.bad = false)
      (rest : Attempts d period ks t n u o) : Attempts d period (k :: ks) s m u o
  | stop {k ks s m t n r} (one : Attempt d period k s m t n r) (bad : n.bad) :
      Attempts d period (k :: ks) s m t n

variable {s t : State} {m n : Shared} {k : Nat} {r : CalResult}

/-- A timeout, a busy engine or a bad histogram never marks the clock
failed, so none of them stops the probe. -/
theorem Attempt.continues (x : Attempt d period k s m t n r) (good : m.bad = false)
    (err : r ≠ .io) : n.bad = false := by
  have start {p a l q} (op : Begin d m k p s a l q) (e : q ≠ .io) : l.bad = false := by
    cases op with
    | reject | timeout => exact good
    | fault => contradiction
    | start => split <;> exact good
  cases x with
  | refused op => exact start op err
  | ran op _ _ last =>
    have g := start op (by simp)
    cases last with
    | stale | fault => contradiction
    | checked => exact g

theorem Attempt.sound (x : Attempt d period k s m t n r) (pos : 0 < period)
    (h : History d period s m none) (v : Tables d period m) :
    History d period t n none ∧ Tables d period n := by
  cases x with
  | refused op fail =>
    exact ⟨h.next (.refused op fail),fun j b => by simp only [op.tables]; exact v j b⟩
  | @ran _ _ _ l _ expired _ _ _ op gap seen last =>
    have h := ((h.next (.beginCal op)).next (.hardware gap)).next (.poll expired)
    rw [seen] at h
    refine ⟨h.next (.finish last),fun j b => ?_⟩
    have old : l.tables = m.tables := op.tables
    by_cases same : j = k
    · subst j
      by_cases e : n.tables k = l.tables k
      · simp only [TableOK,e,old]; exact v k b
      · exact (h.publish pos last e).2.2.2.2
    · have keep := (last.valid (h.safe pos).1).2.2.2.1 j same
      simp only [TableOK,keep,old]; exact v j b

/-- Whichever calibrations fail, every channel keeps a valid array and
no reservation is left, so the clock can be registered. -/
theorem Attempts.sound {ks} (x : Attempts d period ks s m t n) (pos : 0 < period)
    (h : History d period s m none) (v : Tables d period m) :
    History d period t n none ∧ Tables d period n ∧ n.reserved = 0 := by
  induction x with
  | done => exact ⟨h,v,(h.safe pos).2⟩
  | next one _ _ ih => obtain ⟨h,v⟩ := one.sound pos h v; exact ih h v
  | stop one _ => obtain ⟨h,v⟩ := one.sound pos h v; exact ⟨h,v,(h.safe pos).2⟩

end TsSpec.Driver.Startup
