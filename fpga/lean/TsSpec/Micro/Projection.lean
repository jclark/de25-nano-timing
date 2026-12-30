import TsSpec.Micro.Composition

namespace TsSpec.Micro.Public
open Engine Registers Driver

def value (w : Engine.Word) := (w.extractLsb' 16 34).toNat
def half (mask : BitVec 4) (ram : Nat → Bus.Word) (k : Nat) :=
  if mask.getLsbD k then some (ram k) else none

def config (s : State) : CalPort.State :=
  ⟨fun c => line (fun k => value (visible s.eng (c == 1) k)),fun _ => 0,
    half s.eng.d.haveLo s.eng.d.lo,half s.eng.d.haveHi s.eng.d.hi⟩

def bus (s : State) (h : System.History) : Bus.State :=
  let b := System.view (Integrated.shared s.raw) h
  {b with cal := {b.cal with channel := s.eng.c.channel.toNat, busy := CalControl.busy s.eng.c,done := s.eng.c.done}}

def source (s : State) := job s.eng s.raw.cal.packed

theorem decode (x : Nat) (b : x < P) : value (packed x) = x := by
  have cut (a : BitVec 34) (v : BitVec 16) : (a ++ v).extractLsb' 16 34 = a := by bv_decide
  unfold value packed
  rw [cut,BitVec.toNat_ofNat,Nat.mod_eq_of_lt (Nat.lt_trans b (by decide))]

theorem same (s : State) (i : Input) (f : Bool) (run : i.resetN) (v : Valid s)
    (no : pub s.eng (table s i) = false) (off : romSel s.eng (table s i) = false) :
    (config (step s ⟨f,true⟩ i)).active = (config s).active := by
  have eq (c : Bool) (k : K) : visible (step s ⟨f,true⟩ i).eng c k = visible s.eng c k := by
    rw [show (step s ⟨f,true⟩ i).eng = Engine.step s.eng (table s i) from rfl,
        publication _ _ _ _ run v.engine.channel]
    simp [no,off]
  simp only [config,eq]

theorem selected_eq {s : State} (v : Valid s) {ch : Nat} (b : ch < 2) :
    selected s.eng = (ch == 1) ↔ ch = s.eng.c.channel.toNat := by
  have h := v.engine.channel
  have e : s.eng.c.channel = 0 ∨ s.eng.c.channel = 1 := by bv_decide
  rcases (show ch = 0 ∨ ch = 1 by omega) with rfl|rfl <;> rcases e with e|e <;>
    simp [selected,e]

theorem publish_row (s : State) (i : Input) (f : Bool) (run : i.resetN) (v : Valid s)
    (ch : Nat) (b : ch < 2) (done : (step s ⟨f,true⟩ i).eng.c.done)
    (busy : s.eng.c.phase ≠ 0) :
    (config (step s ⟨f,true⟩ i)).active ch =
      if ch = s.eng.c.channel.toNat then
        (if s.eng.c.phase = 10 then equalBins P 4 else line (source s).x)
      else (config s).active ch := by
  have yes : pub s.eng (table s i) ∨ romSel s.eng (table s i) := by
    simp only [step,Engine.step,CalControl.step,CalControl.busy,pub,romSel,sys,ite_true] at done ⊢
    bv_decide
  let x := fun k : K => ((2*k.toNat+1)*P+4)/8
  have eq (k : K) : value (visible (step s ⟨f,true⟩ i).eng (ch == 1) k) =
      if ch = s.eng.c.channel.toNat then
        (if s.eng.c.phase = 10 then x k else (source s).x k)
      else value (visible s.eng (ch == 1) k) := by
    rw [show (step s ⟨f,true⟩ i).eng = Engine.step s.eng (table s i) from rfl,
        publication _ _ _ _ run v.engine.channel]
    simp only [selected_eq v b]
    by_cases e : ch = s.eng.c.channel.toNat
    · rcases yes with a|a
      · have p : s.eng.c.phase = 9 ∧ romSel s.eng (table s i) = false := by
          simp only [pub,romSel,CalControl.publish,CalControl.restore] at a ⊢; bv_decide
        obtain ⟨g,out⟩ := (v.engine.work busy (by bv_decide) (by bv_decide)).publish a k
        rw [ite_eq_right (by simp [p.2]),ite_eq_left ⟨a,e⟩,out,decode _ g.1]
        simp [source,e,p.1]
      · have p : s.eng.c.phase = 10 := by simp only [romSel,CalControl.restore] at a; bv_decide
        simp [a,e,p]
        exact (congrArg value (Centers.defaults k)).trans (decode (x k) (by unfold x P; omega))
    · simp [e]
  simp only [config,line,eq]
  split <;> (try split) <;> rfl

theorem stage_map (s : State) :
    (List.range 4).mapM (CalPort.entry (config s)) =
      if s.eng.d.haveLo = 15 ∧ s.eng.d.haveHi = 15 then
        some (line (fun k => ((source s).raw k).toNat)) else none := by
  have full (m : BitVec 4) : m = 15 ↔
      m.getLsbD 0 ∧ m.getLsbD 1 ∧ m.getLsbD 2 ∧ m.getLsbD 3 := by bv_decide
  have item (k : K) : CalPort.entry (config s) k.toNat =
      if s.eng.d.haveLo.getLsbD k.toNat ∧ s.eng.d.haveHi.getLsbD k.toNat then
        some ((source s).raw k).toNat else none := by
    unfold CalPort.entry config half source job Job.raw
    dsimp only
    split <;> split <;> simp_all
  rw [show List.range 4 = [(0#2).toNat,(1#2).toNat,(2#2).toNat,(3#2).toNat] by decide]
  simp only [List.mapM_cons,List.mapM_nil,item,line]
  by_cases e : s.eng.d.haveLo = 15 ∧ s.eng.d.haveHi = 15
  · simp [e.1,e.2]
  rw [ite_eq_right e]
  simp only [full] at e
  simp
  repeat (first | rfl | (split <;> simp_all))

end TsSpec.Micro.Public
