import TsSpec.Selection

/-! Calibration is the only writer of CAL during service. Its owner
can outlive the hardware burst, and the burst can outlive its owner. -/
namespace TsSpec.Driver
open Bus Registers Memory

inductive CalResult where
  | unsupported | busy | timeout | io | pending | invalid | success
  deriving DecidableEq

def Shared.hold (m : Shared) (k : Nat) := {m with reserved := 1#32 <<< k}
def Shared.release (m : Shared) := {m with reserved := 0}

/-- The CAL read is needed only after the software tests pass. -/
def eligible (d : Device) (m : Shared) (k : Nat) (probing : Bool) (s a : State) :=
  if !d.canCal k then CalResult.unsupported
  else if (!probing && !m.ready) || m.bad || !readStatus d s then .io
  else if m.reserved != 0 || m.enabled.getLsbD k || (read d a CAL).1.getLsbD 9 then .busy
  else .pending

def startWord (k : Nat) := 0x100#32 ||| BitVec.ofNat 32 k

/-- One locked entry. The CAL read after START drains the posted write.
An unconfirmed START leaves no software owner. -/
inductive Begin (d : Device) (m : Shared) (k : Nat) (probing : Bool) (s : State) :
    State → Shared → CalResult → Prop where
  | reject {a r} (g : During d s a) (test : eligible d m k probing s a = r)
      (skip : r = .unsupported ∨ r = .busy ∨ r = .io ∧ (m.bad ∨ (!probing ∧ !m.ready))) :
      Begin d m k probing s a m r
  | fault {t : State} (cap : d.canCal k) (live : probing || m.ready) (fresh : !m.bad)
      (err : !readStatus d s) (stop : Stop d m s t) : Begin d m k probing s t m.fail .io
  | timeout {a t : State} (g : During d s a) (test : eligible d m k probing s a = .pending)
      (poll : Poll d k a t false) : Begin d m k probing s t m .timeout
  | start {a b t : State} (g : During d s a) (test : eligible d m k probing s a = .pending)
      (poll : Poll d k a b true) (post : Store d b CAL (startWord k) CAL t) :
      Begin d m k probing s t
        (if Setup.confirmed (read d t CAL).1 k then m.hold k else m)
        (if Setup.confirmed (read d t CAL).1 k then .pending else .io)

variable {d : Device} {s t a : State} {m n : Shared} {k : Nat} {p : Bool} {r : CalResult}

theorem eligible.free (h : eligible d m k p s a = .pending) :
    m.reserved = 0 ∧ m.enabled.getLsbD k = false ∧ k < d.channels ∧
      (read d a CAL).1.getLsbD 9 = false := by
  unfold eligible at h
  simp [Device.canCal] at h
  grind

theorem Shared.Valid.release (v : m.Valid d s) : m.release.Valid d s :=
  ⟨v.1, fun clean => .release (v.2 clean)⟩

theorem Begin.valid (h : Begin d m k p s t n r) (v : m.Valid d s) : n.Valid d t := by
  cases h with
  | reject g => exact v.gap g
  | fault _ _ _ _ stop => exact stop.valid v
  | timeout g _ poll => exact (v.gap g).gap poll.result.1
  | start g test poll post =>
    obtain ⟨e,off,bound,_⟩ := eligible.free test
    obtain ⟨b,before,after⟩ := post.split (by decide) (by decide)
    have x := ((v.gap g).gap poll.result.1).gap before
    have idle : active m.cfg k = false := by
      rw [show m.enabled = _ from v.1] at off
      simpa [active] using off
    have y : (m.hold k).Valid d (write d b CAL (startWord k)).2 := by
      refine ⟨v.1, fun clean => ?_⟩
      have reset : b.resetSeen = false := by
        rw [start_guard] at clean
        split at clean <;> exact clean
      have prev := x.2 reset
      rw [e] at prev
      exact .reserve prev k idle (Nat.lt_of_lt_of_le bound d.channelsOK.2)
    split
    · exact y.gap after
    · have same : (m.hold k).release = m := by simp [Shared.hold,Shared.release,← e]
      exact same ▸ (y.gap after).release

theorem Begin.owner (h : Begin d m k p s t n r) :
    (r = .pending → m.reserved = 0 ∧ n.reserved = 1#32 <<< k ∧ k < d.channels ∧
      Setup.confirmed (read d t CAL).1 k) ∧ (r ≠ .pending → n.reserved = m.reserved) := by
  cases h with
  | reject _ _ skip => simp; grind
  | fault | timeout => simp [Shared.fail]
  | start _ test _ _ =>
    obtain ⟨e,_,b,_⟩ := eligible.free test
    split <;> simp_all [Shared.hold]

/-- Private state retained across sleeps. A pending readout owns the
histogram selector until it has sampled every bin or abandoned the job. -/
inductive Phase where
  | polling
  | selectBin (rev : List Nat)
  | readBin (rev : List Nat)
  | finish (result : CalResult) (centers : Option (List Nat))

structure JobState where
  channel : Nat
  probing : Bool
  phase : Phase

def pollCal (s : State) (d : Device) (k : Nat) (expired : Bool) : Phase :=
  let w := (read d s CAL).1
  if w.getLsbD 9 then if expired then .finish .timeout none else .polling
  else if Setup.finished w k then .selectBin [] else .finish .io none

def collect (d : Device) (s : State) (k period : Nat) (rev : List Nat) : Phase :=
  let hist := (read d s CAL_COUNT).1.toNat :: rev
  if hist.length < d.bins k then .selectBin hist
  else
    match Setup.binCenters period hist.reverse with
    | none => .finish .invalid none
    | some xs => .finish .success (some xs)

def commit (m : Shared) (k : Nat) (centers : Option (List Nat)) :=
  {m.release with tables := fun j => if j = k then centers.getD (m.tables j) else m.tables j}

theorem commit_none (m : Shared) (k : Nat) : commit m k none = m.release := by
  simp [commit, Shared.release]

inductive EndCal (d : Device) (m : Shared) (k : Nat) (probing : Bool) (s : State)
    (result : CalResult) (centers : Option (List Nat)) : State → Shared → CalResult → Prop where
  | stale (skip : (!probing ∧ !m.ready) ∨ m.bad) :
      EndCal d m k probing s result centers s m.release .io
  | fault {t : State} (live : probing || m.ready) (fresh : !m.bad)
      (err : !readStatus d s) (stop : Stop d m.release s t) :
      EndCal d m k probing s result centers t m.release.fail .io
  | checked (live : probing || m.ready) (fresh : !m.bad) (ok : readStatus d s) :
      EndCal d m k probing s result centers s (commit m k centers) result

theorem EndCal.valid {ret cs} (h : EndCal d m k p s r cs t n ret) (v : m.Valid d s) :
    n.Valid d t ∧ n.reserved = 0 ∧ (cs = none → n.tables = m.tables) ∧
    (∀ j, j ≠ k → n.tables j = m.tables j) ∧
    (n.tables k ≠ m.tables k → (p || m.ready) ∧ !m.bad ∧ readStatus d s ∧ cs = some (n.tables k)) := by
  cases h with
  | stale => exact ⟨v.release,rfl,fun _ => rfl,fun _ _ => rfl,fun ne => (ne rfl).elim⟩
  | fault _ _ _ stop =>
    exact ⟨stop.valid v.release,rfl,fun _ => rfl,fun _ _ => rfl,fun ne => (ne rfl).elim⟩
  | checked live fresh ok =>
    refine ⟨v.release,rfl,?_,?_,fun ne => ⟨live,fresh,ok,?_⟩⟩
    · intro e; simp [commit,e,Shared.release]
    · intro j diff; simp [commit,diff]
    · cases cs <;> simp_all [commit]

structure Halt (d : Device) (m : Shared) (s t : State) : Prop where
  writes : ∃ a, Store d s CTRL 0 STATUS a ∧ Stop d m a t

def Shared.quiet (m : Shared) := {m.fail with bad := m.bad, ready := false}

theorem Halt.valid (h : Halt d m s t) (v : m.Valid d s) : m.quiet.Valid d t := by
  obtain ⟨a,ctrl,stop⟩ := h.writes
  obtain ⟨b,g,f⟩ := ctrl.split (by decide) (by decide)
  exact stop.valid (((v.gap g).localStep (t := (write d b CTRL 0).2) rfl rfl rfl rfl).gap f)

end TsSpec.Driver
