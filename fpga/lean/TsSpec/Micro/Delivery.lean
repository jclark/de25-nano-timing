import TsSpec.Micro.Front

/-! Forward progress of a particular accepted sample in the parameterised
clocked array. Until IRQ service, the CPU may observe STATUS and the
device may advance, but there is no competing FIFO reader. -/
namespace TsSpec.Micro.Array
open Bus Registers Arbitration

variable {d : Device} {s t : Front d} {k : Fin d.channels}

/-- A fast-only edge or a system edge (possibly coincident with a fast
edge). A side-effect-free STATUS access represents an idle bus cycle. -/
structure Beat (d : Device) where
  sample : Sample d
  cycle : Cycle d
  edges : Edges

def Beat.next (x : Beat d) (s : Front d) := tick s x.sample x.cycle x.edges
def Beat.fifo (x : Beat d) (s : Front d) := input s.dev (request s x.cycle)
def Beat.winner (x : Beat d) (s : Front d) := Fifo.grant d.depth s.dev.fifo (x.fifo s)

structure Beat.Legal (x : Beat d) (s : Front d) : Prop where
  readOnly : x.cycle.wr = false
  status : x.cycle.offset = STATUS
  steady : x.cycle.background.publish = false
  background : x.edges.sys → ∃ src, (actions s.dev (request s x.cycle)).Legal d (view s.dev) src

def Beat.opportunity (x : Beat d) (s : Front d) (k : Fin d.channels) :=
  x.edges.sys && !s.dev.reg.switching && decide (s.dev.fifo.queue.fifo.length < d.depth) &&
    !(x.sample.delay k).outward

variable {x : Beat d}

theorem Beat.project (h : x.Legal s) : Driver.During d (view s.dev) (view (x.next s).dev) := by
  obtain ⟨m,i,⟨f,y⟩⟩ := x
  cases y
  · exact .stop _
  · obtain ⟨src,ok⟩ := h.background rfl
    change Driver.During _ _ (view (tick s m i ⟨f,true⟩).dev)
    rw [bus]
    have ro : i.wr = false := h.readOnly
    have stat : i.offset = STATUS := h.status
    have clear : (request s i).clear = false := by simp [Cycle.clear,request,ro]
    have same : (access (view s.dev) (request s i)).2 = view s.dev := by
      simp only [access,request,ro,stat,Bool.false_eq_true,ite_false]
      exact read_frame _ _ _ _ (by decide) (by decide)
    rw [clear,same]
    exact .next _ src ok (.stop _)

def Queued (s : Front d) (e : Event.Event) :=
  ∃ before after, s.dev.fifo.queue.fifo = before ++ e :: after ∧ before.length < d.depth

theorem Beat.queue (h : x.Legal s) (edge : x.edges.sys) :
    (x.next s).dev.fifo.queue.fifo = s.dev.fifo.queue.fifo ++
      ((x.winner s).map (x.fifo s).payload).toList := by
  have no : (x.fifo s).pop = false := by
    change (request s x.cycle).pop = false
    simp [Cycle.pop,request,h.status,STATUS,EVT]
  have cl : (x.fifo s).clear = false := by
    change (request s x.cycle).clear = false
    simp [Cycle.clear,request,h.readOnly]
  change (tick s x.sample x.cycle x.edges).dev.fifo.queue.fifo = _
  simp only [tick,edge,ite_true,step]
  change (Fifo.update s.dev.fifo.queue true (x.fifo s).clear (x.fifo s).pop
    ((x.winner s).map (x.fifo s).payload)).fifo = _
  rw [cl,no]; rfl

theorem Queued.keep {e : Event.Event} (q : Queued s e) (h : x.Legal s) :
    Queued (x.next s) e := by
  obtain ⟨prior,after,eq,len⟩ := q
  cases edge : x.edges.sys
  · exact ⟨prior,after,by simpa [Beat.next,tick,edge] using eq,len⟩
  · rw [Queued,Beat.queue h edge,eq]
    exact ⟨prior,after ++ ((x.winner s).map (x.fifo s).payload).toList,by simp,len⟩

/-- Synchronizer stages still to cross, then distance from the arbiter.
Before visibility, other grants may move the cursor arbitrarily. -/
def rank (s : Front d) (k : Fin d.channels) :=
  let lane := s.lanes k
  if lane.wireReq.first ≠ lane.request then d.channels + 1
  else if lane.wireReq.last ≠ lane.request then d.channels
  else distance s.dev.fifo.cursor k

def Outstanding (s : Front d) (k : Fin d.channels) (p : Payload d k) :=
  (s.lanes k).request ≠ s.dev.fifo.ack k ∧ s.dev.slot k = p

theorem issued (ord : ordered s) (taken : accepted s x.sample x.edges k) :
    Outstanding (x.next s) k (x.sample.value k) := by
  let take := (x.fifo s).resync || x.winner s == some k
  have transfer := Crossing.transfer (s.lanes k) x.edges (control s x.sample k)
    (x.sample.delay k) take (ord k)
  refine ⟨?_,captured _ _ _ _ _ taken⟩
  have ack := ack_step s x.sample x.cycle x.edges k take rfl
  change ((tick s x.sample x.cycle x.edges).lanes k).request ≠ (tick s x.sample x.cycle x.edges).dev.fifo.ack k
  rw [ack]
  have bit := transfer.2.2.2.2
  unfold accepted at taken
  rw [taken,Bool.true_or] at bit
  exact bne_iff_ne.mp bit

variable {p : Payload d k}

theorem Beat.lane (h : x.Legal s) (ord : ordered s) (waiting : Outstanding s k p)
    (miss : x.edges.sys → x.winner s ≠ some k) :
    Outstanding (x.next s) k p ∧
    ((x.next s).lanes k).request = (s.lanes k).request ∧
    ((x.next s).lanes k).wireReq = Crossing.receive (s.lanes k).wireReq x.edges.sys
      (x.sample.delay k).outward (s.lanes k).request := by
  have busy := waiting.1
  have hold := (Crossing.transfer (s.lanes k) x.edges (control s x.sample k)
    (x.sample.delay k) false (ord k)).2.1
  have no : Crossing.accepted (s.lanes k) x.edges (control s x.sample k) = false := by
    cases eq : Crossing.accepted (s.lanes k) x.edges (control s x.sample k)
    · rfl
    · exact (busy (hold eq).1).elim
  have same : ((x.next s).lanes k).request = (s.lanes k).request := by
    change ((s.lanes k).request ^^ Crossing.accepted (s.lanes k) x.edges _) = _
    rw [no]; simp
  have ack : (x.next s).dev.fifo.ack k = s.dev.fifo.ack k := by
    have eq := ack_step s x.sample x.cycle x.edges k
      ((x.fifo s).resync || x.winner s == some k) rfl
    have steady : (x.fifo s).resync = false := h.steady
    cases e : x.edges.sys
    · simpa only [Beat.next,e,Bool.false_and,Bool.cond_false] using eq
    · simpa only [Beat.next,e,steady,beq_eq_false_iff_ne.mpr (miss e),Bool.false_or,Bool.true_and,
        Bool.cond_false] using eq
  exact ⟨⟨by rw [same,ack]; exact busy,(held _ _ _ _ _ ord busy).trans waiting.2⟩,same,rfl⟩

theorem Beat.arbitrate (h : x.Legal s) (edge : x.edges.sys)
    (request : Fifo.pending s.dev.fifo (x.fifo s) k) (miss : x.winner s ≠ some k) :
    distance (x.next s).dev.fifo.cursor k + (x.opportunity s k).toNat ≤
      distance s.dev.fifo.cursor k := by
  have cur : (x.next s).dev.fifo.cursor =
      ((x.winner s).map advance).getD s.dev.fifo.cursor := by
    have cl : (x.fifo s).clear = false := by
      change (Array.request s x.cycle).clear = false
      simp [Cycle.clear,Array.request,h.readOnly]
    have reset : (x.fifo s).resetN = true := rfl
    have steady : (x.fifo s).resync = false := h.steady
    simp only [Beat.next,tick,edge,ite_true,step]
    change (Fifo.step d.depth _ (x.fifo s)).cursor = _
    simp [Fifo.step,reset,cl,steady,Beat.winner]
  rw [cur]
  cases win : x.winner s with
  | none =>
    have stall : x.opportunity s k = false := by
      by_cases op : x.opportunity s k
      · simp [Beat.opportunity] at op
        obtain ⟨w,got⟩ := Fifo.service d.depth _ _ _ op.1.1.2 op.1.2 request
        change x.winner s = some w at got
        rw [win] at got; contradiction
      · exact Bool.eq_false_iff.mpr op
    simp [stall]
  | some w =>
    have ne : w ≠ k := fun e => miss (e ▸ win)
    have near := (Fifo.nearest d.depth s.dev.fifo (x.fifo s) w k win request).2
    have lt : distance (advance w) k < distance s.dev.fifo.cursor k := by
      unfold advance distance at *
      split <;> simp only
      all_goals repeat' first | split at near | split | omega
    cases x.opportunity s k <;> simp <;> omega

theorem rank_bound (s : Front d) (k : Fin d.channels) : rank s k < d.channels + 2 := by
  simp only [rank,distance]
  repeat' first | split | omega

theorem Beat.progress (h : x.Legal s) (ord : ordered s) (waiting : Outstanding s k p)
    (miss : x.edges.sys → x.winner s ≠ some k) :
    rank (x.next s) k + (x.opportunity s k).toNat ≤ rank s k := by
  obtain ⟨_,same,sync⟩ := Beat.lane h ord waiting miss
  cases edge : x.edges.sys
  · have cur : (x.next s).dev.fifo.cursor = s.dev.fifo.cursor := by simp [Beat.next,tick,edge]
    simp [rank,same,sync,Crossing.receive,edge,Beat.opportunity,cur]
  · by_cases last : (s.lanes k).wireReq.last = (s.lanes k).request
    · have first := beq_iff_eq.mp ((ord k).1 (beq_iff_eq.mpr last))
      have pending : Fifo.pending s.dev.fifo (x.fifo s) k := by
        change ((s.lanes k).wireReq.last != s.dev.fifo.ack k) = true
        rw [last]; exact bne_iff_ne.mpr waiting.1
      have arb := Beat.arbitrate h edge pending (miss edge)
      cases late : (x.sample.delay k).outward <;>
        simpa [rank,sync,same,Crossing.receive,Sync.push,edge,first,last,late] using arb
    · have bound : distance (x.next s).dev.fifo.cursor k < d.channels := by
        unfold distance; split <;> omega
      have cost : (x.opportunity s k).toNat ≤ 1 := by cases x.opportunity s k <;> decide
      by_cases first : (s.lanes k).wireReq.first = (s.lanes k).request <;>
        cases late : (x.sample.delay k).outward <;>
        simp [rank,sync,same,Crossing.receive,Sync.push,edge,first,last,late] <;>
        first | omega | simp [Beat.opportunity,late]

theorem Beat.win (h : x.Legal s) (waiting : Outstanding s k p)
    (edge : x.edges.sys) (win : x.winner s = some k) : Queued (x.next s) p.record := by
  have room : s.dev.fifo.queue.fifo.length < d.depth := by
    unfold Beat.winner Fifo.grant at win
    split at win
    · contradiction
    · rename_i ok; simp at ok; exact ok.2
  refine ⟨s.dev.fifo.queue.fifo,[],?_,room⟩
  rw [Beat.queue h edge, win]
  change _ ++ [(s.dev.slot k).record] = _
  rw [waiting.2]

/-- Count system edges with room, no switch and no outward delay.
Other edges can still advance the synchronizer or the arbiter. -/
inductive Window (d : Device) (k : Fin d.channels) : Front d → Front d → Nat → Prop where
  | start (s : Front d) : Window d k s s 0
  | next {s t : Front d} {n : Nat} (prev : Window d k s t n) (x : Beat d)
      (legal : x.Legal t) : Window d k s (x.next t) (n + (x.opportunity t k).toNat)

variable {n : Nat}

theorem Window.track (window : Window d k s t n) (ord : ordered s)
    (held : Outstanding s k p) :
    ordered t ∧ Driver.During d (view s.dev) (view t.dev) ∧
      (Queued t p.record ∨ Outstanding t k p ∧ rank t k + n ≤ rank s k) := by
  induction window with
  | start => exact ⟨ord,.stop _,.inr ⟨held,by simp⟩⟩
  | @next b j _ y legal ih =>
    obtain ⟨ok,path,seen⟩ := ih
    refine ⟨preserves _ _ _ _ ok,path.join (Beat.project legal),?_⟩
    rcases seen with queued | ⟨waiting,bound⟩
    · exact .inl (queued.keep legal)
    by_cases win : y.edges.sys ∧ y.winner b = some k
    · exact .inl (Beat.win legal waiting win.1 win.2)
    have miss : y.edges.sys → y.winner b ≠ some k := fun sys got => win ⟨sys,got⟩
    have step := Beat.progress legal ok waiting miss
    exact .inr ⟨(Beat.lane legal ok waiting miss).1,by omega⟩

theorem deliver (h : x.Legal s) (ord : ordered s) (hit : accepted s x.sample x.edges k)
    (window : Window d k (x.next s) t n) (enough : d.channels + 2 ≤ n) :
    Driver.During d (view s.dev) (view t.dev) ∧ Queued t (x.sample.value k).record := by
  obtain ⟨_,path,result⟩ := window.track (preserves _ _ _ _ ord) (issued ord hit)
  refine ⟨(Beat.project h).join path,?_⟩
  rcases result with q | ⟨_,bound⟩
  · exact q
  · have lt := rank_bound (x.next s) k
    omega

end TsSpec.Micro.Array
