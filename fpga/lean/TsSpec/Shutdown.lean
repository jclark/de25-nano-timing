import TsSpec.Lifetime

namespace TsSpec.Driver
open Bus Registers Memory

variable {d : Device} {m : Shared} {s t : State}

theorem During.quiet (g : During d s t) (clean : t.resetSeen = false) :
    t.irq = s.irq ∧ (s.pulse.en = false → t.pulse.en = false) := by
  induction g with
  | stop => simp
  | reset sticky rest _ => have := rest.frame.1 sticky; grind
  | next x _ _ _ ih =>
    exact ⟨(ih clean).1,fun off => (ih clean).2 (by simp [Background.advance,Background.output,off])⟩

theorem Memory.Edges.noIRQ {c} (w : Edges d s t c) (clean : t.resetSeen = false) :
    t.irq = s.irq := by
  obtain ⟨b,g,f⟩ := w.accepted
  have e := (f.keeps clean).1
  obtain ⟨a,x,y⟩ := f.writes
  apply Eq.trans (y.quiet clean).1
  have last : a.resetSeen = false := by
    have h := (y.keeps clean).1
    split at h <;> exact h
  have prev : a.irq = b.irq := (x.quiet last).1
  split <;> exact prev.trans (g.quiet e).1

theorem Halt.off (h : Halt d m s t) (clean : t.resetSeen = false) :
    t.irq = false ∧ t.enable = 0 ∧ (d.falling → t.falling = 0) ∧
      (d.perout → t.pulse.en = false) := by
  obtain ⟨a,ctrl,stop⟩ := h.writes
  obtain ⟨b,g,f⟩ := ctrl.split (by decide) (by decide)
  obtain ⟨c,edges,last⟩ := stop.writes
  have preserves : t.irq = c.irq ∧ c.resetSeen = false ∧ t.enable = c.enable ∧
      t.falling = c.falling ∧ (d.perout → t.pulse.en = false) := by
    split at last
    · rename_i cap
      obtain ⟨u,x,y⟩ := Store.split last (by decide) (by decide)
      rw [command d u cap] at y
      have z : u.resetSeen = false := (y.keeps clean).1
      have a := x.frame.2 z
      have b := y.frame.2 clean
      exact ⟨(y.quiet clean).1.trans (x.quiet z).1,(x.keeps z).1,
        b.2.2.1.trans a.2.2.1,b.2.2.2.1.trans a.2.2.2.1,
        fun _ => (y.quiet clean).2 (by simp [Bus.Output.command])⟩
    · subst c; exact ⟨rfl,clean,rfl,rfl,by grind⟩
  obtain ⟨irq,z,en,fall,output⟩ := preserves
  have first : a.resetSeen = false := edges.stable.reset z
  have low : a.irq = false := (f.quiet first).1
  have agree := (after_readback edges z (r := 0)
    (by intro j on; simp [active,Shared.fail] at on)).1
  refine ⟨irq.trans ((edges.noIRQ z).trans low),en.trans ?_,fun cap => fall.trans ?_,output⟩
  · apply BitVec.eq_of_getLsbD_eq; intro i _; exact (agree i).1
  · apply BitVec.eq_of_getLsbD_eq; intro i _; exact (agree i).2 cap

end TsSpec.Driver
