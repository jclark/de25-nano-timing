import TsSpec.Micro.Projection

namespace TsSpec.Micro.Public
open Engine Driver Registers

def legal (b : Bus.State) (cmd : Bus.Word) :=
  let i := (cmd.extractLsb' 0 5).toNat
  let op := cmd &&& 0x1900
  ((op == 0x100 && System.device.canCal i) || op == 0x800 || op == 0x1000) &&
    b.ready && !b.cal.busy && (b.idle System.device).getLsbD i

theorem acceptance (s : State) (i : Input) (h : System.History) :
    go s.eng (table s i) = (i.active && i.a.write CAL && legal (bus s h) i.a.value) := by
  have idle : (bus s h).idle System.device = (System.idle s.raw i.p).zeroExtend 32 := by
    simp only [bus,System.view,Integrated.shared,Bus.State.idle,System.idle,Capture.idle,
      Capture.off,System.captureIn,System.pair,show System.device.mask = 3 from rfl]
    bv_decide
  have bit : ∀ (x : BitVec 2) (c : BitVec 5),
      (x.zeroExtend 32).getLsbD c.toNat = (x &&& 1#2 <<< c != 0) := by decide
  have can : ∀ c : BitVec 5, System.device.canCal c.toNat = c.ult 2 := by decide
  simp only [legal,idle,bit,can]
  simp only [go,CalControl.accept,Engine.control,table,pins,Port.command,
    Port.requested,Port.write,Port.sel,System.Access.write,System.Access.select _ CAL (by decide),
    bus,Bus.State.ready,System.view,Integrated.shared]
  have bd : ∀ (x : BitVec 2) (k : BitVec 5), (x &&& 1#2 <<< k != 0) → k.ult 2 := by decide
  have bound := bd (System.idle s.raw i.p) (i.a.value.extractLsb' 0 5)
  bv_decide

def decision (s : State) (cmd : Bus.Word) (hist : Option (List Nat)) (live : Bool) :=
  let c := (cmd.extractLsb' 0 5).toNat
  if live && (cmd &&& 0x1900 != 0x1000 || s.raw.reg.ch.toNat == c) then
    (CalPort.candidate System.device (config s) c cmd hist).filter (CalPort.valid 4 P)
  else none

def Result (s t : State) (cmd : Bus.Word) (d : Option (List Nat)) :=
  t.eng.c.phase = 0 ∧ t.eng.c.channel = cmd.extractLsb' 0 5 ∧
  t.eng.c.done = d.isSome ∧ t.eng.d.haveLo = 0 ∧ t.eng.d.haveHi = 0 ∧
  ∀ ch, ch < 2 → (config t).active ch =
    if ch = (cmd.extractLsb' 0 5).toNat then d.getD ((config s).active ch) else (config s).active ch

theorem execute (s t : State) (h : System.History) (cmd : Bus.Word)
    (hist : Option (List Nat)) (live : Bool) (ok : legal (bus s h) cmd)
    (matchup : Result s t cmd (decision s cmd hist live)) :
    let ref := CalPort.execute System.device (bus s h) (config s) cmd hist live
    t.eng.c.phase = 0 ∧ t.eng.c.channel.toNat = ref.1.cal.channel ∧
    t.eng.c.done = ref.1.cal.done ∧ (config t).lo = ref.2.lo ∧ (config t).hi = ref.2.hi ∧
    ∀ ch, ch < 2 → (config t).active ch = ref.2.active ch := by
  unfold legal at ok
  simp only [CalPort.execute,ok,ite_true,show (bus s h).ch = s.raw.reg.ch.toNat from rfl,
    show System.device.bins = fun _ => 4 from rfl,show periodQ32 System.device.freq = P from rfl]
  obtain ⟨z,c,d,l,u,rows⟩ := matchup
  refine ⟨z,congrArg BitVec.toNat c,?_⟩
  simp only [decision] at d rows
  cases cand : CalPort.candidate System.device (config s) (cmd.extractLsb' 0 5).toNat cmd hist with
  | none =>
    simp only [cand,Option.filter_none,ite_self,Option.getD_none] at d rows
    simp only [Option.any_none,Bool.and_false]
    exact ⟨d,by simp [config,l,half,CalPort.finish,CalPort.stage,CHSEL,funext_iff],
      by simp [config,u,half,CalPort.finish,CalPort.stage,CHSEL,funext_iff],rows⟩
  | some xs =>
    cases good : CalPort.valid 4 P xs <;>
      cases a : (live && (cmd &&& 0x1900 != 0x1000 || s.raw.reg.ch.toNat == (cmd.extractLsb' 0 5).toNat)) <;>
      simp only [cand,good,a,CalPort.finish,Option.filter,Option.any_some,Bool.false_and,
        Bool.true_and,Bool.false_eq_true,ite_true,ite_false,Option.getD_none,ite_self] at d rows ⊢ <;>
      exact ⟨d,by simp [config,l,half,CalPort.stage,CHSEL,funext_iff],
        by simp [config,u,half,CalPort.stage,CHSEL,funext_iff],rows⟩

theorem manual (s : State) (cmd : Bus.Word) (hist : Option (List Nat)) (live : Bool)
    (op : cmd &&& 0x1900 = 0x1000) :
    decision s cmd hist live =
      if live ∧ s.raw.reg.ch = cmd.extractLsb' 0 5 ∧ s.eng.d.haveLo = 15 ∧ s.eng.d.haveHi = 15 then
        (some (line (fun k => ((source s).raw k).toNat))).filter (CalPort.valid 4 P)
      else none := by
  have bits : cmd.getLsbD 8 = false ∧ cmd.getLsbD 11 = false ∧ cmd.getLsbD 12 := by bv_decide
  simp only [decision,CalPort.candidate,bits.1,bits.2.1,bits.2.2,op,ite_true,
    Bool.false_eq_true,ite_false,show System.device.bins = fun _ => 4 from rfl,stage_map]
  simp only [bne_self_eq_false,Bool.false_or,Bool.and_eq_true,beq_iff_eq,BitVec.toNat_inj]
  repeat (first | rfl | (split <;> simp_all))

theorem default_row (s : State) (cmd : Bus.Word) (hist : Option (List Nat)) (live : Bool)
    (op : cmd &&& 0x1900 = 0x800) :
    decision s cmd hist live = if live then some (equalBins P 4) else none := by
  have bits : cmd.getLsbD 8 = false ∧ cmd.getLsbD 11 := by bv_decide
  have g : CalPort.valid 4 P (equalBins P 4) := by decide
  simp only [decision,CalPort.candidate,bits.1,bits.2,op,ite_true,Bool.false_eq_true,ite_false,CalPort.reset,
    show System.device.bins = fun _ => 4 from rfl,show periodQ32 System.device.freq = P from rfl,
    Option.filter,g]
  cases live <;> rfl

def verdict (j : Job) := if decide (j.total ≥ 4096 ∧ j.total < 524288) || !j.auto then
    (some (line j.x)).filter (CalPort.valid 4 P) else none

theorem automatic (s : State) (cmd : Bus.Word) (j : Job) (live : Bool)
    (op : cmd &&& 0x1900 = 0x100) (a : j.auto) :
    decision s cmd (some j.hist) live = if live then verdict j else none := by
  have bit : cmd.getLsbD 8 := by bv_decide
  simp [decision,CalPort.candidate,bit,Setup.binCenters,verdict,automatic_line j a,
    Job.total,a,show periodQ32 System.device.freq = P from rfl]
  split <;> repeat (first | rfl | (split <;> simp_all <;> try omega))

theorem verdict_ok (j : Job) : (verdict j).isSome ↔ j.OK := by
  unfold verdict
  split
  · rename_i h
    have hd : j.HasData := by simp [Job.HasData] at *; cases a : j.auto <;> simp_all
    simp [Job.OK,hd,valid_iff]
  · rename_i h
    simp at h
    simp [Job.OK,Job.HasData,h.2]; intro a b; have := h.1 a; omega

end TsSpec.Micro.Public
