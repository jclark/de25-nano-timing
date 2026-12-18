import TsSpec.Driver

/-! Timestamp order for one interval without a counter wrap.
Count fast edges at the capture boundary, independently of FIFO service.
A held record can be arbitrarily old. -/
namespace TsSpec.Bus

abbrev Inputs := Nat → Source

/-- Effective enables at a receiving edge. Each edge mask bit may
sample the command or retain its previous observation. -/
def Observed (d : Device) (b : State) (src : Inputs) (m : State) :=
  m = {b with enable := m.enable, falling := m.falling} ∧
  ∀ k, k < d.channels →
    (m.enable.getLsbD k = b.enable.getLsbD k ∨
      m.enable.getLsbD k = (src k).permits 1 false) ∧
    (m.falling.getLsbD k = b.falling.getLsbD k ∨
      m.falling.getLsbD k = (src k).permits 1 true)

def present (d : Device) (b : State) (src : Inputs) (r : Event.Event) :=
  r ∈ b.queue.fifo ∨ ∃ k, k < d.channels ∧ (src k).held = some r

/-- The access itself can only keep, pop or clear the pre-existing
queue. Concurrent grants enter via Background. A fast-only edge may
change the divider but leaves the queue alone. -/
inductive History (d : Device) : Nat → State → Inputs → Prop where
  | start {n b src} (empty : b.queue.fifo = []) (noneHeld : ∀ k, (src k).held = none) :
      History d n b src
  | edge {n b src t dst latency fast sys sample} (prev : History d n b src)
      (x : Background) (legal : x.Legal d b src)
      {m : State} (seen : Observed d b src m)
      (trans : x.Sources d m latency fast sys sample src dst)
      (time : ∀ k r, fast → sample k = some r → r.tick.toNat ≤ n)
      (queue : ∀ r ∈ t.queue.fifo, r ∈ b.queue.fifo ∨ (sys ∧ x.arrival = some r)) :
      History d (n + fast.toNat) t dst

theorem History.past {d : Device} {n : Nat} {b : State} {src : Inputs}
    (h : History d n b src) (r : Event.Event) (has : present d b src r) :
    r.tick.toNat < n := by
  induction h with
  | start empty noneHeld => simp [present, empty, noneHeld] at has
  | @edge n b src t dst latency fast sys sample prev x legal m seen trans time queue ih =>
    have old : present d b src r → r.tick.toNat < n + fast.toNat :=
      fun p => Nat.lt_of_lt_of_le (ih p) (Nat.le_add_right _ _)
    rcases has with inQ | ⟨k, bound, held⟩
    · rcases queue r inQ with earlier | ⟨_, got⟩
      · exact old (.inl earlier)
      obtain ⟨_,_,valid,fromSlot⟩ := legal.arrival r got
      exact old (.inr ⟨_,valid.1,fromSlot⟩)
    · obtain ⟨issue,retire,ok,_,eq,_⟩ := trans.update k bound
      rw [eq] at held
      cases first : issue with
      | none =>
        cases retire <;> simp [Source.next, first, Option.or] at held
        exact old (.inr ⟨k,bound,held⟩)
      | some e =>
        simp [Source.next, first, Option.or] at held
        subst e
        obtain ⟨clock,_,hit,_⟩ := ok r first
        have prior := time k r clock hit
        simpa [clock] using Nat.lt_succ_of_le prior

end TsSpec.Bus
namespace TsSpec.Driver
open Bus

theorem no_previous_selection {d : Device} {c c' : Config} {k count : Nat}
    {up down bad : Bool} {w : Interval} {s t atIdle entry final : State}
    {src : Inputs} {out : List Event.Event}
    (change : Change d c k up down s t c' (some (atIdle,w))) (bound : k < d.channels)
    (history : History d w.boundary atIdle src)
    (run : irq d c' bad entry final count out) :
    ∀ r ∈ out, r.header.channel = k → ¬present d atIdle src r := by
  intro r sent ch old
  have filtered := (irq_after_change change bound run).2.2 r sent ch
  exact filtered.2.2 ⟨r.tick.toNat, Nat.le_refl _, history.past r old⟩

end TsSpec.Driver
