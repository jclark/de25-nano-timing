import TsSpec.Micro.Activity

/-! The joint invariant connects configuration, synchronous reset, and
the interface guarantees over successive edges of the flattened design. -/
namespace TsSpec.Micro.Integrated

abbrev Sources := Nat → Bus.Source

def Invariant (s : State) (src : Sources) :=
  System.valid (shared s) ∧ System.ordered (shared s) ∧ System.Tracked (shared s) src

def advance (s : State) (src : Sources) (h : System.History) (i : Input) (e : Edges) :=
  System.advance (shared s) h src i.p e

theorem start (s : State) (h : System.History) (i : Input) (f : Bool)
    (init : initial s) (low : i.resetN = false) :
    Invariant (step s ⟨f,true⟩ i) (advance s (fun _ => {}) h i ⟨f,true⟩) := by
  unfold Invariant
  rw [consistent]
  obtain ⟨valid, order⟩ := cold_reset s i f init low
  refine ⟨valid, order, ?_⟩
  have track : System.Tracked (shared s) (fun _ => {}) := by
    obtain ⟨_, ⟨zero,_⟩, _, _, pulse, left, right⟩ := init
    refine ⟨Periodic.configured _ pulse, by simp [Bus.Source.Sound], ?_⟩
    intro k bound
    change k < 2 at bound
    change Capture.Tracks _ (s.fifo.ack.getLsbD k) _ _
    rw [zero]
    rcases (show k = 0 ∨ k = 1 by omega) with rfl | rfl
    · exact Capture.configured _ _ left
    · exact Capture.configured _ _ right
  have t := System.track_step (shared s) _ h i.p (command i) ⟨f,true⟩ i.resetN track
  exact ⟨t.pulse, t.sound, t.track⟩

theorem preserves_on_reset (s : State) (src : Sources) (h : System.History) (i : Input) (e : Edges)
    (inv : Invariant s src) (ack : s.reg.received.last ≠ s.reg.done → s.reg.received.last = s.reg.request)
    (hold : i.resetN → s.snap.busy → (command i).read Registers.NOW_LO) :
    Invariant (step s e i) (advance s src h i e) := by
  unfold Invariant
  rw [consistent]
  obtain ⟨valid, order, track⟩ := inv
  have t := System.track_step _ _ h i.p (command i) e i.resetN track
  refine ⟨?_, ?_, ⟨t.pulse, t.sound, t.track⟩⟩
  all_goals
    cases run : i.resetN
    · cases edge : e.sys
      · simp only [System.valid, System.ordered, step, System.step, Fabric.step, Ring.step,
          Calibration.step, Snapshot.step, edge, Bool.false_eq_true, ite_false,
          Bool.not_false, ite_true] at valid order ⊢ <;> assumption
      · have eq : e = ⟨e.fast,true⟩ := by cases e; simp_all
        rw [eq]
        have r := reset s i e.fast run ack
        first | exact r.1 | exact r.2.1
    · have r := System.preserves _ i.p _ e valid order ⟨ack, hold run⟩
      simp only [step, run]
      first | exact r.1 | exact r.2

theorem preserves (s : State) (src : Sources) (h : System.History) (i : Input) (e : Edges)
    (inv : Invariant s src) (law : System.follows (shared s) (command i)) :
    Invariant (step s e i) (advance s src h i e) :=
  preserves_on_reset s src h i e inv law.1 (fun _ => law.2)

open TsSpec.Registers

/-- Stalling a NOW read changes its internal handshake and timer but
has no effect on the projected bus state until the acceptance edge. -/
private theorem stalled (s : State) (p : System.Pins) (h : System.History)
    (a : System.Access) (f : Bool) (stall : Snapshot.stall s.snap (System.snapIn s a)) :
    System.view (System.step s p a ⟨f,true⟩) h =
    System.view (System.step s p ⟨0,false,a.value⟩ ⟨f,true⟩) h := by
  have n : a.read NOW_LO := (Bool.and_eq_true_iff.mp
    (Bool.and_eq_true_iff.mp stall).1).1
  have rd : a.wr = false := by simp [System.Access.read] at n; exact n.1
  have no : a.read EVT = false := by
    simp [System.Access.read, System.Access.sel] at n ⊢
    unfold NOW_LO at n
    unfold EVT
    omega
  have old : Snapshot.done s.snap = false ∧ Snapshot.expired s.snap = false := by
    unfold Snapshot.stall at stall
    bv_decide
  have eta (r : Fabric.State) : System.divs r = fun k =>
      (if k = 0 then r.dividers.extractLsb' 24 24 else
       if k = 1 then r.dividers.extractLsb' 0 24 else 0) := rfl
  simp only [System.view, System.step, System.wires, System.fifoIn, System.snapIn,
    System.calIn, System.pulseIn, System.Access.clear, System.Access.write,
    Fabric.step, Fabric.control, Fabric.clear, Fabric.write, Fabric.setDiv,
    Fabric.lostNow, Fabric.busy, Fabric.lock, eta, Snapshot.step, rd, no, old.1, old.2,
    show (⟨0,false,a.value⟩ : System.Access).read EVT = false by rfl,
    show (⟨0,false,a.value⟩ : System.Access).read NOW_LO = false by rfl,
    Bool.false_and, Bool.and_false, Bool.not_false, Bool.false_or, Bool.or_false,
    Bool.cond_false, Bool.cond_true, Bool.false_eq_true, ite_false, ite_true]

/-- No accepted transfer means exactly one autonomous update. -/
theorem between (s : State) (h : System.History) (i : Input) (f : Bool)
    (ok : System.valid (shared s)) (order : System.ordered (shared s))
    (run : i.resetN) (wait : i.active = false ∨
      Snapshot.stall s.snap (System.snapIn (shared s) i.a)) :
    let t := step s ⟨f,true⟩ i
    t.reg.valid = false ∧ System.view t h =
      (System.background (shared s) i.p f).advance false (System.view (shared s) h) := by
  constructor
  · rcases wait with idle | stall
    · simp [step, command, idle, noop, System.step, Fabric.step, System.wires]
    · cases active : i.active
      · simp [step, command, active, noop, System.step, Fabric.step, System.wires]
      · change Snapshot.stall (shared s).snap (System.snapIn (shared s) i.a) = true at stall
        simp [step, command, active, System.step, Fabric.step, System.wires, stall]
  · change System.view (System.step (shared s) i.p (command i) ⟨f,true⟩ i.resetN) _ = _
    rw [run]
    cases active : i.active
    · have next := System.next (shared s) i.p h noop f ok order (by rfl)
      simp only [command, active, Bool.false_eq_true, ite_false]
      exact next
    · have pending := wait.resolve_left (by simp [active])
      simp only [command, active, ite_true]
      rw [stalled (shared s) i.p h i.a f pending]
      exact System.next (shared s) i.p h ⟨0,false,i.a.value⟩ f ok order (by rfl)

/-- At every live system edge the very same legal background explains
the complete projected state, with or without an accepted transfer. -/
def Cycle (s : State) (src : Sources) (h : System.History) (i : Input) (f : Bool)
    : Prop :=
    let u := shared s
    let t := step s ⟨f,true⟩ i
    let b := System.view u h
    let x := System.background u i.p f
    let ref := if i.a.wr then Bus.write System.device b i.a.offset i.a.value
               else Bus.read System.device b i.a.offset (System.response u h i.a)
    x.Legal System.device b src ∧
    x.Sources System.device b 2 f true (fun k => Capture.sample k (System.captureIn u i.p k))
      src (advance s src h i ⟨f,true⟩) ∧
    t.reg.irq = (b.irq && (!b.queue.fifo.isEmpty || (b.pulse.ie && b.pulse.pend))) ∧
    if i.active && !Snapshot.stall u.snap (System.snapIn u i.a) then
      t.reg.valid = !i.a.wr ∧ (if i.a.wr then 0 else t.reg.result) = ref.1 ∧
      System.view t (System.remember h i.a t.reg.result) = x.advance i.a.clear ref.2
    else t.reg.valid = false ∧ System.view t h = x.advance false b

theorem cycle (s : State) (src : Sources) (h : System.History) (i : Input) (f : Bool)
    (inv : Invariant s src) (run : i.resetN) :
    Cycle s src h i f := by
  unfold Cycle
  obtain ⟨valid, order, track⟩ := inv
  refine ⟨System.background_legal _ _ _ _ _ track order,
    System.sources _ _ _ ⟨f,true⟩ _ track, ?_, ?_⟩
  · simp only [step, run]
    exact System.irq (shared s) i.p h (command i) f
  · split
    · rename_i accepted
      simp only [Bool.and_eq_true_iff, Bool.not_eq_true'] at accepted
      obtain ⟨v, w, _, next⟩ := implements_bus s i h f valid order run accepted.1 accepted.2
      exact ⟨v, w, next⟩
    · rename_i wait
      apply between s h i f valid order run
      change i.active = false ∨ Snapshot.stall (shared s).snap (System.snapIn (shared s) i.a)
      bv_decide

/-- Between system edges the only projected field that can move is
the divider phase. Enabled samples can still enter the holding slots. -/
theorem fast_only (s : State) (src : Sources) (h : System.History) (i : Input) (f : Bool)
    (inv : Invariant s src) :
    let u := shared s
    let b := System.view u h
    let x := System.background u i.p f
    x.Sources System.device b 2 f false (fun k => Capture.sample k (System.captureIn u i.p k))
      src (advance s src h i ⟨f,false⟩) ∧
    System.view (step s ⟨f,false⟩ i) h = {b with remaining := x.remaining} :=
  ⟨System.sources _ _ _ ⟨f,false⟩ _ inv.2.2, rfl⟩

end TsSpec.Micro.Integrated
