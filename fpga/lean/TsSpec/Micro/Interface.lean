import TsSpec.Micro.Readback

namespace TsSpec.Micro.Public
open Engine Registers

def stage (s : State) (i : Input) :=
  if go s.eng (table s i) || (table s i).selectCh then
    CalPort.stage (config s) 0 CHSEL 0
  else if CalControl.busy s.eng.c then config s
  else if (table s i).wrLo then CalPort.stage (config s) s.raw.reg.index.toNat CAL_LO i.a.value
  else if (table s i).wrHi then CalPort.stage (config s) s.raw.reg.index.toNat CAL_HI i.a.value
  else config s

private theorem write_half (mask : BitVec 4) (ram : Nat → Bus.Word) (idx : BitVec 16)
    (clear busy en : Bool) (w : Bus.Word) (k : K) :
    let wr := !clear && !busy && idx.ult 4 && en
    half (bif clear then 0 else bif wr then mask ||| (1#4 <<< idx) else mask)
      (fun j => bif wr && idx == BitVec.ofNat 16 j then w else ram j) k.toNat =
    if clear then none else if !busy && en && k.toNat == idx.toNat then some w
    else half mask ram k.toNat := by
  have eq : (k.toNat == idx.toNat) = (idx == BitVec.ofNat 16 k.toNat) := by
    apply Bool.eq_iff_iff.mpr
    simp only [beq_iff_eq,← BitVec.toNat_inj,BitVec.toNat_ofNat]
    omega
  simp only [eq,half]
  rcases four k with rfl|rfl|rfl|rfl <;> simp <;>
    repeat (first | rfl | (split <;> try bv_decide))

theorem staging (s : State) (i : Input) (f : Bool) (run : i.resetN) (k : K) :
    let t := step s ⟨f,true⟩ i
    (config t).lo k.toNat = (stage s i).lo k.toNat ∧
    (config t).hi k.toNat = (stage s i).hi k.toNat := by
  have notBoth : (table s i).wrLo → (table s i).wrHi = false := by
    simp only [table,Port.write,Port.sel,CAL_LO,CAL_HI]; bv_decide
  have reset : (table s i).resetN := run
  have idx : (table s i).index = s.raw.reg.index := rfl
  have word : (table s i).data = i.a.value := rfl
  have eng : (step s ⟨f,true⟩ i).eng = Engine.step s.eng (table s i) := rfl
  simp only [stage,config,eng,Engine.step,Centers.step,wires,Engine.data,sys,ite_true,write_half,
    reset,Bool.not_true,Bool.false_or,idx,word]
  cases a : go s.eng (table s i) <;> cases c : (table s i).selectCh <;>
    simp [CalPort.stage,CHSEL] <;>
    cases b : CalControl.busy s.eng.c <;> cases l : (table s i).wrLo <;>
    cases h : (table s i).wrHi <;> simp_all [CAL_LO,CAL_HI,half]


def count (s : State) (k : Nat) :=
  if s.port.histogram && s.eng.c.done then (System.histogram s.raw.cal).counts k else 0

private theorem frozen_count (t : State) (k : K) :
    BitVec.ofNat 32 (((source t).hist[k.toNat]?).getD 0) =
      (t.raw.cal.frozen k.toNat).zeroExtend 32 := by
  have widen (y : BitVec 19) : BitVec.ofNat 32 y.toNat = y.zeroExtend 32 := by
    apply BitVec.eq_of_toNat_eq
    simp
  have e : ((source t).hist[k.toNat]?).getD 0 = (t.raw.cal.frozen k.toNat).toNat := by
    have cut : (source t).count k = t.raw.cal.frozen k.toNat := by
      rcases four k with rfl|rfl|rfl|rfl <;>
        simp only [source,job,Job.count,Calibration.State.packed] <;> bv_decide
    rw [← cut]
    rcases four k with rfl|rfl|rfl|rfl <;> rfl
  rw [e,widen]

theorem counts (s : State) (i : Input) (f : Bool) (h : System.History)
    (v : Valid s) (run : i.resetN) (accepted : go s.eng (table s i))
    {u : State} {hist : Option (List Nat)} {live : Bool}
    (trace : Completion (step s ⟨f,true⟩ i) u hist live) (k : K) :
    let ref := CalPort.execute System.device (bus s h) (config s) i.a.value hist live
    count u k.toNat = if ref.1.cal.done then ref.1.cal.counts k.toNat else 0 := by
  have d := (transaction s i f h v run accepted trace).2.2.1
  dsimp only at d ⊢
  rw [← d]
  cases done : u.eng.c.done
  · simp [count,done]
  have ok := accepted
  rw [acceptance s i h] at ok
  have law := (Bool.and_eq_true_iff.mp ok).2
  unfold legal at law
  simp only [CalPort.execute,law,ite_true,count,done,Bool.and_true]
  have start := begin_command v run accepted f
  cases trace with
  | immediate z =>
    rcases start with p|⟨r,_⟩
    · exact False.elim (p.busy z)
    · have no := r.2.2.1
      rw [done] at no; contradiction
  | last t a g busy path reset stop =>
    have p : Pending s i.a.value (step s ⟨f,true⟩ i) :=
      start.resolve_right (fun r => busy r.1.1)
    obtain ⟨valid,pending⟩ := path.carry (valid_next v run f) p
    have b := pending.busy
    have hh := valid.hist b
    have label : (step t ⟨g,true⟩ a).port.histogram = t.eng.c.auto := by
      change t.eng.c.phase ≠ 0#4 at b
      simp [step,Port.step,portIn,go,CalControl.accept,CalControl.busy,b,pins,reset,hh]
    rw [label]
    cases auto : t.eng.c.auto
    · have no : op i.a.value ≠ 0x100 := by
        have e := pending.auto; bv_decide
      change i.a.value &&& 6400#32 ≠ 256#32 at no
      simp [no]
    · have yes : op i.a.value = 0x100 := by have e := pending.auto; bv_decide
      have phase : t.eng.c.phase ≠ 1 := by
        have old := (valid.engine.clean b).2.2
        simp only [step,Engine.step,CalControl.step,sys,ite_true,CalControl.publish,
          CalControl.restore] at done; bv_decide
      have measured := valid.measured b phase auto
      have quiet : t.raw.cal.busy = false :=
        Bool.eq_false_iff.mpr fun x => phase (valid.sync x).1
      have frozen : (step t ⟨g,true⟩ a).raw.cal.frozen = t.raw.cal.frozen := by
        simp [step,Integrated.step,System.step,Calibration.step,Integrated.shared,rawIn,reset,
          Calibration.finish,quiet]
      have same : (step t ⟨g,true⟩ a).raw.cal.done := by
        have off : Calibration.accept t.raw.cal (calPins t a) = false := by
          rw [burst_accept t a valid]
          simp only [go,CalControl.accept,CalControl.busy]; bv_decide
        change (Calibration.step t.raw.cal ⟨g,true⟩ (calPins t a)).done = true
        have r : (calPins t a).resetN := reset
        simp [Calibration.step,off,Calibration.abort,quiet,Calibration.finish,measured,r]
      unfold op at yes
      have obs : observation t = some (source t).hist := by
        change t.eng.c.phase ≠ 1#4 at phase
        simp [observation,auto,phase]
      simp only [yes,obs,ite_true,System.histogram,same,frozen,Option.getD_some]
      exact (frozen_count t k).symm


theorem reset_config (s : State) (i : Input) (f : Bool) (low : i.resetN = false) :
    config (step s ⟨f,true⟩ i) = CalPort.reset System.device := by
  let t := step s ⟨f,true⟩ i
  have row (c : Bool) (k : K) : value (visible t.eng c k) = ((2*k.toNat+1)*P+4)/8 := by
    have z : t.eng.b.custom = 0 := by
      simp [t,step,Engine.step,Banks.step,sys,table,pins,low]
    have deflt : visible t.eng c k = Centers.nominal (Centers.rom k) := by
      unfold visible; rw [z]; cases c <;> rfl
    rw [deflt]
    exact (congrArg value (Centers.defaults k)).trans (decode _ (by unfold P; omega))
  have clear : t.eng.d.haveLo = 0 ∧ t.eng.d.haveHi = 0 := by
    simp [t,step,Engine.step,Centers.step,sys,wires,Engine.data,table,pins,low]
  change config t = _
  simp only [config,line,row,clear.1,clear.2]
  have empty (r : Nat → Bus.Word) : half 0 r = fun _ => none := by funext k; simp [half]
  rw [empty,empty]; rfl

/-- On every live system edge the raw engine supplies the concurrent
background and the public wrapper supplies the visible reply, staging,
command acceptance, status and active arrays. -/
def Cycle (s : State) (src : Integrated.Sources) (h : System.History) (i : Input) (f : Bool) :=
  let t := step s ⟨f,true⟩ i
  Integrated.Cycle s.raw src h (rawIn s i) f ∧
  Valid t ∧
  go s.eng (table s i) = (i.active && i.a.write CAL && legal (bus s h) i.a.value) ∧
  (∀ k : K, (config t).lo k.toNat = (stage s i).lo k.toNat ∧
    (config t).hi k.toNat = (stage s i).hi k.toNat) ∧
  (i.a.wr = false → i.active → System.accepted (Integrated.shared s.raw) i.a →
    t.raw.reg.valid ∧ ∀ r, result t r = reply s h i.a) ∧
  (s.eng.c.phase = 0 → go s.eng (table s i) = false →
    t.eng.c = s.eng.c ∧ t.port.histogram = s.port.histogram) ∧
  (s.eng.c.phase = 0 ∨ t.eng.c.done = false → (config t).active = (config s).active) ∧
  (s.eng.c.phase ≠ 0 → t.eng.c.phase ≠ 0 → remaining t < remaining s)

theorem cycle (s : State) (src : Integrated.Sources) (h : System.History) (i : Input) (f : Bool)
    (inv : Invariant s src) (run : i.resetN) : Cycle s src h i f := by
  refine ⟨Integrated.cycle _ _ _ _ _ inv.1 run,valid_next inv.2 run f,acceptance s i h,
    staging s i f run,?_,?_,?_,decreases inv.2 run⟩
  · intro rd a ready
    have active : (rawIn s i).active := by simp [rawIn,a,rd]
    have hw := (Integrated.implements_bus s.raw (rawIn s i) h f inv.1.1 inv.1.2.1 run active ready).1
    have wr : (rawIn s i).a.wr = false := rd
    rw [wr] at hw
    exact ⟨hw,read s src h i f inv run rd a ready⟩
  · intro idle no
    have r : (Engine.control s.eng (table s i)).resetN := run
    have a : CalControl.accept s.eng.c (Engine.control s.eng (table s i)) = false := no
    constructor
    · simp [step,Engine.step,CalControl.step,CalControl.advance,CalControl.busy,CalControl.publish,
        CalControl.restore,sys,idle,r,a]
      exact congrArg (fun x => CalControl.State.mk x s.eng.c.auto s.eng.c.done s.eng.c.channel) idle.symm
    · simp [step,Port.step,portIn,no,pins,run]
  · rintro (idle|no)
    · exact same s i f run inv.2 (by simp [pub,CalControl.publish,idle])
        (by simp [romSel,CalControl.restore,idle])
    · exact unchanged inv.2 run no

end TsSpec.Micro.Public
