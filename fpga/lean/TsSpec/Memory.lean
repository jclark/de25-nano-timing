import TsSpec.Ownership

/-! Visibility at the driver boundary. Each bridge is a separate instance.
The queue is for ordered accesses to one peripheral. There is no common
clock for RAM publication, acceptance by a peripheral and completion of a
command inside that peripheral. -/
namespace TsSpec.Driver.Memory
open Bus Registers

structure Write where
  offset : Nat
  value : Word

structure Port where
  device : State
  pending : List Write := []

def issue (p : Port) (o : Nat) (v : Word) : Port :=
  {p with pending := p.pending ++ [⟨o,v⟩]}

/-- Releasing a spinlock publishes RAM. It leaves the bridge alone. -/
def unlock (p : Port) := p

inductive Steps (d : Device) : Port → Port → Prop where
  | stop (p) : Steps d p p
  | wait {s t q u} (gap : During d s t) (rest : Steps d ⟨t,q⟩ u) : Steps d ⟨s,q⟩ u
  | accept {s o v q u} (rest : Steps d ⟨(write d s o v).2,q⟩ u) :
      Steps d ⟨s,⟨o,v⟩ :: q⟩ u

/-- An ordered same-device read may return only after the preceding
writes have arrived. Read data and any side effect share an acceptance. -/
inductive Load (d : Device) (p : Port) (o : Nat) (r : Response) : Word → Port → Prop where
  | reply {s} (steps : Steps d p ⟨s,[]⟩) :
      Load d p o r (read d s o r).1 ⟨(read d s o r).2,[]⟩

variable {d : Device} {s t : State} {p q : Port} {o a : Nat} {v w : Word} {r : Response}

theorem Load.drained (h : Load d p o r w q) : (unlock q).pending = [] := by
  cases h; rfl

theorem Steps.empty (h : Steps d p q) (hp : p.pending = []) :
    During d p.device q.device ∧ q.pending = [] := by
  induction h with
  | stop => exact ⟨.stop _, hp⟩
  | wait gap _ ih => exact ⟨gap.join (ih hp).1, (ih hp).2⟩
  | accept => contradiction

theorem Steps.single (h : Steps d p q) (hp : p.pending = [⟨o,v⟩]) (hq : q.pending = []) :
    ∃ b, During d p.device b ∧ During d (write d b o v).2 q.device := by
  induction h with
  | stop => simp [hq] at hp
  | wait gap _ ih =>
    obtain ⟨b,g,f⟩ := ih hp hq
    exact ⟨b,gap.join g,f⟩
  | accept rest =>
    simp at hp
    obtain ⟨⟨rfl,rfl⟩,rfl⟩ := hp
    exact ⟨_,.stop _,(rest.empty rfl).1⟩

/-- Split at acceptance, not at issue. Arbitrary autonomous activity can
precede the write and follow it while the readback is in flight. -/
theorem Load.after_store (h : Load d (issue ⟨s,[]⟩ o v) a r w q) :
    ∃ b c, During d s b ∧ During d (write d b o v).2 c ∧
      read d c a r = (w,q.device) ∧ q.pending = [] := by
  cases h with
  | reply steps =>
    obtain ⟨b,g,f⟩ := steps.single (o := o) (v := v) rfl rfl
    exact ⟨b,_,g,f,rfl,rfl⟩

/-- The endpoint is the state at readback, for a side-effect-free register. -/
def Store (d : Device) (s : State) (o : Nat) (v : Word) (a : Nat) (t : State) :=
  Load d (issue ⟨s,[]⟩ o v) a {} (read d t a).1 ⟨t,[]⟩

theorem Store.split (h : Store d s o v a t) (ev : a ≠ EVT) (lo : a ≠ NOW_LO) :
    ∃ b, During d s b ∧ During d (write d b o v).2 t := by
  obtain ⟨b,c,g,f,e,_⟩ := Load.after_store h
  have eq : c = t := (read_frame d c a {} ev lo).symm.trans (congrArg Prod.snd e)
  exact ⟨b,g,eq ▸ f⟩

theorem Store.immediate (d : Device) (s : State) (o : Nat) (v : Word)
    (ev : a ≠ EVT) (lo : a ≠ NOW_LO) : Store d s o v a (write d s o v).2 := by
  let t := (write d s o v).2
  have g : Steps d (issue ⟨s,[]⟩ o v) ⟨t,[]⟩ := .accept (.stop _)
  have h := Load.reply (o := a) (r := {}) g
  rw [read_frame d t _ _ ev lo] at h
  exact h

/-- A single readback for each mask, including on the rising-only device. -/
structure Edges (d : Device) (s t : State) (c : Config) : Prop where
  writes : ∃ m, Store d s ENABLE c.rise STATUS m ∧
    (if d.falling then Store d m FALLING c.fall STATUS t else m = t)

theorem Edges.accepted {c : Config} (h : Edges d s t c) :
    ∃ b, During d s b ∧ WriteEdges d b t c := by
  obtain ⟨m,x,y⟩ := h.writes
  obtain ⟨b,g,f⟩ := x.split (by decide) (by decide)
  refine ⟨b,g,?_⟩
  cases cap : d.falling <;> simp only [cap, ite_true, Bool.false_eq_true, ite_false] at y
  · subst m
    exact ⟨t,f,by simp [cap]; exact .stop _⟩
  · obtain ⟨j,k,l⟩ := Store.split y (by decide) (by decide)
    exact ⟨j,f.join k,by simpa [cap] using l⟩

def masks (d : Device) (s : State) (c : Config) :=
  let m := (write d s ENABLE c.rise).2
  if d.falling then (write d m FALLING c.fall).2 else m

theorem Edges.immediate (d : Device) (s : State) (c : Config) :
    Edges d s (masks d s c) c := by
  refine ⟨_, Store.immediate d s ENABLE c.rise (by decide) (by decide), ?_⟩
  cases cap : d.falling <;> simp [masks,cap]
  exact Store.immediate _ _ _ _ (by decide) (by decide)

/-- On a rising-only device the final ENABLE is the last store. Without
its readback the unlock may precede acceptance, even on an idle bus. -/
def releaseEdges (d : Device) (s : State) (c : Config) :=
  let p := issue ⟨s,[]⟩ ENABLE c.rise
  unlock (if d.falling then issue p FALLING c.fall else p)

theorem missing_readback (onlyRise : d.falling = false) (c : Config)
    (different : c.rise ≠ s.enable) :
    let p := releaseEdges d s c
    Steps d (issue ⟨s,[]⟩ ENABLE c.rise) p ∧ p.pending ≠ [] ∧ p.device.enable ≠ c.rise := by
  simp only [releaseEdges,onlyRise,Bool.false_eq_true,ite_false,unlock]
  exact ⟨.stop _, by simp [issue], Ne.symm different⟩

theorem after_readback {c : Config} (h : Edges d s t c) (clean : t.resetSeen = false)
    {r : Word} (owned : Owned d s c r) : Agree d t c ∧ Owned d t c r := by
  obtain ⟨b,g,f⟩ := h.accepted
  apply Driver.rewrite f clean
  have seen : b.resetSeen = false := by
    obtain ⟨m,x,y⟩ := f.writes
    have last : m.resetSeen = false := by
      cases cap : d.falling <;> simp only [cap,ite_true,Bool.false_eq_true,ite_false] at y
      all_goals
        have z : m.resetSeen → t.resetSeen := y.frame.1
        grind
    have z : b.resetSeen → m.resetSeen := x.frame.1
    grind
  exact fun k on => ⟨(owned k on).1, g.allowed seen (owned k on).2⟩

end TsSpec.Driver.Memory
