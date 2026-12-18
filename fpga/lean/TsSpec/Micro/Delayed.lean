import TsSpec.Micro.Cancel
import TsSpec.Micro.Disable
import TsSpec.Micro.Gray

/-! Alternative receiving decisions on the same pre-edge state as
Integrated.step. Only first stages differ. The registered read word
and projected post-state remain exactly the same on that edge. -/
namespace TsSpec.Micro.Delayed
open Integrated Crossing

structure Choices where
  event : Nat → Delay
  gray : Nat → Gray.Count
  mask : Nat → Delay
  ping : Delay
  now : Delay
  arm : Delay
  notice : Bool
  gate : Delay

/-- At each first-stage observation, rising and falling bits may be
taken independently or held. Source histories record these observations. -/
def observed (s : State) (d : Choices) : State :=
  let r := s.reg
  let rise := System.pair
    (bif (d.mask 0).outward then s.a.rising.first else r.enable.getLsbD 0)
    (bif (d.mask 1).outward then s.b.rising.first else r.enable.getLsbD 1)
  let fall := System.pair
    (bif (d.mask 0).returning then s.a.falling.first else r.falling.getLsbD 0)
    (bif (d.mask 1).returning then s.b.falling.first else r.falling.getLsbD 1)
  {s with reg := {r with enable := rise, falling := fall}}

def channel (s : State) (p : System.Pins) (e : Edges) (d : Choices)
    (k : Nat) (t : Capture.State) :=
  let c := System.lane s k
  let i := System.captureIn (observed s d) p k
  {t with
    rising := receive c.rising e.fast false i.rising
    falling := receive c.falling e.fast false i.falling
    ack := receive c.ack e.fast (d.event k).returning i.ack
    wireReq := receive c.wireReq e.sys (d.event k).outward c.request
    counts := if e.sys then c.counts.push (d.gray k) else c.counts
    outward := receive c.outward e.fast d.ping.outward c.ping
    inward := receive c.inward e.sys d.ping.returning c.pong}

def step (s : State) (e : Edges) (i : Input) (d : Choices) : State :=
  let t := Integrated.step s e i
  let u := shared s
  let a := command i
  {t with
    a := channel u i.p e d 0 t.a
    b := channel u i.p e d 1 t.b
    pulse := pulse s.pulse e {System.pulseIn u i.p a with resetN := i.resetN} d.arm d.notice
    snap := snapshot s.snap e {System.snapIn u a with resetN := i.resetN} d.now
    cal := {t.cal with
      gateFast := receive s.cal.gateFast e.fast d.gate.outward s.cal.gate
      ackSys := receive s.cal.ackSys e.sys d.gate.returning s.cal.ack}}

def inv (s : State) (src : Sources) (previous : Bool) :=
  Invariant s src ∧ safe s.pulse previous ∧ Crossing.ordered s.snap

def advance (s : State) (src : Sources) (h : System.History)
    (i : Input) (e : Edges) (d : Choices) :=
  System.advance (observed (shared s) d) h src i.p e

theorem same_projection (s : State) (e : Edges) (i : Input) (d : Choices) (h : System.History) :
    System.view (step s e i d) h = System.view (Integrated.step s e i) h ∧
    (step s e i d).reg = (Integrated.step s e i).reg := ⟨rfl,rfl⟩

private theorem tracks (s : State) (d : Choices) (src : Sources)
    (h : System.Tracked s src) : System.Tracked (observed s d) src :=
  ⟨h.pulse,h.sound,h.track⟩

theorem records (s : State) (e : Edges) (i : Input) (d : Choices) (src : Sources)
    (h : System.History) (ok : System.Tracked (shared s) src) :
    (System.background (shared s) i.p e.fast).Sources System.device
      (System.view (observed (shared s) d) h) 2 e.fast e.sys
      (fun k => Capture.sample k (System.captureIn (shared s) i.p k))
      src (advance s src h i e d) := by
  have m := System.sources _ i.p h e _ (tracks _ d _ ok)
  exact ⟨m.phase,m.update,m.consumed⟩

private theorem next (s : State) (e : Edges) (i : Input) (d : Choices)
    (h : System.History) (src : Sources) (prior : Bool)
    (ok : System.Tracked (shared s) src ∧ safe s.pulse prior ∧ Crossing.ordered s.snap) (limited : e.sys → prior → !d.notice)
    (base : Invariant (Integrated.step s e i) (Integrated.advance s src h i e)) :
    inv (step s e i d) (advance s src h i e d) (bif e.sys then d.notice else prior) := by
  have p := pulse_step s.pulse e
    {System.pulseIn (shared s) i.p (command i) with resetN := i.resetN}
    d.arm prior d.notice ok.2.1 limited
  have recs := System.track_step _ _ h i.p (command i) e i.resetN (tracks _ d _ ok.1)
  refine ⟨⟨base.1, base.2.1, ⟨p.1, recs.sound, ?_⟩⟩, p,
    Crossing.preserve s.snap e _ d.now ok.2.2⟩
  intro k bound
  have old := (ok.1.track k bound).order
  have order := (transfer (System.lane (shared s) k) e
    {System.captureIn (shared s) i.p k with resetN := i.resetN}
    (d.event k) (System.grant (shared s) k) old).1
  have now := recs.track k bound
  constructor
  · change Path.ordered _
      ((System.step (shared s) i.p (command i) e i.resetN).fifo.ack.getLsbD k)
    rw [System.ack _ _ _ _ _ _ bound]
    change k < 2 at bound
    rcases (show k = 0 ∨ k = 1 by omega) with rfl | rfl <;> exact order
  all_goals
    change k < 2 at bound
    rcases (show k = 0 ∨ k = 1 by omega) with rfl | rfl <;>
      first | exact now.rise1 | exact now.rise2 | exact now.fall1 | exact now.fall2 | exact now.held

theorem preserved (s : State) (e : Edges) (i : Input) (d : Choices)
    (h : System.History) (src : Sources) (prior : Bool)
    (ok : inv s src prior) (limited : e.sys → prior → !d.notice)
    (law : System.follows (shared s) (command i)) :
    inv (step s e i d) (advance s src h i e d) (bif e.sys then d.notice else prior) := by
  exact next s e i d h src prior ⟨ok.1.2.2,ok.2⟩ limited
    (Integrated.preserves _ _ h i e ok.1 law)

theorem start (s : State) (i : Input) (d : Choices) (h : System.History)
    (f : Bool) (init : initial s) (low : i.resetN = false) :
    inv (step s ⟨f,true⟩ i d) (advance s (fun _ => {}) h i ⟨f,true⟩ d) d.notice := by
  apply next s _ i d h _ false _ (by simp) (Integrated.start _ _ _ _ init low)
  obtain ⟨_, ⟨zero,_⟩, snap, _, out, left, right⟩ := init
  refine ⟨⟨Periodic.configured _ out, by simp [Bus.Source.Sound], ?_⟩,
    power _ out, configured _ snap⟩
  intro k bound
  change k < 2 at bound
  change Capture.Tracks _ (s.fifo.ack.getLsbD k) _ _
  rw [zero]
  rcases (show k = 0 ∨ k = 1 by omega) with rfl | rfl
  · exact Capture.configured _ _ left
  · exact Capture.configured _ _ right

def ideal (s : State) : Choices :=
  let onTime : Delay := ⟨false,false⟩
  ⟨fun _ => onTime, fun k => (System.lane s k).encoded, fun _ => onTime,
    onTime,onTime,onTime,false,onTime⟩

theorem exact_step (s : State) (e : Edges) (i : Input) :
    step s e i (ideal s) = Integrated.step s e i := by
  have pair (x : BitVec 2) : System.pair (x.getLsbD 0) (x.getLsbD 1) = x := by
    unfold System.pair
    bv_decide
  have masks : observed (shared s) (ideal s) = shared s := by
    simp only [observed, ideal, Bool.cond_false, pair]
  simp only [step, channel, masks]
  rfl

theorem masks (s : State) (d : Choices) (src : Sources) (h : System.History)
    (ok : System.Tracked s src) :
    Bus.Observed System.device (System.view s h) src (System.view (observed s d) h) := by
  refine ⟨rfl, ?_⟩
  intro k bound
  have t := ok.track k bound
  rw [t.rise1, t.fall1]
  change k < 2 at bound
  rcases (show k = 0 ∨ k = 1 by omega) with rfl | rfl <;>
    simp only [observed, System.view, System.pair, System.lane, ite_true,
      show (1 : Nat) ≠ 0 by decide, ite_false] <;> bv_decide

/-- Both idle and active cycles, including a stalled NOW read. The
mask history records the actual choices at the receiving stages. -/
theorem cycle (s : State) (src : Sources) (h : System.History) (i : Input) (f : Bool)
    (d : Choices) (prior : Bool) (ok : inv s src prior) (run : i.resetN) :
    let u := shared s
    let t := step s ⟨f,true⟩ i d
    let b := System.view u h
    let x := System.background u i.p f
    let ref := if i.a.wr then Bus.write System.device b i.a.offset i.a.value
               else Bus.read System.device b i.a.offset (System.response u h i.a)
    x.Legal System.device b src ∧
    Bus.Observed System.device b src (System.view (observed u d) h) ∧
    x.Sources System.device (System.view (observed u d) h) 2 f true (fun k => Capture.sample k (System.captureIn u i.p k))
      src (advance s src h i ⟨f,true⟩ d) ∧
    t.reg.irq = (b.irq && (!b.queue.fifo.isEmpty || (b.pulse.ie && b.pulse.pend))) ∧
    if i.active && !Snapshot.stall u.snap (System.snapIn u i.a) then
      t.reg.valid = !i.a.wr ∧ (if i.a.wr then 0 else t.reg.result) = ref.1 ∧
      System.view t (System.remember h i.a t.reg.result) = x.advance i.a.clear ref.2
    else t.reg.valid = false ∧ System.view t h = x.advance false b := by
  have old := Integrated.cycle s src h i f ok.1 run
  exact ⟨old.1, masks _ _ _ h ok.1.2.2, records s ⟨f,true⟩ i d src h ok.1.2.2, old.2.2⟩

theorem history (s : State) (src : Sources) (h h' : System.History)
    (i : Input) (e : Edges) (d : Choices) (prior : Bool) (ok : inv s src prior) (run : i.resetN)
    (past : Bus.History System.device s.reg.counter.toNat (System.view (shared s) h) src)
    (sample : ∀ k r, e.fast → Capture.sample k (System.captureIn (shared s) i.p k) = some r →
        r.tick.toNat ≤ s.reg.counter.toNat)
    (nowrap : s.reg.counter.toNat + e.fast.toNat < 2^64) :
    let t := step s e i d
    Bus.History System.device t.reg.counter.toNat (System.view (shared t) h')
      (advance s src h i e d) := by
  have count : (step s e i d).reg.counter.toNat = s.reg.counter.toNat + e.fast.toNat := by
    cases sys : e.sys <;> cases fast : e.fast <;>
      simp [step, Integrated.step, System.step, Fabric.step, shared, sys, fast, BitVec.toNat_add] at nowrap ⊢ <;> omega
  dsimp only
  rw [count]
  refine .edge past _ (System.background_legal _ _ _ _ _ ok.1.2.2 ok.1.2.1)
    (masks _ _ _ h ok.1.2.2)
    (records s e i d src h ok.1.2.2) sample ?_
  intro r mem
  cases e with
  | mk f sys =>
    cases sys
    · exact Or.inl mem
    · simp only [step, Integrated.step, run] at mem
      exact (fifo (shared s) i.p h (command i) f ok.1.1 r mem).imp_right (fun a => ⟨rfl,a⟩)

theorem start_history (s : State) (i : Input) (d : Choices) (f : Bool) (h : System.History)
    (init : initial s) (low : i.resetN = false) :
    let t := step s ⟨f,true⟩ i d
    Bus.History System.device t.reg.counter.toNat (System.view (shared t) h)
      (advance s (fun _ => {}) h i ⟨f,true⟩ d) := by
  have no (c : Capture.State) (k : Nat) (j : Capture.Input) (cfg : Capture.initial c) :
      Capture.issue k c ⟨f,true⟩ j = none := by
    simp [Capture.issue, Capture.selected, Capture.matching, cfg.2.1, cfg.2.2.2.1]
  apply Bus.History.start
  · simp [System.view, shared, step, Integrated.step, System.step, Ring.view, Ring.step,
      Ring.level, Ring.empty, low]
  · intro k
    obtain ⟨_,_,_,_,_,left,right⟩ := init
    have cfg : Capture.initial (System.lane (observed (shared s) d) k) := by
      unfold System.lane
      split
      · exact left
      · exact right
    simp [advance, System.advance, Bus.Source.next, no _ _ _ cfg, Option.or]

def calibrating (s : State) : List (Edges × Input × Choices) → Prop
  | [] => True
  | (e,i,d) :: xs => s.cal.busy ∧ calibrating (step s e i d) xs

/-- The system timer advances even with arbitrary gate delays. No
fast edge is required for this timeout or abort. -/
theorem calibration (clocks : Progress.Clocks) (s : State) (start : s.cal.age.toNat ≤ 65576) :
    Bus.Job.calibrate.Progress (calibrating s) fun xs =>
      ((xs.filter fun x => x.1.sys).length + 1) * clocks.sys := by
  intro xs pending
  have bound : (xs.filter fun x => x.1.sys).length + s.cal.age.toNat ≤ 65577 := by
    induction xs generalizing s with
    | nil => simp; omega
    | cons x xs ih =>
      obtain ⟨e,i,d⟩ := x
      obtain ⟨busy, tail⟩ := pending
      have no : Calibration.accept (shared s).cal
          {System.calIn (shared s) i.p (command i) with resetN := i.resetN} = false := by
        simp [Calibration.accept, shared, busy]
      cases edge : e.sys
      · have same : (step s e i d).cal.age = s.cal.age := by
          simp only [step, Integrated.step, System.step, Calibration.step, edge,
            Bool.not_false, Bool.cond_true]; rfl
        have next := ih _ (by rw [same]; exact start) tail
        simpa [List.filter, edge, same] using next
      · by_cases last : s.cal.age = 65576#17
        · cases xs with
          | nil => simp [edge]; omega
          | cons =>
            have stop : (step s e i d).cal.busy = false := by
              simp [step, Integrated.step, System.step, Calibration.step, Calibration.finish,
                edge, shared, busy, last]
            simp [calibrating, stop] at tail
        · have lt : s.cal.age.toNat < 65576 :=
            Nat.lt_of_le_of_ne start (fun eq => last (BitVec.eq_of_toNat_eq eq))
          have inc : (step s e i d).cal.age.toNat = s.cal.age.toNat + 1 := by
            simp only [step, Integrated.step, System.step, Calibration.step, edge, no,
              Bool.not_true, Bool.cond_false]
            simp [shared, busy, BitVec.toNat_add]; omega
          have next := ih _ (by rw [inc]; omega) tail
          simp [List.filter, edge] at next ⊢
          omega
  exact Nat.le_trans (Nat.mul_le_mul (show _ ≤ 65578 by omega) clocks.system) (by decide)

theorem snapshot_start (s : State) (src : Sources) (prior : Bool) (n : Nat)
    (ok : inv s src prior) (free : s.snap.busy = false) : Fresh s.snap n :=
  ⟨ok.2.2, by simp [free]⟩

theorem snapshot_fresh (s : State) (e : Edges) (i : Input) (d : Choices) (n : Nat)
    (ok : Fresh s.snap n) (time : e.fast → n ≤ s.reg.counter.toNat) :
    Fresh (step s e i d).snap n :=
  fresh_step s.snap e {System.snapIn (shared s) (command i) with resetN := i.resetN}
    d.now n ok time

end TsSpec.Micro.Delayed
