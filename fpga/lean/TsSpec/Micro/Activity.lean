import TsSpec.Micro.Origin
import TsSpec.Micro.Reporting
import TsSpec.Micro.Integrated

namespace TsSpec.Micro.System

def lane (s : State) (k : Nat) := if k = 0 then s.a else s.b

structure Tracked (s : State) (src : Nat → Bus.Source) : Prop where
  pulse : Periodic.ordered s.pulse
  sound : ∀ k, k < device.channels → (src k).Sound
  track : ∀ k, k < device.channels →
    Capture.Tracks (lane s k) (s.fifo.ack.getLsbD k) k (src k)

private theorem channels (k : Nat) (bound : k < device.channels) : k = 0 ∨ k = 1 := by
  change k < 2 at bound
  omega

def grant (s : State) (k : Nat) :=
  Fabric.resync s.reg || (Ring.put s.fifo (offer s) &&
    (Ring.winner s.fifo (offer s) == decide (k = 1)))

def retire (s : State) (e : Edges) (k : Nat) :=
  e.sys && grant s k && ((lane s k).wireReq.last != s.fifo.ack.getLsbD k)

def advance (s : State) (h : History) (src : Nat → Bus.Source) (p : Pins) (e : Edges)
    (k : Nat) :=
  (src k).next (view s h) k e.fast (retire s e k)
    (Capture.issue k (lane s k) e (captureIn s p k))

theorem ack (s : State) (p : Pins) (a : Access) (e : Edges) (run : Bool)
    (k : Nat) (bound : k < device.channels) :
    (step s p a e run).fifo.ack.getLsbD k =
      (bif e.sys && grant s k then (lane s k).wireReq.last else s.fifo.ack.getLsbD k) := by
  rcases channels k bound with rfl | rfl <;> cases he : e.sys <;>
    simp only [step, Ring.step, fifoIn, wires, lane, grant, offer, Ring.put, Ring.pending,
      Ring.winner, pair, he, ite_true, Bool.false_eq_true, ite_false] <;> bv_decide

theorem track_step (s : State) (src : Nat → Bus.Source) (h : History) (p : Pins)
    (a : Access) (e : Edges) (run : Bool) (ok : Tracked s src) :
    Tracked (step s p a e run) (advance s h src p e) := by
  constructor
  · exact Periodic.preserves _ _ _ ok.pulse
  · intro k bound
    exact Bus.Source.sound_next _ device _ _ 2 _ _ _ _ (ok.sound k bound)
      (Capture.permitted _ k e (captureIn s p k) _ device bound rfl (ok.track k bound))
  · intro k bound
    rw [ack s p a e run k bound]
    have up : (view s h).enable.getLsbD k = (captureIn s p k).rising := by
      rcases channels k bound with rfl | rfl <;> simp only [view, captureIn] <;> bv_decide
    have dn : (view s h).falling.getLsbD k = (captureIn s p k).falling := by
      rcases channels k bound with rfl | rfl <;> simp only [view, captureIn] <;> bv_decide
    have next := Capture.tracks_step (lane s k) k e {captureIn s p k with resetN := run}
      (src k) (view s h) (grant s k) (ok.track k bound) up dn
    rcases channels k bound with rfl | rfl <;> exact next

private theorem unpack (k : BitVec 1) (c : Capture.State) :
    Ring.decode (k ++ BitVec.ofBool c.edge ++ c.data) = Capture.record k.toNat c := by
  simp only [Ring.decode, Capture.record, Event.Event.mk.injEq, Event.Header.mk.injEq]
  exact ⟨⟨congrArg BitVec.toNat (by bv_decide), by bv_decide,
    congrArg BitVec.toNat (by bv_decide)⟩, by bv_decide⟩

theorem chosen (s : State) (r : Event.Event) (got : arriving s = some r) :
    Ring.put s.fifo (offer s) ∧
    ∃ k, k < device.channels ∧ r = Capture.record k (lane s k) ∧
      (lane s k).wireReq.last ≠ s.fifo.ack.getLsbD k ∧ grant s k := by
  unfold arriving at got
  dsimp only at got
  split at got
  · rename_i put
    have eq := Option.some.inj got
    subst r
    refine ⟨put, ?_⟩
    cases win : Ring.winner s.fifo (offer s)
    · refine ⟨0, by decide, ?_, ?_, by simp [grant, put, win]⟩
      · rw [show Ring.incoming (offer s) false =
            0#1 ++ BitVec.ofBool s.a.edge ++ s.a.data by
            simp only [Ring.incoming, offer, pair]
            bv_decide]
        exact unpack 0 s.a
      · simp only [lane, ite_true, Ring.put, offer, Ring.winner, Ring.pending, pair] at *
        bv_decide
    · refine ⟨1, by decide, ?_, ?_, by simp [grant, put, win]⟩
      · rw [show Ring.incoming (offer s) true =
            1#1 ++ BitVec.ofBool s.b.edge ++ s.b.data by
            simp only [Ring.incoming, offer, pair]
            bv_decide]
        exact unpack 1 s.b
      · change s.b.wireReq.last ≠ _
        simp only [Ring.put, offer, Ring.winner, Ring.pending, pair] at *
        bv_decide
  · contradiction

theorem background_legal (s : State) (p : Pins) (h : History) (f : Bool)
    (src : Nat → Bus.Source) (tracked : Tracked s src) (order : ordered s) :
    (background s p f).Legal device (view s h) src := by
  refine ⟨tracked.sound, ?_, ?_, rfl, rfl, Periodic.prior_arm _ tracked.pulse,
    (Periodic.turnaround _ tracked.pulse).1, (Periodic.turnaround _ tracked.pulse).2,
    ?_, ?_, ?_, ?_, ?_, ?_⟩
  · change _ &&& (s.reg.enable.zeroExtend 32 ||| s.reg.falling.zeroExtend 32 ||| ~~~(3#32)) = 0
    simp only [background, Capture.step, Capture.off, captureIn, pair]
    bv_decide
  · intro r got
    obtain ⟨put, k, bound, rfl, pending, _⟩ := chosen s r got
    have t := tracked.track k bound
    have wait : (lane s k).request ≠ s.fifo.ack.getLsbD k := by
      have o := t.order
      unfold Path.ordered at o
      bv_decide
    have room : Ring.level s.fifo = 0 ∨ Ring.level s.fifo = 1 := by
      unfold Ring.put at put
      bv_decide
    refine ⟨?_, ?_, ⟨bound, (BitVec.isLt ((lane s k).data.extractLsb' 64 2))⟩, ?_⟩
    · change Fabric.busy _ = false
      simp only [Ring.put, offer] at put
      bv_decide
    · change (Ring.view s.fifo).fifo.length < 2
      rcases room with eq | eq <;> simp [Ring.view, Ring.empty, eq]
    · change (src k).held = some _
      rw [t.held, ite_eq_right wait]
  · simp only [background, ending, view, histogram]
    bv_decide
  · simp only [background, ending, view, histogram, Bus.State.ready]
    bv_decide
  · cases done : success s <;> simp [background, done]
    simp only [ending, success, view, Bus.State.ready] at done ⊢
    bv_decide
  · simp only [ordered, background, view, Fabric.busy, Fabric.resync] at order ⊢
    bv_decide
  · simp only [background]; bv_decide
  · simp only [background, view, Fabric.busy]; bv_decide

theorem sources (s : State) (p : Pins) (h : History) (e : Edges)
    (src : Nat → Bus.Source) (ok : Tracked s src) :
    (background s p e.fast).Sources device (view s h) 2 e.fast e.sys
      (fun k => Capture.sample k (captureIn s p k)) src (advance s h src p e) := by
  have phase (k : Nat) (bound : k < device.channels) :=
    Capture.divider (lane s k) k e (captureIn s p k) (src k) (view s h) (ok.track k bound)
      (by rcases channels k bound with rfl | rfl <;> rfl)
      (by rcases channels k bound with rfl | rfl <;> rfl)
  constructor
  · intro k bound
    rcases channels k bound with rfl | rfl <;> exact (phase _ bound).1
  · intro k bound
    refine ⟨_, _, Capture.permitted (lane s k) k e (captureIn s p k) (src k)
      device bound rfl (ok.track k bound), (phase k bound).2, rfl, ?_⟩
    intro retiring
    simp only [retire, grant, Bool.and_eq_true_iff, Bool.or_eq_true] at retiring
    refine ⟨retiring.1.1, ?_⟩
    rcases retiring.1.2 with pub | ⟨put, win⟩
    · exact Or.inl pub
    by_cases pub : Fabric.resync s.reg
    · exact Or.inl pub
    right
    have arr : arriving s = some (Ring.decode (Ring.incoming (offer s)
        (Ring.winner s.fifo (offer s)))) := by simp [arriving, put]
    obtain ⟨_, j, bj, eq, _, g⟩ := chosen s _ arr
    refine ⟨_, arr, ?_⟩
    rw [eq]
    change j = k
    simp [grant, pub] at g
    rcases channels k bound with rfl | rfl <;>
      rcases channels j bj with rfl | rfl <;> simp_all
  · intro r sys got
    obtain ⟨_, k, bound, rfl, waiting, won⟩ := chosen s r got
    have o := (ok.track k bound).order
    have busy : Capture.free (lane s k) = false := by
      unfold Path.ordered at o
      unfold Capture.free
      bv_decide
    change (advance s h src p e k).held = none
    simp [advance, Bus.Source.next, Capture.issue, retire, busy, sys, won, waiting, Option.or]

end TsSpec.Micro.System
