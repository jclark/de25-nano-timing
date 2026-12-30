import TsSpec.Micro.Sequence

namespace TsSpec.Micro.Engine

def job (s : State) (n : BitVec 76) : Job := ⟨s.c.auto,n,s.d.lo,s.d.hi⟩
def sound (s : State) := ∀ ch k, ∃ x, x < P ∧ visible s ch k = packed x

structure Safe (s : State) (n : BitVec 76) : Prop where
  channel : s.c.channel < 2
  table : sound s
  clean : s.c.phase ≠ 0 → s.d.haveLo = 0 ∧ s.d.haveHi = 0 ∧ s.c.done = false
  burst : s.c.phase = 1 → s.c.auto ∧ s.d.k = 0 ∧ s.d.total = 0 ∧ s.d.cumulative = 0
  work : s.c.phase ≠ 0 → s.c.phase ≠ 1 → s.c.phase ≠ 10 → Work (job s n) s

theorem nominal_ok (k : K) : ∃ x, x < P ∧ Centers.nominal (Centers.rom k) = packed x := by
  refine ⟨((2*k.toNat+1)*P+4)/8,?_,Centers.defaults k⟩
  unfold P; omega

variable {s : State} {i : Input} {n : BitVec 76}

theorem reset (off : i.resetN = false) (s : State) (n : BitVec 76) : Safe (step s i) n := by
  have p : (step s i).c.phase = 0 := by simp [step,CalControl.step,control,sys,off]
  refine ⟨?_,?_,by simp [p],by simp [p],by simp [p]⟩
  · simp [step,CalControl.step,control,sys,off]
  · intro ch k
    have z : (step s i).b.custom = 0 := by simp [step,Banks.step,sys,off]
    unfold visible
    rw [z]
    cases ch <;> exact nominal_ok k

theorem Safe.next (h : Safe s i.counts) (run : i.resetN)
    (limit : go s i → i.requested < 2) (frozen : s.c.phase ≠ 1 → n = i.counts) :
    Safe (step s i) n := by
  refine ⟨?_,?_,?_,?_,?_⟩
  · have old := h.channel
    simp only [step,CalControl.step,control,sys,ite_true,go] at limit ⊢
    bv_decide
  · intro ch k
    rw [publication s i ch k run h.channel]
    split
    · exact nominal_ok k
    split
    · rename_i yes
      have p : s.c.phase = 9 := by
        simp only [pub,CalControl.publish] at yes; bv_decide
      have w := h.work (by bv_decide) (by bv_decide) (by bv_decide)
      exact ⟨_,(w.publish yes.1 k).1.1,(w.publish yes.1 k).2⟩
    · exact h.table ch k
  · have old := h.clean
    simp only [step,CalControl.step,CalControl.advance,CalControl.accept,CalControl.busy,
      CalControl.publish,CalControl.restore,control,Centers.step,wires,data,go,sys,ite_true]
    bv_decide
  · have old := h.burst
    simp only [step,CalControl.step,CalControl.advance,CalControl.accept,CalControl.busy,
      control,Centers.step,wires,data,go,sys,ite_true]
    bv_decide
  · intro busy notBurst notRom
    have ph : (step s i).c.phase = CalControl.advance s.c (control s i) := by
      simp [step,CalControl.step,control,sys,run]
    by_cases idle : s.c.phase = 0
    · have g : go s i ∧ i.command = 4 ∧ (step s i).c.phase = 3 := by
        simp only [go,CalControl.advance,CalControl.accept,control] at ph ⊢; bv_decide
      have z : (step s i).d.k = 0 := by
        simp [step,Centers.step,sys,wires,data,g.1,idle]
      have a : (step s i).c.auto = false := by
        change CalControl.accept s.c (control s i) = true ∧ _ at g
        simp only [step,CalControl.step,sys,ite_true,g.1,Bool.cond_true]
        change (i.command == 1) = false
        simp [g.2.1]
      apply Work.load g.2.2
      · rw [z]; exact Stored.zero _ _
      · simp [Prev,z]
      · simp [job,a]
    by_cases burst : s.c.phase = 1
    · have p : (step s i).c.phase = 2 := by
        simp only [CalControl.advance] at ph; bv_decide
      have old := h.burst burst
      apply Work.sum p
      · exact (keep idle run).2.1.trans old.1
      · simp [step,Centers.step,wires,data,sys,burst,old.2.1,old.2.2.1,Job.prior,go,
          CalControl.accept,CalControl.busy]
      · simp [step,Centers.step,wires,data,sys,burst,old.2.2.2,go,
          CalControl.accept,CalControl.busy]
    have ready : i.ready := by simp only [CalControl.advance,control] at ph; bv_decide
    have notDefault : s.c.phase ≠ 10 := by simp only [CalControl.advance] at ph; bv_decide
    have w := h.work idle burst notDefault
    obtain ⟨_,a,l,u⟩ := keep idle run
    have same : job (step s i) n = job s i.counts := by simp [job,a,l,u,frozen burst]
    rw [same]
    exact w.next ⟨rfl,rfl,rfl⟩ rfl h.channel run ready busy

end TsSpec.Micro.Engine
