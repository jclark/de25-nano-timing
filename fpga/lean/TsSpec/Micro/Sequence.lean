import TsSpec.Micro.Operands

/-! The state of one command between the end of counting and the
publication edge. The witness records the original input, including
every staging word, while the controller reuses a single divider. -/
namespace TsSpec.Micro.Engine

def Stored (j : Job) (k : K) (ram : K → Word) :=
  ∀ r, r < k → Good j.x r ∧ ram r = packed (j.x r)
def Prev (j : Job) (k : K) (x : BitVec 34) := k ≠ 0 → x.toNat = j.x (k-1)
def After (j : Job) (k : K) (t : BitVec 26) (c : BitVec 19) :=
  j.HasData ∧ (j.auto → t.toNat = j.total ∧ (k ≠ 3 → c.toNat = j.prior (k+1)))

def Saved (j : Job) (s : State) :=
  s.c.auto = j.auto ∧ s.d.lo = j.lo ∧ s.d.hi = j.hi

inductive Work (j : Job) (s : State) : Prop
  | sum : s.c.phase = 2 → j.auto → s.d.total.toNat = j.prior s.d.k →
      s.d.cumulative = 0 → Work j s
  | load : s.c.phase = 3 → Stored j s.d.k (hidden s) → Prev j s.d.k s.d.center →
      (j.auto → s.d.total.toNat = j.total ∧ s.d.cumulative.toNat = j.prior s.d.k) → Work j s
  | prepare : s.c.phase = 4 → Stored j s.d.k (hidden s) → Prev j s.d.k s.d.center →
      After j s.d.k s.d.total s.d.cumulative → j.auto →
      s.d.midpoint.toNat = j.mid s.d.k → Work j s
  | position : s.c.phase = 5 → Stored j s.d.k (hidden s) → Prev j s.d.k s.d.center →
      After j s.d.k s.d.total s.d.cumulative → j.auto →
      Computing s.v (j.position s.d.k) → Work j s
  | validate : s.c.phase = 6 → Stored j s.d.k (hidden s) → Prev j s.d.k s.d.center →
      After j s.d.k s.d.total s.d.cumulative → (cand s).toNat = j.x s.d.k → Work j s
  | encode : s.c.phase = 7 → Stored j s.d.k (hidden s) →
      After j s.d.k s.d.total s.d.cumulative → Good j.x s.d.k →
      s.d.center.toNat = j.x s.d.k → Work j s
  | fraction : s.c.phase = 8 → Stored j s.d.k (hidden s) →
      After j s.d.k s.d.total s.d.cumulative → Good j.x s.d.k →
      s.d.center.toNat = j.x s.d.k → Computing s.v (j.phase s.d.k) → Work j s
  | store : s.c.phase = 9 → Stored j s.d.k (hidden s) →
      After j s.d.k s.d.total s.d.cumulative → Good j.x s.d.k →
      s.d.center.toNat = j.x s.d.k → s.v.bits.toNat = j.phase s.d.k → Work j s

variable {s : State} {j : Job} {i : Input}

theorem Work.bounds (w : Work j s) : 2 ≤ s.c.phase ∧ s.c.phase ≤ 9 := by
  cases w <;> bv_decide

def rank (s : State) : BitVec 16 :=
  let p := s.c.phase
  let n := s.v.left.zeroExtend 16
  let k := s.d.k.zeroExtend 16
  bif p == 2 then 2000-k else
  (3-k)*300 + (bif p == 3 then 280 else bif p == 4 then 279 else
    bif p == 5 then 150+n else bif p == 6 then 149 else bif p == 7 then 148 else
    bif p == 8 then 10+n else 9)

theorem progress (w : Work j s) (reset : i.resetN) (ready : i.ready)
    (more : (step s i).c.phase ≠ 0) : rank (step s i) < rank s := by
  obtain ⟨a,b⟩ := w.bounds
  simp only [rank,step,CalControl.step,CalControl.advance,control,wires,data,go,Centers.step,
    CalControl.accept,CalControl.busy,Divide.step,Divide.busy,sys,ite_true] at more ⊢
  bv_decide

theorem keep (busy : s.c.phase ≠ 0) (reset : i.resetN) :
    (step s i).c.channel = s.c.channel ∧ (step s i).c.auto = s.c.auto ∧
    (step s i).d.lo = s.d.lo ∧ (step s i).d.hi = s.d.hi := by
  change s.c.phase ≠ 0#4 at busy
  simp [step,CalControl.step,CalControl.accept,CalControl.busy,control,Centers.step,sys,
    wires,data,go,reset,busy]

theorem Stored.zero (j : Job) (ram : K → Word) : Stored j 0 ram := by
  intro r lt; have : ¬r < 0 := by bv_decide
  contradiction

theorem Work.next (work : Work j s) (saved : Saved j s) (counts : i.counts = j.counts)
    (lim : s.c.channel < 2) (reset : i.resetN) (ready : i.ready)
    (more : (step s i).c.phase ≠ 0) : Work j (step s i) := by
  have bd := work.bounds
  have busy : s.c.phase ≠ 0 := by bv_decide
  have no : pub s i = false := by
    simp only [pub,step,CalControl.step,CalControl.publish,CalControl.advance,control,sys,ite_true] at more ⊢
    bv_decide
  have mem := funext (private_step s i reset lim (keep busy reset).1 no)
  have gate : go s i = false := by
    simp only [go,CalControl.accept,CalControl.busy]; bv_decide
  have ph : (step s i).c.phase = CalControl.advance s.c (control s i) := by
    simp [step,CalControl.step,control,sys,reset]
  have index : (step s i).d.k = (bif s.c.phase == 9 || s.c.phase == 2 then s.d.k+1 else s.d.k) := by
    simp only [step,Centers.step,wires,data,gate,sys,ite_true]; bv_decide
  have total : (step s i).d.total = (bif s.c.phase == 2 then
      s.d.total + (j.count s.d.k).zeroExtend 26 else s.d.total) := by
    simp [step,Centers.step,wires,data,gate,sys,counts,pick_eq,Job.count]
  have cumul : (step s i).d.cumulative = (bif s.c.phase == 3 then
      s.d.cumulative + j.count s.d.k else s.d.cumulative) := by
    simp [step,Centers.step,wires,data,gate,sys,counts,pick_eq,Job.count]
  have center : (step s i).d.center = (bif s.c.phase == 6 then (cand s).setWidth 34 else s.d.center) := by
    rfl
  have div : (step s i).v = (bif s.c.phase == 4 || s.c.phase == 7 then start s i else Divide.advance s.v) := by
    simp only [step,reset]
    cases (s.c.phase == 4 || s.c.phase == 7) <;> rfl
  obtain ⟨a,l,h⟩ := saved
  have auto := (keep busy reset).2.1.trans a
  rw [ph] at more
  cases work with
  | sum p au t c =>
    have add := sum_step j s.d.k _ t
    by_cases last : s.d.k = 3
    · have wrap : s.d.k + 1 = 0 := by bv_decide
      rw [ite_eq_left last] at add
      apply Work.load
      · simp [ph,CalControl.advance,control,p,ready,last]
      · simp [index,p,last]; exact Stored.zero _ _
      · simp [Prev,index,p,last]
      · simp only [index,p,total,cumul,c]; intro _; exact ⟨add,by change (0#19).toNat = j.prior (s.d.k+1); rw [wrap]; rfl⟩
    · rw [ite_eq_right last] at add
      change s.d.k ≠ 3#2 at last
      apply Work.sum
      · simp [ph,CalControl.advance,control,p,ready,last]
      · exact au
      · simp only [index,p,total]; exact add
      · simp [cumul,p,c]
  | load p r pr low =>
    cases au : j.auto with
    | false =>
      apply Work.validate
      · simp [ph,CalControl.advance,control,p,ready,a,au]
      · simpa [index,p,mem] using r
      · simpa [index,p,center] using pr
      · simp [After,Job.HasData,au]
      · simp [cand,auto,au,index,p,Job.x,Job.raw]
        simp [step,Centers.step,wires,data,p,sys,pick_eq,h,l]
    | true =>
      obtain ⟨t,c⟩ := low au
      have enough : Centers.enough s.d := by
        simpa [CalControl.advance,control,p,ready,a,au] using more
      have size : 4096 ≤ j.total ∧ j.total < 524288 := by
        simpa [Centers.enough,BitVec.ule,BitVec.ult,t] using enough
      obtain ⟨m,n⟩ := load_step j s.d.k _ c size.2
      apply Work.prepare
      · simp [ph,CalControl.advance,control,p,ready,a,au,enough]
      · simpa [index,p,mem] using r
      · simpa [index,p,center] using pr
      · simp only [index,p,total,cumul]; exact ⟨fun _ => size,fun _ => ⟨t,n⟩⟩
      · exact au
      · simpa [step,Centers.step,wires,data,p,sys,gate,counts,pick_eq,Job.count] using m
  | prepare p r pr post au m =>
    apply Work.position
    · simp [ph,CalControl.advance,control,p,ready]
    · simpa [index,p,mem] using r
    · simpa [index,p,center] using pr
    · simpa [index,p,total,cumul] using post
    · exact au
    · simpa [div,index,p] using position_start s i j p m (post.2 au).1 (post.1 au).1
  | position p r pr post au q =>
    cases d : Divide.busy s.v
    · obtain ⟨eq,done⟩ := q.finished d
      apply Work.validate
      · simp [ph,CalControl.advance,control,p,ready,d]
      · simpa [index,p,mem] using r
      · simpa [index,p,center] using pr
      · simpa [index,p,total,cumul] using post
      · simp [cand,auto,au,div,p,index,done]
        simpa [cand,a,au] using computed s j (a.trans au) au eq
    · apply Work.position
      · simp [ph,CalControl.advance,control,p,ready,d]
      · simpa [index,p,mem] using r
      · simpa [index,p,center] using pr
      · simpa [index,p,total,cumul] using post
      · exact au
      · simpa [div,index,p] using (q.waiting d).1
  | validate p r pr post x =>
    have v : Centers.valid s.d (data s i) := by
      change (control s i).valid = true
      have rr : (control s i).ready := ready
      simp [CalControl.advance,p,rr] at more
      exact more
    have good := (check s i j x pr).mp v
    apply Work.encode
    · have rr : (control s i).ready := ready
      have vv : (control s i).valid := v
      simp [ph,CalControl.advance,p,rr,vv]
    · simpa [index,p,mem] using r
    · simpa [index,p,total,cumul] using post
    · simpa [index,p] using good
    · simp [index,p,center,x]
      exact Nat.lt_trans good.1 (by decide)
  | encode p r post g x =>
    apply Work.fraction
    · simp [ph,CalControl.advance,control,p,ready]
    · simpa [index,p,mem] using r
    · simpa [index,p,total,cumul] using post
    · simpa [index,p] using g
    · simpa [index,p,center] using x
    · simpa [div,index,p] using phase_start s i j p x
  | fraction p r post g x q =>
    cases d : Divide.busy s.v
    · obtain ⟨eq,done⟩ := q.finished d
      apply Work.store
      · simp [ph,CalControl.advance,control,p,ready,d]
      · simpa [index,p,mem] using r
      · simpa [index,p,total,cumul] using post
      · simpa [index,p] using g
      · simpa [index,p,center] using x
      · simpa [div,index,p,done] using eq
    · apply Work.fraction
      · simp [ph,CalControl.advance,control,p,ready,d]
      · simpa [index,p,mem] using r
      · simpa [index,p,total,cumul] using post
      · simpa [index,p] using g
      · simpa [index,p,center] using x
      · simpa [div,index,p] using (q.waiting d).1
  | store p r post g x q =>
    have last : s.d.k ≠ 3 := by simp [pub,CalControl.publish,control,p,ready] at no; exact no
    have out : writeWord s = packed (j.x s.d.k) := by
      rw [← x]
      exact phase_word _ _ (by rw [x]; exact g.1) (by rw [x]; exact q)
    change s.d.k ≠ 3#2 at last
    apply Work.load
    · simp [ph,CalControl.advance,control,p,ready,last]
    · simp [index,p,mem,out,Stored]
      intro k lt
      by_cases eq : s.d.k = k
      · subst k; simp [g]
      · simpa [eq] using r k (by bv_decide)
    · simp [Prev,index,p,center,x,show s.d.k + 1#2 - 1#2 = s.d.k by bv_decide]
    · intro au
      simpa [index,p,total,cumul] using And.intro (post.2 au).1 ((post.2 au).2 last)


theorem Work.complete (w : Work j s) (saved : Saved j s) (reset : i.resetN)
    (ready : i.ready) (ended : (step s i).c.phase = 0) : pub s i ↔ j.OK := by
  have cc : (control s i).ready := ready
  have r : (control s i).resetN := reset
  simp only [step,CalControl.step,CalControl.advance,sys,ite_true,r,Bool.cond_true] at ended
  cases w with
  | sum p | prepare p | position p | encode p | fraction p =>
    simp [p,cc] at ended <;> split at ended <;> contradiction
  | load p _ _ low =>
    have au : s.c.auto = true := by bv_decide
    have off : (control s i).enough = false := by bv_decide
    have a := saved.1.symm.trans au
    have no : ¬ j.HasData := by
      intro ok
      have en : Centers.enough s.d := by
        simpa [Centers.enough,BitVec.ule,BitVec.ult,(low a).1] using ok a
      exact Bool.noConfusion (off.symm.trans en)
    simp [pub,CalControl.publish,p,Job.OK,no]
  | validate p _ prev _ x =>
    have off : (control s i).valid = false := by bv_decide
    have no : ¬ j.OK := fun ok =>
      Bool.noConfusion (off.symm.trans ((check s i j x prev).mpr (ok.2 _)))
    simp [pub,CalControl.publish,p,no]
  | store p r post g =>
    have last : (control s i).last = true := by bv_decide
    have h : s.d.k = 3 := by simpa [control] using last
    refine ⟨fun _ => ⟨post.1,fun k => ?_⟩,fun _ => by simp [pub,CalControl.publish,cc,p,last]⟩
    by_cases e : k = s.d.k
    · exact e.symm ▸ g
    · exact (r k (by bv_decide)).1

theorem Work.publish (work : Work j s) (yes : pub s i) (k : K) :
    Good j.x k ∧ (if s.d.k = k then writeWord s else hidden s k) = packed (j.x k) := by
  have ph : s.c.phase = 9 ∧ s.d.k = 3 := by
    simp only [pub,CalControl.publish,control] at yes
    bv_decide
  cases work with
  | store p r post g x q =>
    split
    · rename_i e
      subst k
      refine ⟨g,?_⟩
      rw [← x]
      exact phase_word _ _ (by rw [x]; exact g.1) (by rw [x]; exact q)
    · exact r k (by bv_decide)
  | _ => bv_decide

end TsSpec.Micro.Engine
