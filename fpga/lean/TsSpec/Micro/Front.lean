import TsSpec.Micro.Array

namespace TsSpec.Micro.Array
variable {d : Bus.Device}

/-- Reuse the capture control path independently of bin width. Only
the slot supplies data to the FIFO. The unused two-bit data input is tied low. A TDC supplies the same Payload. -/
structure Front (d : Bus.Device) where
  dev : State d
  lanes : Fin d.channels → Capture.State

structure Sample (d : Bus.Device) where
  hit : Fin d.channels → Bool
  value : (k : Fin d.channels) → Payload d k
  delay : Fin d.channels → Crossing.Delay

def control (s : Front d) (m : Sample d) (k : Fin d.channels) : Capture.Input :=
  let v := m.value k
  ⟨true,s.dev.reg.enable.getLsbD k,s.dev.reg.falling.getLsbD k,s.dev.fifo.ack k,
   m.hit k,v.fall,v.tick,0,s.dev.reg.div k⟩

def request (s : Front d) (i : Cycle d) : Cycle d :=
  {i with request := fun k => (s.lanes k).wireReq.last, delta := fun k => Capture.delta (s.lanes k)}

def accepted (s : Front d) (m : Sample d) (e : Edges) (k : Fin d.channels) :=
  Crossing.accepted (s.lanes k) e (control s m k)

def tick (s : Front d) (m : Sample d) (i : Cycle d) (e : Edges) : Front d :=
  let slots := fun k => if accepted s m e k then m.value k else s.dev.slot k
  ⟨if e.sys then step s.dev (request s i) slots else {s.dev with slot := slots},
    fun k => Crossing.capture (s.lanes k) e (control s m k) (m.delay k)⟩

def ordered (s : Front d) := ∀ k, Path.ordered (s.lanes k) (s.dev.fifo.ack k)

theorem configured (s : Front d) (init : ∀ k, Capture.initial (s.lanes k))
    (ack : ∀ k, s.dev.fifo.ack k = false) : ordered s := by
  intro k
  rw [ack k]
  exact Path.configured _ (init k)

private theorem ack_step (s : Front d) (m : Sample d) (i : Cycle d) (e : Edges)
    (k : Fin d.channels) (take : Bool)
    (eq : take = ((input s.dev (request s i)).resync ||
       Fifo.grant d.depth s.dev.fifo (input s.dev (request s i)) == some k)) :
    (tick s m i e).dev.fifo.ack k =
      (bif e.sys && take then (s.lanes k).wireReq.last else s.dev.fifo.ack k) := by
  cases h : e.sys
  · simp [tick,h]
  · simp only [tick, h, ite_true, step, Fifo.step, Bool.true_and, ← eq]
    cases take <;> rfl

theorem preserves (s : Front d) (m : Sample d) (i : Cycle d) (e : Edges) (ok : ordered s) :
    ordered (tick s m i e) := by
  intro k
  let j := input s.dev (request s i)
  let take := j.resync || Fifo.grant d.depth s.dev.fifo j == some k
  have next := (Crossing.transfer (s.lanes k) e (control s m k) (m.delay k) take (ok k)).1
  rw [ack_step s m i e k take rfl]
  exact next

theorem held (s : Front d) (m : Sample d) (i : Cycle d) (e : Edges) (k : Fin d.channels)
    (ok : ordered s) (wait : (s.lanes k).request ≠ s.dev.fifo.ack k) :
    (tick s m i e).dev.slot k = s.dev.slot k := by
  have no : ¬accepted s m e k := fun yes =>
    wait ((Crossing.transfer _ e (control s m k) (m.delay k) false (ok k)).2.1 yes).1
  cases h : e.sys <;> simp [tick, h, step, no]

theorem captured (s : Front d) (m : Sample d) (i : Cycle d) (e : Edges) (k : Fin d.channels)
    (yes : accepted s m e k) : (tick s m i e).dev.slot k = m.value k := by
  cases h : e.sys <;> simp [tick, h, step, yes]

theorem bus (s : Front d) (m : Sample d) (i : Cycle d) (f : Bool) :
    let j := request s i
    view (tick s m i ⟨f,true⟩).dev =
      (actions s.dev j).advance j.clear (access (view s.dev) j).2 :=
  cycle s.dev (request s i) _


private theorem waiting (s : Fifo.State d.channels) (i : Fifo.Input d.channels)
    (w : Fin d.channels) (got : Fifo.grant d.depth s i = some w) :
    i.switching = false ∧ s.queue.fifo.length < d.depth ∧ Fifo.pending s i w := by
  unfold Fifo.grant Fifo.pick at got
  split at got
  · contradiction
  · rename_i h
    simp at h
    refine ⟨h.1,h.2,?_⟩
    split at got
    · contradiction
    · rename_i a rest eq
      cases got
      have mem : Arbitration.choose s.cursor a rest ∈
          (List.finRange d.channels).filter (Fifo.pending s i) := by
        rw [eq]; exact Arbitration.requested _ _ _
      exact (List.mem_filter.mp mem).2

/-- A granted payload really is outstanding and it is retired on that
edge. A simultaneous fast edge cannot replace it under the grant. -/
theorem arrival (s : Front d) (m : Sample d) (i : Cycle d) (fast : Bool)
    (ok : ordered s) (r : Event.Event) (got : (actions s.dev (request s i)).arrival = some r) :
    s.dev.reg.switching = false ∧ s.dev.fifo.queue.fifo.length < d.depth ∧ d.valid r ∧
    ∃ k, (s.dev.slot k).record = r ∧ (s.lanes k).request ≠ s.dev.fifo.ack k ∧
      let t := tick s m i ⟨fast,true⟩
      t.dev.slot k = s.dev.slot k ∧ (t.lanes k).request = t.dev.fifo.ack k := by
  have valid := valid_arrival _ _ _ got
  obtain ⟨k,win,eq⟩ := Option.map_eq_some_iff.mp got
  obtain ⟨on,room,pending⟩ := waiting (d := d) _ _ _ win
  let e : Edges := ⟨fast,true⟩
  let j := control s m k
  have grant : Crossing.granted (s.lanes k) e j true := pending
  obtain ⟨_,fresh,issued,_,remain⟩ :=
    Crossing.transfer (s.lanes k) e j (m.delay k) true (ok k)
  have busy := issued grant
  refine ⟨on,room,valid,k,eq,busy,held _ _ _ _ _ ok busy,?_⟩
  have no : ¬Crossing.accepted (s.lanes k) e j := fun h => busy (fresh h).1
  simp only [grant, no, Bool.not_true, Bool.and_false, Bool.or_self, bne_eq_false_iff_eq] at remain
  have ack : (tick s m i e).dev.fifo.ack k = (s.lanes k).wireReq.last := by
    simp only [tick, e, ite_true, step, Fifo.step, win, beq_self_eq_true, Bool.or_true]
    rfl
  rw [ack]
  exact remain


/-- Keep a proof-only history of accepted samples. It does not drive
the request, the grant, or any payload. -/
inductive Trace : Front d → List Event.Event → Prop where
  | start (s) (init : ∀ k, Capture.initial (s.lanes k))
      (ack : ∀ k, s.dev.fifo.ack k = false) : Trace s []
  | next {s history} (prior : Trace s history) (m : Sample d) (i : Cycle d) (e : Edges) :
      Trace (tick s m i e)
        (((List.finRange d.channels).filter (accepted s m e)).map
          (fun k => (m.value k).record) ++ history)

theorem Trace.origin {s : Front d} {history : List Event.Event} (trace : Trace s history) :
    ordered s ∧ ∀ k, (s.lanes k).request ≠ s.dev.fifo.ack k →
      (s.dev.slot k).record ∈ history := by
  induction trace with
  | start s init ack =>
    refine ⟨configured s init ack, fun k busy => ?_⟩
    have low := init k
    simp only [Capture.initial] at low
    simp [ack,low] at busy
  | @next s history prior m i e ih =>
    refine ⟨preserves _ _ _ _ ih.1, fun k busy => ?_⟩
    rw [List.mem_append]
    by_cases yes : accepted s m e k
    · left
      rw [captured _ _ _ _ _ yes]
      exact List.mem_map.mpr ⟨k,by simp [yes],rfl⟩
    · right
      let j := input s.dev (request s i)
      let take := j.resync || Fifo.grant d.depth s.dev.fifo j == some k
      rw [ack_step s m i e k take rfl] at busy
      have keep := (Crossing.transfer (s.lanes k) e (control s m k) (m.delay k) take
        (ih.1 k)).2.2.2.2
      have old : (s.lanes k).request ≠ s.dev.fifo.ack k := by
        intro eq
        change ¬Crossing.accepted _ _ _ at yes
        have same : (s.lanes k).request = (control s m k).ack := eq
        simp only [yes,same,bne_self_eq_false,Bool.false_and,Bool.or_self,
          bne_eq_false_iff_eq] at keep
        exact busy keep
      rw [held _ _ _ _ _ ih.1 old]
      exact ih.2 k old

theorem from_sample {s : Front d} {history : List Event.Event} (trace : Trace s history)
    (m : Sample d) (i : Cycle d) (r : Event.Event)
    (got : (actions s.dev (request s i)).arrival = some r) : r ∈ history := by
  obtain ⟨k,eq,busy,_⟩ := (arrival s m i false trace.origin.1 r got).2.2.2
  rw [← eq]
  exact trace.origin.2 k busy

end TsSpec.Micro.Array
