import TsSpec.Setup

/-! Mask ownership at driver lock boundaries. Software can still be reading
a histogram after BUSY clears, and BUSY can outlive the polling thread. -/
namespace TsSpec.Driver
open Bus Registers

inductive Decision where
  | unsupported | disable | waitReady | fault | busy | unchanged | timeout | snapshotFault | install
  deriving DecidableEq, Repr

/-- The input bits are also the index of the table exported for the C check. -/
def decideEnable (unsupported on ready healthy reserved busy same idle snapshotOK : Bool) :=
  if unsupported then Decision.unsupported
  else if !on then .disable
  else if !ready then .waitReady
  else if !healthy then .fault
  else if reserved || busy then .busy
  else if same then .unchanged
  else if !idle then .timeout
  else if !snapshotOK then .snapshotFault
  else .install

section
variable {d : Device} {s t : State} {c : Config} {r : Word} {k : Nat}

def active (c : Config) (k : Nat) := c.rise.getLsbD k || c.fall.getLsbD k

def Owned (d : Device) (s : State) (c : Config) (r : Word) :=
  ∀ k, active c k → r.getLsbD k = false ∧ (s.allowed d).getLsbD k

def Agree (d : Device) (s : State) (c : Config) :=
  ∀ k, s.enable.getLsbD k = c.rise.getLsbD k ∧
    (d.falling → s.falling.getLsbD k = c.fall.getLsbD k)

private theorem free_of_install {u on ready good reserved busy same idle snap : Bool}
    (ok : decideEnable u on ready good reserved busy same idle snap = .install) :
    reserved = false ∧ busy = false := by
  unfold decideEnable at ok
  split at ok <;> grind

theorem permission (bound : k < d.channels) (present : d.mask.getLsbD k)
    {u on ready good same idle snap : Bool}
    (ok : decideEnable u on ready good (r.getLsbD k) (calBusy (read d s CAL).1 k)
      same idle snap = .install) (g : During d s t) (clean : t.resetSeen = false) :
    r.getLsbD k = false ∧ (t.allowed d).getLsbD k := by
  have free := free_of_install ok
  exact ⟨free.1, g.allowed clean (cal_available bound present free.2)⟩

/-- Preserve permission between the guard and the final write. Work
backwards from a clean boundary to exclude intervening resets. -/
def Keeps (d : Device) (s t : State) : Prop :=
  t.resetSeen = false → s.resetSeen = false ∧
    ∀ j, (s.allowed d).getLsbD j → (t.allowed d).getLsbD j

theorem Keeps.trans {v : State} (a : Keeps d s v) (b : Keeps d v t) : Keeps d s t := by
  intro clean
  obtain ⟨e,h⟩ := b clean
  obtain ⟨f,g⟩ := a e
  exact ⟨f, fun j on => h j (g j on)⟩

theorem During.keeps (g : During d s t) : Keeps d s t := by
  intro clean
  have sticky := g.frame.1
  exact ⟨by grind, fun _ => g.allowed clean⟩

theorem WriteEdges.keeps (w : WriteEdges d s t c) : Keeps d s t := by
  obtain ⟨m,x,y⟩ := w.writes
  apply Keeps.trans (v := m)
  · exact x.keeps
  · cases h : d.falling <;> simp only [h, ite_true, Bool.false_eq_true, ite_false] at y
    all_goals exact y.keeps

theorem Snapshot.keeps {h : State} {resp : Response} (x : Snapshot d s h t resp) :
    Keeps d s t := by
  have preserve : Keeps d s (read d s NOW_LO resp).2 := by
    change Keeps d s (snapshotRead s resp).2
    unfold snapshotRead
    split <;> exact fun e => ⟨e, fun _ on => on⟩
  exact preserve.trans (x.high.keeps.trans x.check.keeps)

/-- Discharge the permission premise of WriteEdges.applied for the
actual changed-selection transaction, including arbitrary failed IDLE
observations, posted write readbacks and intervening hardware steps. -/
theorem Change.applied {a : Config} {up down : Bool} {atIdle : State} {w : Interval}
    (change : Change d c k up down s t a (some (atIdle, w)))
    (bound : k < d.channels) (present : d.mask.getLsbD k)
    {u on ready good same idle snap : Bool}
    (ok : decideEnable u on ready good (r.getLsbD k) (calBusy (read d s CAL).1 k)
      same idle snap = .install) (clean : t.resetSeen = false) :
    t.enable.getLsbD k = up ∧ (d.falling → t.falling.getLsbD k = down) := by
  have sel := (change.installed (Nat.lt_of_lt_of_le bound d.channelsOK.2)).1
  cases change with
  | success off poll gap miss shot _ _ before writes =>
    rw [Bus.read_frame _ _ _ _ (by unfold MISSED EVT; omega) (by unfold MISSED NOW_LO; omega)] at miss
    have path := off.keeps.trans (poll.result.1.keeps.trans (gap.keeps.trans
      (miss.keeps.trans (shot.keeps.trans before.keeps))))
    have cleanBefore := (writes.keeps clean).1
    have free := permission bound present ok (.stop _) (path cleanBefore).1
    have installed := writes.applied clean ((path cleanBefore).2 k free.2)
    simp only [Config.selection, Accounting.Selection.mk.injEq] at sel
    exact ⟨installed.1.trans sel.1, fun cap => (installed.2 cap).trans sel.2.1⟩

/-- A whole-word write needs permission only on bits it sets. -/
theorem rewrite (w : WriteEdges d s t c) (clean : t.resetSeen = false)
    (own : Owned d s c r) : Agree d t c ∧ Owned d t c r := by
  obtain ⟨m, x, y⟩ := w.writes
  have seen : m.resetSeen = false := by
    cases h : d.falling <;> simp only [h, ite_true, Bool.false_eq_true, ite_false] at y
    all_goals
      cases e : m.resetSeen
      · rfl
      · have := y.frame.1 e
        simp [clean] at this
  have keep (j : Nat) (on : active c j) : (m.allowed d).getLsbD j :=
    x.allowed seen (own j on).2
  constructor
  · intro j
    by_cases on : active c j
    · exact w.applied clean (own j on).2
    simp [active] at on
    have first := (x.frame.2 seen).2.2.1
    change m.enable = c.rise &&& s.allowed d at first
    have last := y.frame.2 clean
    rw [last.2.2.1, last.2.2.2.1]
    cases h : d.falling
    · simp [first, on]
    · simp only [ite_true]
      change m.enable.getLsbD j = _ ∧
        (True → (if d.falling then c.fall &&& m.allowed d else 0).getLsbD j = _)
      simp [first, on, h]
  · intro j on
    refine ⟨(own j on).1, ?_⟩
    cases h : d.falling <;> simp only [h, ite_true, Bool.false_eq_true, ite_false] at y
    all_goals exact y.allowed clean (keep j on)

end

/-- One interval between CLEAR and a reset. A lock holder can write
unchanged bits, clear arbitrary bits, or set one newly authorised bit.
Other threads may take any number of steps while calibration sleeps. -/
inductive Run (d : Device) : State → Config → Word → Prop where
  | init (s : State) (c : Config) (zero : c.rise = 0 ∧ c.fall = 0) :
      Run d (write d (disable d s) CLEAR 1).2 c 0
  | gap {s t c r} (prev : Run d s c r) (g : During d s t) (clean : t.resetSeen = false) : Run d t c r
  | baseline {s c r} (prev : Run d s c r) (next : Nat → BitVec 8) :
      Run d s {c with missed := next} r
  | localStep {s t c r} (prev : Run d s c r)
      (rise : t.enable = s.enable) (fall : t.falling = s.falling)
      (allowed : t.allowed d = s.allowed d) : Run d t c r
  | reserve {s c} (prev : Run d s c 0) (ch : Nat) (off : active c ch = false)
      (valid : ch < 32) :
      Run d (write d s CAL (0x100#32 ||| BitVec.ofNat 32 ch)).2 c (1#32 <<< ch)
  | release {s c r} (prev : Run d s c r) : Run d s c 0
  | masks {s t c a r} (prev : Run d s c r)
      (guarded : ∀ j, active a j → active c j ∨
        (j < d.channels ∧ d.mask.getLsbD j ∧ ∃ origin u on ready good same idle snap,
          Keeps d origin s ∧
          decideEnable u on ready good (r.getLsbD j) (calBusy (read d origin CAL).1 j)
            same idle snap = .install))
      (writes : WriteEdges d s t a) (clean : t.resetSeen = false) : Run d t a r

theorem Run.invariant {d s c r} (run : Run d s c r) : Agree d s c ∧ Owned d s c r := by
  induction run with
  | init s c zero =>
    rw [disable_masks]
    constructor
    · intro k
      change (0#32).getLsbD k = _ ∧ (d.falling → (0#32).getLsbD k = _)
      simp [zero]
    · simp [Owned, active, zero]
  | gap _ g clean ih =>
    have f := g.frame.2 clean
    exact ⟨by simpa [Agree, f.2.2.1, f.2.2.2.1] using ih.1,
      fun j on => ⟨(ih.2 j on).1, g.allowed clean (ih.2 j on).2⟩⟩
  | baseline _ _ ih => exact ih
  | localStep _ rise fall allowed ih =>
    simpa only [Agree, Owned, rise, fall, allowed] using ih
  | release _ ih => exact ⟨ih.1, fun j on => ⟨by simp, (ih.2 j on).2⟩⟩
  | @reserve s c _ ch off valid ih =>
    have ix : ((0x100#32 ||| BitVec.ofNat 32 ch).extractLsb' 0 5).toNat = ch := by
      have low (x : Word) : (0x100#32 ||| x).extractLsb' 0 5 = x.extractLsb' 0 5 := by
        rw [BitVec.extractLsb'_or, show (0x100#32).extractLsb' 0 5 = 0 from rfl]
        simp
      rw [low]; simp [BitVec.toNat_ofNat]; omega
    rw [start_guard, ix]
    constructor
    · split <;> exact ih.1
    · intro j on
      have ne : j ≠ ch := by grind
      have small : j < 32 := by
        by_cases h : j < 32
        · exact h
        · have ge := Nat.le_of_not_lt h
          simp only [active, BitVec.getLsbD_of_ge _ _ ge, Bool.or_self] at on
          contradiction
      have ok := (ih.2 j on).2
      have bit : (1#32 <<< ch).getLsbD j = false := by
        simp [BitVec.getLsbD_shiftLeft]; omega
      refine ⟨bit, ?_⟩
      split
      · unfold State.allowed at ok
        split at ok <;> simp_all [State.allowed] <;> omega
      · exact ok
  | @masks s t c a r _ guards w clean ih =>
    apply rewrite w clean
    intro j on
    rcases guards j on with old | ⟨bound, present, _, _, _, _, _, _, _, _, keep, ok⟩
    · exact ih.2 j old
    · have free := free_of_install ok
      exact ⟨free.1, (keep (w.keeps clean).1).2 j (cal_available bound present free.2)⟩

end TsSpec.Driver
