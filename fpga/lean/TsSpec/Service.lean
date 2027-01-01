import TsSpec.Handoff
import TsSpec.Adjust

namespace TsSpec.Driver
open Bus Registers

/-- Accesses unrelated to channel selection project to a sequence of
background steps and local device changes under the same lock. -/
inductive Frame (d : Device) : State → State → Prop where
  | gap {s t} (x : During d s t) : Frame d s t
  | access {s t : State} (rise : t.enable = s.enable) (fall : t.falling = s.falling)
      (cal : t.cal = s.cal) (bin : t.calbin = s.calbin) (reset : t.resetSeen = s.resetSeen) :
      Frame d s t
  | trans {s t u} (a : Frame d s t) (b : Frame d t u) : Frame d s u

variable {d : Device} {s t u : State} {m : Shared} {j : Option JobState} {period : Nat}

theorem Frame.run {r : Lock.RAM} {h : Lock.Holder} (f : Frame d s t)
    (x : Lock.Execution d period s r j) (own : r.holder = some h) :
    Lock.Execution d period t r j := by
  induction f with
  | gap g => exact .hardware x g
  | access a b c e f =>
    have step := Lock.Execution.run x own (.service a b c e f)
    have eq : Lock.replace r.view h.cpu (r.view h.cpu) = r.view := by
      funext i; by_cases hi : i = h.cpu <;> simp [Lock.replace,hi]
    rw [eq] at step
    exact step
  | trans _ _ left right => exact right (left x)

theorem Frame.history (f : Frame d s t) (x : History d period s m j) :
    History d period t m j := by
  induction f with
  | gap g => exact .next x (.hardware g)
  | access a b c e f => exact .next x (.service a b c e f)
  | trans _ _ left right => exact right (left x)

theorem Frame.read (d : Device) (s : State) (o : Nat) (r : Response := {}) :
    Frame d s (Bus.read d s o r).2 := by
  unfold Bus.read
  split
  · exact .access rfl rfl rfl rfl rfl
  · split
    · unfold snapshotRead
      split <;> exact .access rfl rfl rfl rfl rfl
    · exact .gap (.stop _)

theorem Snapshot.frame {r} (x : Snapshot d s u t r) : Frame d s t :=
  (((Frame.read d s NOW_LO r).trans (.gap x.high)).trans
    (Frame.read d u NOW_HI)).trans (.gap x.check)

theorem Record.frame {l h r} (x : Record d s l h t r) : Frame d s t :=
  (((((Frame.read d s EVT).trans (.gap x.low)).trans (Frame.read d l EVT_LO)).trans
    (.gap x.high)).trans (Frame.read d h EVT_HI)).trans (.gap x.status)

theorem Drain.frame {c fuel bad count out failed} (x : Drain d c fuel bad s t count out failed) : Frame d s t := by
  induction x with
  | limit => exact .gap (.stop _)
  | empty => exact Frame.read _ _ _
  | fault _ lo hi st _ gap _ ih =>
    exact (((((Frame.read _ _ EVT).trans (.gap lo)).trans (.gap hi)).trans
      (.gap st)).trans (.gap gap)).trans ih
  | pop _ got _ gap _ ih => exact (got.frame.trans (.gap gap)).trans ih

/-- The abstract drain omits the shutdown writes. Locate the first bad
STATUS so the session can insert them before any remaining discards. -/
theorem Drain.failure {c fuel bad count out failed}
    (x : Drain d c fuel bad s t count out failed) :
    (bad → failed) ∧ (bad = false → failed → ∃ u, Frame d s u ∧ readStatus d u = false) := by
  induction x with
  | limit | empty => exact ⟨id,by intro fresh bad; simp [fresh] at bad⟩
  | fault _ lo hi st err _ _ ih =>
    exact ⟨fun _ => ih.1 rfl, fun _ _ => ⟨_,((((Frame.read _ _ EVT).trans (.gap lo)).trans
      (.gap hi)).trans (.gap st)),err⟩⟩
  | pop _ got _ gap _ ih =>
    refine ⟨ih.1,fun good bad => ?_⟩
    obtain ⟨u,pre,err⟩ := ih.2 good bad
    exact ⟨u,(got.frame.trans (.gap gap)).trans pre,err⟩

theorem irqResult.failure {c count out}
    (run : irqResult d c false s t count out true) :
    ∃ u, Frame d s u ∧ readStatus d u = false := by
  obtain ⟨a,g,x⟩ := run
  cases ok : readStatus d s with
  | false => exact ⟨s,.gap (.stop _),ok⟩
  | true =>
    obtain ⟨u,pre,err⟩ := x.failure.2 (by simp [ok]) rfl
    exact ⟨u,(Frame.gap g).trans pre,err⟩

structure Notification where
  channel : Nat
  ns : Int
  fraction : Int

def centers (m : Shared) : Timestamp.Table := fun k b => ((m.tables k)[b]?.getD 0 : Nat)

/-- The IRQ receives only a resolved edge and uses its signed skew. -/
def notify (skew : Int) (clock : Timestamp.Clock) (fractional : Bool) (edge : Timestamp.Edge) :
    Option Notification :=
  let t := Timestamp.fromEdge clock skew edge
  if t < 0 || Timestamp.whole t > 2^63 - 1 then none
  else some ⟨edge.channel, Timestamp.whole t, if fractional then Timestamp.fraction t else 0⟩

def convert (m : Shared) (clock : Timestamp.Clock) (fractional : Bool) (e : Event.Event) :
    Option Notification :=
  notify (m.skew e.header.channel) clock fractional (CalPort.event m.port clock.nominal.toNat e)

theorem convert.exact {clock frac e notice} (ok : convert m clock frac e = some notice) :
    let q := Timestamp.time clock (centers m) e (m.skew e.header.channel)
    notice.channel = e.header.channel ∧ 0 ≤ q ∧ notice.ns ≤ 2^63 - 1 ∧
    notice.ns = Timestamp.whole q ∧
    (if frac then notice.ns * 2^32 + notice.fraction = q ∧
      -(2^31) ≤ notice.fraction ∧ notice.fraction < 2^31 else notice.fraction = 0) := by
  unfold convert notify at ok
  dsimp only at ok
  split at ok
  · contradiction
  · rename_i good
    simp at good
    simp at ok
    subst notice
    refine ⟨rfl,good.1,good.2,rfl,?_⟩
    cases frac
    · rfl
    · exact Timestamp.exact_time _

theorem interrupt {count out} (x : irq d m.cfg m.bad s t count out) (clock : Timestamp.Clock)
    (frac : Bool) (prev : History d period s m j) :
    History d period t m j ∧ count ≤ 2*d.depth ∧ count ≤ 128 ∧
    ∀ notice ∈ out.filterMap (convert m clock frac), ∃ e : Event.Event,
      report d m.cfg m.bad e ∧ convert m clock frac e = some notice ∧
      ∃ a b : State, ∃ xs, a.queue.fifo = e :: xs ∧ b.queue.latch = e.tick := by
  have limits := irq_bound x
  obtain ⟨_,a,g,drain⟩ := x
  refine ⟨drain.frame.history (.next prev (.hardware g)),limits.1,limits.2,?_⟩
  intro notice mem
  obtain ⟨e,sent,converted⟩ := List.mem_filterMap.mp mem
  obtain ⟨pass,actual⟩ := drain.sound.2.2 e sent
  refine ⟨e,?_,converted,actual⟩
  simp [report] at pass ⊢
  grind

end TsSpec.Driver
