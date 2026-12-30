import TsSpec.Micro.Command

/-! One accepted command through its first return to idle. Inputs on
intervening edges are unrestricted, including reads and other writes.
A synchronous reset starts a new history. -/
namespace TsSpec.Micro.Public
open Engine Driver Registers

def op (w : Bus.Word) := w &&& 0x1900

structure Pending (s : State) (w : Bus.Word) (t : State) : Prop where
  busy : t.eng.c.phase ≠ 0
  ch : t.eng.c.channel = w.extractLsb' 0 5
  rows : (config t).active = (config s).active
  lo : t.eng.d.lo = s.eng.d.lo
  hi : t.eng.d.hi = s.eng.d.hi
  auto : t.eng.c.auto = (op w == 0x100)
  restore : t.eng.c.phase = 10 ↔ op w = 0x800
  complete : op w = 0x1000 → s.raw.reg.ch = w.extractLsb' 0 5 ∧
    s.eng.d.haveLo = 15 ∧ s.eng.d.haveHi = 15
  legal : op w = 0x100 ∨ op w = 0x800 ∨ op w = 0x1000

variable {s t : State} {w : Bus.Word} {i : Input} {f : Bool}

theorem unchanged (v : Valid s) (run : i.resetN)
    (no : (step s ⟨f,true⟩ i).eng.c.done = false) :
    (config (step s ⟨f,true⟩ i)).active = (config s).active := by
  have r : (Engine.control s.eng (table s i)).resetN := run
  apply same _ _ _ run v <;>
    simp only [step,Engine.step,CalControl.step,pub,romSel,sys,ite_true] at no ⊢ <;> bv_decide

theorem begin_command (v : Valid s) (run : i.resetN) (g : go s.eng (table s i)) (f : Bool) :
    let t := step s ⟨f,true⟩ i
    Pending s i.a.value t ∨ (Result s t i.a.value none ∧ decision s i.a.value none true = none) := by
  let t := step s ⟨f,true⟩ i
  have a := g
  simp only [go,CalControl.accept,CalControl.busy,Engine.control] at a
  have idle : s.eng.c.phase = 0 := by bv_decide
  have auto : (table s i).command = 1 ↔ op i.a.value = 0x100 := by
    simp only [table,pins,Port.command,op] at a ⊢; bv_decide
  have rom : (table s i).command = 2 ↔ op i.a.value = 0x800 := by
    simp only [table,pins,Port.command,op] at a ⊢; bv_decide
  have replace : (table s i).command = 4 ↔ op i.a.value = 0x1000 := by
    simp only [table,pins,Port.command,op] at a ⊢; bv_decide
  have ok : op i.a.value = 0x100 ∨ op i.a.value = 0x800 ∨ op i.a.value = 0x1000 := by bv_decide
  have c : t.eng.c.channel = i.a.value.extractLsb' 0 5 := by
    change CalControl.accept _ _ = true at g
    simp only [t,step,Engine.step,CalControl.step,sys,ite_true,g]
    have r : (Engine.control s.eng (table s i)).resetN := run
    rw [r]; rfl
  have no : t.eng.c.done = false := by
    simp only [t,step,Engine.step,CalControl.step,sys,ite_true,CalControl.publish,CalControl.restore,
      go] at g ⊢; bv_decide
  have rows := unchanged v run no
  have clear : t.eng.d.haveLo = 0 ∧ t.eng.d.haveHi = 0 ∧ t.eng.d.lo = s.eng.d.lo ∧
      t.eng.d.hi = s.eng.d.hi := by
    simp [t,step,Engine.step,Centers.step,sys,wires,g]
  have phase : t.eng.c.phase = (bif (table s i).command == 1 then 1 else
      bif (table s i).command == 2 then 10 else
      bif Centers.complete s.eng.d (Engine.data s.eng (table s i)) then 3 else 0) := by
    have r : (Engine.control s.eng (table s i)).resetN := run
    change CalControl.accept _ _ = true at g
    simp only [t,step,Engine.step,CalControl.step,sys,ite_true,r,Bool.cond_true,CalControl.advance,g,idle]
    rfl
  have complete : Centers.complete s.eng.d (Engine.data s.eng (table s i)) =
      (s.eng.d.haveLo == 15 && s.eng.d.haveHi == 15 && s.raw.reg.ch == i.a.value.extractLsb' 0 5) := rfl
  by_cases z : t.eng.c.phase = 0
  · have bad : op i.a.value = 0x1000 ∧ ¬(s.raw.reg.ch = i.a.value.extractLsb' 0 5 ∧
        s.eng.d.haveLo = 15 ∧ s.eng.d.haveHi = 15) := by bv_decide
    right
    refine ⟨⟨z,c,no,clear.1,clear.2.1,?_⟩,?_⟩
    · intro ch _; rw [rows]; simp
    · rw [manual _ _ _ _ bad.1,ite_eq_right (by exact fun h => bad.2 h.2)]
  · left
    refine ⟨z,c,rows,clear.2.2.1,clear.2.2.2,?_,by bv_decide,by bv_decide,ok⟩
    have e : t.eng.c.auto = ((table s i).command == 1) := by
      change CalControl.accept _ _ = true at g
      simp only [t,step,Engine.step,CalControl.step,sys,ite_true,g,Bool.cond_true]
      rfl
    bv_decide

theorem Pending.next (p : Pending s w t) (v : Valid t) (run : i.resetN)
    (more : (step t ⟨f,true⟩ i).eng.c.phase ≠ 0) : Pending s w (step t ⟨f,true⟩ i) := by
  have no := ((valid_next v run f).engine.clean more).2.2
  obtain ⟨c,a,l,h⟩ := keep (i := table t i) p.busy run
  refine ⟨more,c.trans p.ch,(unchanged v run no).trans p.rows,l.trans p.lo,h.trans p.hi,
    a.trans p.auto,?_,p.complete,p.legal⟩
  rw [← p.restore]
  have b := p.busy
  simp only [step,Engine.step,CalControl.step,CalControl.advance,sys,ite_true] at more ⊢
  bv_decide

inductive During (t : State) : State → Prop
  | refl : During t t
  | edge (u : State) (e : Edges) (i : Input) : During t u → (e.sys → i.resetN) →
      (step u e i).eng.c.phase ≠ 0 → During t (step u e i)

theorem During.carry {u : State} (path : During t u) (v : Valid t) (p : Pending s w t) :
    Valid u ∧ Pending s w u := by
  induction path with
  | refl => exact ⟨v,p⟩
  | edge u e i _ run more ih =>
    obtain ⟨f,_|_⟩ := e
    · exact ⟨⟨ih.1.engine,ih.1.sync,ih.1.hist,ih.1.measured⟩,
        ⟨more,ih.2.ch,ih.2.rows,ih.2.lo,ih.2.hi,ih.2.auto,ih.2.restore,ih.2.complete,ih.2.legal⟩⟩
    · exact ⟨valid_next ih.1 (run rfl) f,ih.2.next ih.1 (run rfl) more⟩


def observation (t : State) :=
  if t.eng.c.auto && t.eng.c.phase != 1 then some (source t).hist else none

theorem Pending.choice (p : Pending s w t) (v : Valid t) (live : Bool) :
    decision s w (observation t) live =
      if live then
        if t.eng.c.phase = 10 then some (equalBins P 4) else
        if t.eng.c.phase = 1 then none else verdict (source t)
      else none := by
  have auto := p.auto
  have restore := p.restore
  have burst := v.engine.burst
  rcases p.legal with h|h|h
  · have a : t.eng.c.auto := by bv_decide
    have n : t.eng.c.phase ≠ 10 := by bv_decide
    rw [ite_eq_right (show t.eng.c.phase ≠ 10 from n)]
    by_cases b : t.eng.c.phase = 1
    · have bit : w.getLsbD 8 := by unfold op at h; bv_decide
      have o : observation t = none := by simp [observation,b]
      simp only [decision,o,CalPort.candidate,bit,b,ite_true,Option.bind_none,Option.filter_none,ite_self]
    · have o : observation t = some (source t).hist := by
        change t.eng.c.phase ≠ 1#4 at b
        simp [observation,a,b]
      rw [o,automatic s w (source t) live h a,ite_eq_right b]
  · rw [default_row s w _ _ h,ite_eq_left (restore.mpr h)]
  · obtain ⟨ch,l,u⟩ := p.complete h
    have a : t.eng.c.auto = false := by bv_decide
    have n : t.eng.c.phase ≠ 10 := by bv_decide
    have b : t.eng.c.phase ≠ 1 := by bv_decide
    have eq : (fun k => ((source s).raw k).toNat) = (source t).x := by
      funext k
      simp [source,job,Job.x,Job.raw,a,p.lo,p.hi]
    rw [manual _ _ _ _ h,ite_eq_right n,ite_eq_right b,eq]
    have off : (source t).auto = false := a
    simp only [ch,l,u,verdict,off,Bool.not_false,Bool.or_true,ite_true,and_true]

theorem verdict_row (j : Job) (old : List Nat) :
    (verdict j).getD old = if (verdict j).isSome then line j.x else old := by
  unfold verdict
  split
  · simp only [Option.filter]; split <;> rfl
  · rfl

theorem Pending.finish (p : Pending s w t) (v : Valid t) (run : i.resetN)
    (endp : (step t ⟨f,true⟩ i).eng.c.phase = 0) :
    Result s (step t ⟨f,true⟩ i) w (decision s w (observation t) (table t i).ready) := by
  let u := step t ⟨f,true⟩ i
  have b := p.busy
  obtain ⟨l,h,no⟩ := v.engine.clean b
  have clear : u.eng.d.haveLo = 0 ∧ u.eng.d.haveHi = 0 := by
    change t.eng.c.phase ≠ 0#4 at b
    simp [u,step,Engine.step,Centers.step,sys,wires,Engine.data,CalControl.busy,b,l,h]
  have outcome : u.eng.c.done = (pub t.eng (table t i) || romSel t.eng (table t i)) := by
    have r : (Engine.control t.eng (table t i)).resetN := run
    simp [u,step,Engine.step,CalControl.step,sys,no,pub,romSel,r]
  have done : u.eng.c.done = (decision s w (observation t) (table t i).ready).isSome := by
    rw [p.choice v,outcome]
    cases ready : (table t i).ready
    · simp [pub,romSel,CalControl.publish,CalControl.restore,Engine.control,ready]
    by_cases rom : t.eng.c.phase = 10
    · simp [pub,romSel,CalControl.restore,Engine.control,ready,rom]
    by_cases measuring : t.eng.c.phase = 1
    · simp [pub,romSel,CalControl.publish,CalControl.restore,Engine.control,measuring]
    have work := v.engine.work b measuring rom
    have eq := work.complete (i := table t i) ⟨rfl,rfl,rfl⟩ run ready endp
    have off : romSel t.eng (table t i) = false := by
      simp only [romSel,CalControl.restore]; bv_decide
    rw [ite_eq_left rfl,ite_eq_right rom,ite_eq_right measuring,off,Bool.or_false]
    exact Bool.eq_iff_iff.mpr (eq.trans (verdict_ok (source t)).symm)
  have c := (keep (i := table t i) b run).1.trans p.ch
  refine ⟨endp,c,done,clear.1,clear.2,?_⟩
  intro ch lim
  cases yes : u.eng.c.done
  · have none : decision s w (observation t) (table t i).ready = none := by
      cases e : decision s w (observation t) (table t i).ready <;> simp_all
    rw [unchanged v run yes,p.rows,none]
    simp
  · rw [publish_row t i f run v ch lim yes b,p.rows,p.ch]
    rw [p.choice v] at done ⊢
    rw [yes] at done
    cases ready : (table t i).ready <;> rw [ready] at done
    · contradiction
    simp only [ite_true] at done ⊢
    split <;> rename_i same
    · split <;> rename_i rom
      · rfl
      · rw [ite_eq_right rom] at done
        split
        · rename_i burst; rw [ite_eq_left burst] at done; contradiction
        · rename_i burst; rw [ite_eq_right burst] at done
          rw [verdict_row,← done,ite_eq_left rfl]
    · rfl


/-- Only the actual frozen counts at the final edge enter the specification.
A failure during the measurement supplies no histogram. -/
inductive Completion (first : State) : State → Option (List Nat) → Bool → Prop
  | immediate : first.eng.c.phase = 0 → Completion first first none true
  | last (t : State) (i : Input) (f : Bool) :
      first.eng.c.phase ≠ 0 → During first t → i.resetN →
      (step t ⟨f,true⟩ i).eng.c.phase = 0 →
      Completion first (step t ⟨f,true⟩ i) (observation t) (table t i).ready

theorem transaction (s : State) (i : Input) (f : Bool) (h : System.History)
    (v : Valid s) (run : i.resetN) (accepted : go s.eng (table s i))
    {t : State} {hist : Option (List Nat)} {live : Bool}
    (trace : Completion (step s ⟨f,true⟩ i) t hist live) :
    let ref := CalPort.execute System.device (bus s h) (config s) i.a.value hist live
    t.eng.c.phase = 0 ∧ t.eng.c.channel.toNat = ref.1.cal.channel ∧
    t.eng.c.done = ref.1.cal.done ∧ (config t).lo = ref.2.lo ∧ (config t).hi = ref.2.hi ∧
    ∀ ch, ch < 2 → (config t).active ch = ref.2.active ch := by
  have ok := accepted
  rw [acceptance s i h] at ok
  apply execute _ _ _ _ _ _ (Bool.and_eq_true_iff.mp ok).2
  have start := begin_command v run accepted f
  cases trace with
  | immediate z =>
    rcases start with p|⟨r,e⟩
    · exact False.elim (p.busy z)
    · rw [e]; exact r
  | last u a g busy path reset stop =>
    rcases start with p|⟨r,_⟩
    · obtain ⟨valid,pending⟩ := path.carry (valid_next v run f) p
      exact pending.finish valid reset stop
    · exact False.elim (busy r.1)

def trace (s : State) (clk : Nat → Bool) (pin : Nat → Input) : Nat → State
  | 0 => s
  | n+1 => step (trace s clk pin n) ⟨clk n,true⟩ (pin n)

/-- The first completion in any live system-clock stream lies within
the initial measure plus one edge. Requests and lock loss are unrestricted. -/
theorem terminates (s : State) (v : Valid s) (clk : Nat → Bool) (pin : Nat → Input)
    (run : ∀ n, (pin n).resetN) :
    ∃ n hist live, n ≤ remaining s + 1 ∧ Completion s (trace s clk pin n) hist live := by
  by_cases z : s.eng.c.phase = 0
  · exact ⟨0,_,_,Nat.zero_le _,.immediate z⟩
  suffices reach : ∀ n u, trace s clk pin n = u → n + remaining u ≤ remaining s →
      Valid u → u.eng.c.phase ≠ 0 → During s u →
      ∃ k hist live, k ≤ remaining s + 1 ∧ Completion s (trace s clk pin k) hist live from
    reach 0 s rfl (by simp) v z .refl
  intro n u
  induction u using WellFounded.induction (measure remaining).wf generalizing n with
  | h u ih =>
    intro eq bound valid busy path
    let t := step u ⟨clk n,true⟩ (pin n)
    have e : trace s clk pin (n+1) = t := by rw [trace,eq]
    by_cases stop : t.eng.c.phase = 0
    · refine ⟨n+1,observation u,(table u (pin n)).ready,by omega,?_⟩
      rw [e]
      exact .last u (pin n) (clk n) z path (run n) stop
    have less : remaining t < remaining u := decreases valid (run n) busy stop
    exact ih t less (n+1) e (by omega) (valid_next valid (run n) _) stop
      (.edge u _ _ path (fun _ => run n) stop)

end TsSpec.Micro.Public
