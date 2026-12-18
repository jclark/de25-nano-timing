import TsSpec.Micro.Path
import TsSpec.Background

/-! A channel's externally specified history and its one-record handoff.
The request can outlive both an enable and a bus reset. -/
namespace TsSpec.Micro.Capture

def record (k : Nat) (c : State) : Event.Event :=
  ⟨⟨k,c.edge,(c.data.extractLsb' 64 2).toNat⟩,c.data.extractLsb' 0 64⟩

def sample (k : Nat) (i : Input) : Option Event.Event :=
  if i.hit then some ⟨⟨k,i.fall,i.bin.toNat⟩,i.tick⟩ else none

def issue (k : Nat) (c : State) (e : Edges) (i : Input) :=
  if e.fast && selected c i && free c then sample k i else none

structure Tracks (c : State) (ack : Bool) (k : Nat) (u : Bus.Source) : Prop where
  order : Path.ordered c ack
  rise1 : u.permits 1 false = c.rising.first
  rise2 : u.permits 2 false = c.rising.last
  fall1 : u.permits 1 true = c.falling.first
  fall2 : u.permits 2 true = c.falling.last
  held : u.held = if c.request = ack then none else some (record k c)

theorem configured (c : State) (k : Nat) (init : initial c) : Tracks c false k {} := by
  have o := Path.configured c init
  simp only [initial] at init
  refine ⟨o, ?_, ?_, ?_, ?_, ?_⟩ <;> simp [Bus.Source.permits, init.1, init.2.1,
    init.2.2.1, init.2.2.2.1, init.2.2.2.2.2.2.1]

theorem permitted (c : State) (k : Nat) (e : Edges) (i : Input) (u : Bus.Source)
    (d : Bus.Device) (ch : k < d.channels) (bins : d.bins k = 4)
    (h : Tracks c i.ack k u) :
    u.Allowed d k 2 e.fast (sample k i) (issue k c e i) := by
  intro r accepted
  unfold issue selected matching at accepted
  split at accepted
  · rename_i ok
    have f : e.fast = true := by bv_decide
    have hit : i.hit = true := by bv_decide
    have m : (bif i.fall then c.falling.last else c.rising.last) = true := by
      bv_decide
    have freeNow : free c := (Bool.and_eq_true_iff.mp ok).2
    have ack : c.request = i.ack := by
      have o := h.order
      unfold Path.ordered at o
      unfold free at freeNow
      bv_decide
    refine ⟨f, by rw [h.held, ite_eq_left ack], accepted, ?_⟩
    simp only [sample, hit, ite_true, Option.some.injEq] at accepted
    subst r
    have bound : i.bin.toNat < 4 := i.bin.isLt
    cases v : i.fall <;>
      simp [Bus.Device.valid, ch, bins, bound, h.rise2, h.fall2, v] at m ⊢ <;> assumption
  · contradiction

theorem tracks_step (c : State) (k : Nat) (e : Edges) (i : Input) (u : Bus.Source)
    (b : Bus.State) (grant : Bool) (h : Tracks c i.ack k u)
    (rise : b.enable.getLsbD k = i.rising) (fall : b.falling.getLsbD k = i.falling) :
    Tracks (step c e i) (bif e.sys && grant then c.wireReq.last else i.ack) k
      (u.next b k e.fast (e.sys && grant && (c.wireReq.last != i.ack)) (issue k c e i)) := by
  constructor
  · exact Path.toggle c i e h.order grant
  case rise1 | rise2 | fall1 | fall2 =>
    cases he : e.fast <;> simp [Bus.Source.next, Bus.Source.permits, step, Sync.push,
      he, rise, fall] at * <;> first | exact h.rise1 | exact h.rise2 | exact h.fall1 | exact h.fall2
  have o := h.order
  unfold Path.ordered at o
  by_cases take : (e.fast && selected c i && free c) = true
  · have hit : i.hit := by unfold selected matching at take; bv_decide
    have fresh : (c.request ^^ true) ≠ (bif e.sys && grant then c.wireReq.last else i.ack) := by
      unfold free at take
      bv_decide
    simp only [Bus.Source.next, issue, take, ite_true, sample, hit, Option.or, step, fresh,
      ite_false, record, Bool.cond_true]
    rw [show (i.bin ++ i.tick).extractLsb' 64 2 = i.bin by bv_decide,
        show (i.bin ++ i.tick).extractLsb' 0 64 = i.tick by bv_decide]
  · have same : (c.request = (bif e.sys && grant then c.wireReq.last else i.ack)) ↔
        ((e.sys && grant && (c.wireReq.last != i.ack)) = true ∨ c.request = i.ack) := by
      bv_decide
    simp [Bus.Source.next, issue, take, step, h.held, record, Option.or]
    grind

theorem divider (c : State) (k : Nat) (e : Edges) (i : Input) (u : Bus.Source)
    (b : Bus.State) (h : Tracks c i.ack k u)
    (rem : b.remaining k = c.remaining.toNat) (div : b.div k = i.divisor) :
    (step c e i).remaining.toNat = u.phase b k 2 e.fast (sample k i) ∧
    ((issue k c e i).isSome → (Bus.matching b k).1) := by
  constructor
  · have m : (sample k i).any (fun r => u.permits 2 r.header.falling) = matching c i := by
      cases x : i.hit <;> cases y : i.fall <;>
        simp [sample, x, y, matching, h.rise2, h.fall2]
    have sub : c.remaining ≠ 0 → (c.remaining - 1).toNat = c.remaining.toNat - 1 := by
      intro pos
      rw [BitVec.toNat_sub_of_le (by bv_decide)]
      rfl
    simp only [step, Bus.Source.phase, m, Bus.matching, rem, div, selected, h.rise2, h.fall2]
    have zero : c.remaining.toNat = 0 ↔ c.remaining = 0 := by rw [← BitVec.toNat_inj (x := c.remaining) (y := 0)]; rfl
    cases e.fast <;> cases matching c i <;> simp [zero]
    · cases c.rising.last <;> cases c.falling.last <;> simp
    · split
      · rfl
      · apply sub; assumption
  · simp [issue, selected, Bus.matching, rem]
    grind

end TsSpec.Micro.Capture
