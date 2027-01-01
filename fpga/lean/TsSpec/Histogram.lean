import TsSpec.Interleave

namespace TsSpec.Driver
open Bus Registers Memory

/-- Once the owner observes DONE without BUSY, neither the selected
histogram nor the selector can change behind its back before a reset. -/
structure Stable (s t : State) : Prop where
  reset : t.resetSeen = false → s.resetSeen = false
  selector : t.resetSeen = false → t.calbin = s.calbin
  channel : t.resetSeen = false → t.cal.channel = s.cal.channel
  frozen : t.resetSeen = false → s.cal.busy = false → t.cal = s.cal

variable {d : Device} {s t u : State} {m n : Shared} {k period : Nat}

theorem Stable.refl (s : State) : Stable s s := ⟨id,fun _ => rfl,fun _ => rfl,fun _ _ => rfl⟩

theorem Stable.trans (x : Stable s t) (y : Stable t u) : Stable s u := by
  refine ⟨fun e => x.reset (y.reset e),fun e => (y.selector e).trans (x.selector (y.reset e)),
    fun e => (y.channel e).trans (x.channel (y.reset e)),?_⟩
  intro e b
  have f := x.frozen (y.reset e) b
  exact (y.frozen e (by rw [f]; exact b)).trans f

theorem During.stable (g : During d s t) : Stable s t := by
  induction g with
  | stop => exact .refl _
  | reset sticky rest _ =>
    have err := rest.frame.1 sticky
    constructor <;> intro clean <;> grind
  | next x _ ok _ ih =>
    apply Stable.trans _ ih
    refine ⟨id,fun _ => rfl,?_,?_⟩
    · intro _; cases h : x.calEnd <;> simp [Background.advance,Background.calibration,h]
    intro _ busy
    have no : x.calEnd = false := by have := ok.calibration; grind
    simp [Background.advance, Background.calibration,no]

theorem Memory.Edges.stable {c : Config} (w : Edges d s t c) : Stable s t := by
  obtain ⟨b,g,⟨a,x,y⟩⟩ := w.accepted
  apply g.stable.trans
  have e : Stable b (write d b ENABLE c.rise).2 := ⟨id,fun _ => rfl,fun _ => rfl,fun _ _ => rfl⟩
  apply (e.trans x.stable).trans
  exact Stable.trans ⟨by split <;> exact id,by split <;> exact fun _ => rfl,
    by split <;> exact fun _ => rfl, by split <;> exact fun _ _ => rfl⟩ y.stable

theorem Stop.stable (h : Stop d m s t) : Stable s t := by
  obtain ⟨a,w,last⟩ := h.writes
  apply w.stable.trans
  split at last
  · obtain ⟨b,g,f⟩ := Store.split last (by decide) (by decide)
    apply g.stable.trans
    apply Stable.trans _ f.stable
    cases cap : d.perout <;>
      simp only [write, controls, List.mem_cons, or_true, true_or, ite_true, update, cap,
        Bool.false_eq_true, ite_false] <;> exact ⟨id, fun _ => rfl, fun _ => rfl, fun _ _ => rfl⟩
  · subst t; exact .refl _

theorem Halt.stable (h : Halt d m s t) : Stable s t := by
  obtain ⟨a,ctrl,stop⟩ := h.writes
  obtain ⟨b,g,f⟩ := ctrl.split (by decide) (by decide)
  exact g.stable.trans (Stable.trans (t := (write d b CTRL 0).2) ⟨id,fun _ => rfl,fun _ => rfl,fun _ _ => rfl⟩
    (f.stable.trans stop.stable))

theorem Snapshot.stable {h r} (x : Snapshot d s h t r) : Stable s t := by
  apply Stable.trans _ (x.high.stable.trans x.check.stable)
  change Stable s (snapshotRead s r).2
  unfold snapshotRead
  split <;> exact ⟨id,fun _ => rfl,fun _ => rfl,fun _ _ => rfl⟩

theorem Enable.stable {q r} (x : Enable d m k q s t n r) : Stable s t := by
  cases x with
  | noWrite g => exact g.stable
  | fault g _ _ stop => exact g.stable.trans stop.stable
  | disable _ w => exact w.stable
  | timeout g _ w poll => exact (g.stable.trans w.stable).trans poll.result.1.stable
  | failed g _ w poll idle sample shot _ stop =>
    rw [read_frame _ _ _ _ (by unfold MISSED EVT; omega) (by unfold MISSED NOW_LO; omega)] at sample
    exact ((((((g.stable.trans w.stable).trans poll.result.1.stable).trans idle.stable).trans
      sample.stable).trans shot.stable).trans stop.stable)
  | success g _ seq =>
    have sample := seq.sample
    rw [read_frame _ _ _ _ (by unfold MISSED EVT; omega) (by unfold MISSED NOW_LO; omega)] at sample
    exact (((((((g.stable.trans seq.off.stable).trans seq.poll.result.1.stable).trans
      seq.gap.stable).trans sample.stable).trans seq.snapshot.stable).trans seq.before.stable).trans
      seq.writes.stable)

theorem Begin.while_owned {p r} (x : Begin d m k p s t n r) (held : m.reserved ≠ 0) :
    Stable s t := by
  cases x with
  | reject g => exact g.stable
  | fault _ _ _ _ stop => exact stop.stable
  | timeout _ test | start _ test => exact (held (eligible.free test).1).elim

def Faithful (d : Device) (period : Nat) (s : State) (k : Nat) : Phase → Prop
  | .polling => True

  | .finish _ none => True
  | .finish _ (some ys) => s.cal.busy = false ∧ s.cal.done ∧ s.cal.channel = k ∧
      Setup.binCenters period (histogram s.cal (d.bins k)) = some ys

def Honest (d : Device) (period : Nat) (s : State) (j : Option JobState) :=
  s.resetSeen = false → ∀ task, j = some task → Faithful d period s task.channel task.phase

theorem Honest.move {j} (h : Honest d period s j) (stable : Stable s t) :
    Honest d period t j := by
  intro clean task eq
  have valid := h (stable.reset clean) task eq
  cases task with
  | mk k p ph =>
    cases ph with
    | polling => trivial

    | finish r cs =>
      cases cs with
      | none => trivial
      | some ys =>
        simp only [Faithful] at valid ⊢
        rwa [stable.frozen clean valid.1]

theorem Step.honest (x : Step d period s m j t n l) (o : Owner d period m j)
    (range : s.resetSeen = false → s.cal.channel < 32)
    (h : Honest d period s j) : Honest d period t l := by
  cases x with
  | hardware g | missed _ g => exact h.move g.stable
  | enable _ op => exact h.move op.stable
  | refused op _ =>
    by_cases zero : m.reserved = 0
    · simp [Honest,o.free zero]
    · exact h.move (op.while_owned zero)
  | beginCal => simp [Honest,Faithful]
  | @poll _ k _ expired =>
    intro clean task e
    cases e
    simp only [pollCal]
    split
    · split <;> trivial
    · rename_i idle
      split
      · rename_i done
        have b := o.2.1
        have small : k < 32 := Nat.lt_of_lt_of_le b d.channelsOK.2
        simp only [Setup.finished,(cal_flags ..).1,(cal_flags ..).2.1,(cal_flags ..).2.2,
          Bool.and_eq_true, Bool.not_eq_true',beq_iff_eq] at done
        have eq := congrArg BitVec.toNat done.2
        simp only [BitVec.toNat_ofNat] at eq
        have := range clean
        split
        · split
          · exact ⟨done.1.1,done.1.2,by omega,by assumption⟩
          · trivial
        · trivial
      · trivial

  | finish => simp [Honest]
  | skew | manual | ready => exact h
  | fault op | unregister op | shutdown op => exact h.move op.stable
  | service _ _ cal selector reset =>
    exact h.move ⟨fun e => reset ▸ e,fun _ => selector,fun _ => congrArg Bus.Calibration.channel cal,fun _ _ => cal⟩

def InRange (s : State) := s.resetSeen = false → s.cal.channel < 32

theorem Stable.range (g : Stable s t) (h : InRange s) : InRange t :=
  fun e => by rw [g.channel e]; exact h (g.reset e)

theorem Begin.range {p r} (op : Begin d m k p s t n r) (h : InRange s) : InRange t := by
  cases op with
  | reject g => exact g.stable.range h
  | fault _ _ _ _ stop => exact stop.stable.range h
  | timeout g _ poll => exact (g.join poll.result.1).stable.range h
  | start g _ poll post =>
    obtain ⟨b,before,after⟩ := post.split (by decide) (by decide)
    apply after.stable.range
    have prev := ((g.join poll.result.1).join before).stable.range h
    rw [start_guard]
    split
    · exact fun _ => (BitVec.extractLsb' 0 5 (startWord k)).isLt
    · exact prev

theorem Step.range (x : Step d period s m j t n l) (h : InRange s) : InRange t := by
  cases x with
  | hardware g | missed _ g => exact g.stable.range h
  | enable _ op => exact op.stable.range h
  | refused op _ | beginCal op => exact op.range h

  | finish op =>
    cases op with
    | fault _ _ _ st => exact st.stable.range h
    | _ => exact h
  | fault op | unregister op | shutdown op => exact op.stable.range h
  | service _ _ cal _ reset => intro e; rw [cal]; exact h (reset ▸ e)
  | _ => exact h

theorem History.histogram (h : History d period s m j) (pos : 0 < period) :
    InRange s ∧ Honest d period s j := by
  induction h with
  | init _ range _ _ _ _ _ => exact ⟨fun _ => range, by simp [Honest]⟩
  | next prev x ih => exact ⟨x.range ih.1, x.honest (prev.safe pos).2 ih.1 ih.2⟩

theorem History.publish {p r cs ret}
    (h : History d period s m (some ⟨k,p,.finish r cs⟩)) (pos : 0 < period)
    (op : EndCal d m k p s r cs t n ret) (changed : n.tables k ≠ m.tables k) :
    ret = .success ∧ readStatus d s ∧ s.cal.channel = k ∧
    Setup.binCenters period (Driver.histogram s.cal (d.bins k)) = some (n.tables k) ∧
    TableOK d k period (n.tables k) := by
  obtain ⟨v,_,_,ok⟩ := h.safe pos
  obtain ⟨_,_,health,eq⟩ := (op.valid v).2.2.2.2 changed
  have clean := (During.healthy (d := d) (.stop s) health).1
  have good := (h.histogram pos).2 clean _ rfl
  have success : ret = r := by
    cases op with
    | checked => rfl
    | _ => exact (changed rfl).elim
  subst cs
  exact ⟨success.trans ok.1,health,good.2.2.1,good.2.2.2,ok.2⟩

end TsSpec.Driver
