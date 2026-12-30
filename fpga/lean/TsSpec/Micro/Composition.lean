import TsSpec.Micro.Invariant

/-! The public interface, including the simultaneous raw capture and
histogram transitions. No assumption on the contents of unreset RAM. -/
namespace TsSpec.Micro.Public
open Engine Registers

structure Valid (s : State) : Prop where
  engine : Safe s.eng s.raw.cal.packed
  sync : s.raw.cal.busy → s.eng.c.phase = 1 ∧ s.raw.cal.age ≤ 65576
  hist : s.eng.c.phase ≠ 0 → s.port.histogram = s.eng.c.auto
  measured : s.eng.c.phase ≠ 0 → s.eng.c.phase ≠ 1 → s.eng.c.auto → s.raw.cal.done

def Invariant (s : State) (src : Integrated.Sources) := Integrated.Invariant s.raw src ∧ Valid s

variable {s : State} {i : Input} {f : Bool}

theorem requested (s : State) (i : Input) :
    go s.eng (table s i) → (table s i).requested < 2 := by
  simp only [go,CalControl.accept,Engine.control,table]; bv_decide

theorem reset_valid (s : State) (low : i.resetN = false) (f : Bool) :
    Valid (step s ⟨f,true⟩ i) := by
  have z : (step s ⟨f,true⟩ i).eng.c.phase = 0 := by
    simp [step,Engine.step,CalControl.step,sys,Engine.control,table,pins,low]
  refine ⟨Engine.reset (i := table s i) low _ _,?_,by simp [z],by simp [z]⟩
  simp [step,Integrated.step,System.step,Calibration.step,rawIn,low]

def calPins (s : State) (i : Input) :=
  {System.calIn (Integrated.shared s.raw) i.p (Integrated.command (rawIn s i)) with resetN := i.resetN}

theorem burst_accept (s : State) (i : Input) (h : Valid s) :
    Calibration.accept s.raw.cal (calPins s i) =
      (go s.eng (table s i) && (table s i).command == 1) := by
  have sync := h.sync
  have same : System.idle (Integrated.shared s.raw) i.p = System.idle s.raw i.p := rfl
  have mask (x : BitVec 2) (k : BitVec 5) : (1#2 <<< k &&& x != 0) = (x &&& 1#2 <<< k != 0) := by bv_decide
  by_cases ch : Port.rawData (portIn s i) = i.a.value <;>
    cases active : (rawIn s i).active <;>
    simp only [Calibration.accept,Calibration.one,calPins,System.calIn,same,
      show (Integrated.shared s.raw).reg = s.raw.reg from rfl,Integrated.command,
      active,Bool.false_eq_true,ite_false,ite_true,Integrated.noop,System.Access.write,
      System.Access.select _ CAL (by decide),Integrated.noop_address] <;>
    simp only [rawIn,address] at active ⊢ <;>
    (try rw [ch]) <;>
    simp only [portIn,go,Engine.control,CalControl.accept,CalControl.busy,table,pins,
      Port.rawWrite,Port.rawData,Port.command,Port.requested,Port.write,Port.sel,
      mask,CAL,ENABLE,FALLING,CLKSEL] at active ch ⊢ <;> bv_decide

theorem frozen (s : State) (i : Input) (f : Bool) (v : Valid s) (run : i.resetN)
    (off : s.eng.c.phase ≠ 1) : (step s ⟨f,true⟩ i).raw.cal.packed = s.raw.cal.packed := by
  have z : s.raw.cal.busy = false := Bool.eq_false_iff.mpr fun b => off (v.sync b).1
  simp [step,Integrated.step,System.step,Calibration.State.packed,Calibration.step,
    Calibration.finish,Integrated.shared,z,rawIn,run]

theorem valid_next (v : Valid s) (run : i.resetN) (f : Bool) : Valid (step s ⟨f,true⟩ i) := by
  have goEq := burst_accept s i v
  have sync := v.sync
  have hist := v.hist
  have measured := v.measured
  have burst := v.engine.burst
  have ready : (table s i).ready = ((calPins s i).locked && !(calPins s i).switching) := rfl
  have counting : (table s i).counting = s.raw.cal.busy := rfl
  have done : (table s i).measured = s.raw.cal.done := rfl
  have command : Port.command (portIn s i) = (table s i).command := rfl
  have reset : (table s i).resetN := run
  have reset' : (calPins s i).resetN := run
  have raw : (step s ⟨f,true⟩ i).raw.cal = Calibration.step s.raw.cal ⟨f,true⟩ (calPins s i) := rfl
  have eng : (step s ⟨f,true⟩ i).eng = Engine.step s.eng (table s i) := rfl
  refine ⟨v.engine.next (i := table s i) run (requested s i) (frozen s i f v run),?_,?_,?_⟩
  · rw [raw,eng]
    simp only [Calibration.step,Calibration.abort,Calibration.finish,Engine.step,CalControl.step,
      CalControl.advance,sys,ite_true,go,Engine.control,CalControl.accept,CalControl.busy] at goEq ⊢
    bv_decide
  · rw [eng]
    change _ → (Port.step s.port ⟨f,true⟩ (portIn s i)).histogram = _
    have a : (portIn s i).accept = go s.eng (table s i) := rfl
    have b : (portIn s i).resetN := run
    simp only [Port.step,a,b,command,Engine.step,CalControl.step,CalControl.advance,Engine.control,go,
      CalControl.accept,sys,ite_true]
    bv_decide
  · rw [raw,eng]
    simp only [Calibration.step,Calibration.abort,Calibration.finish,Engine.step,CalControl.step,
      CalControl.advance,sys,ite_true,go,Engine.control,CalControl.accept,CalControl.busy] at goEq ⊢
    bv_decide


def advance (s : State) (src : Integrated.Sources) (h : System.History) (i : Input) (e : Edges) :=
  Integrated.advance s.raw src h (rawIn s i) e

theorem start (s : State) (h : System.History) (i : Input) (f : Bool)
    (init : initial s) (low : i.resetN = false) :
    Invariant (step s ⟨f,true⟩ i) (advance s (fun _ => {}) h i ⟨f,true⟩) :=
  ⟨Integrated.start s.raw h (rawIn s i) f init low,reset_valid s low f⟩

theorem preserves (s : State) (src : Integrated.Sources) (h : System.History) (i : Input) (e : Edges)
    (inv : Invariant s src) (ack : s.raw.reg.received.last ≠ s.raw.reg.done →
      s.raw.reg.received.last = s.raw.reg.request)
    (hold : i.resetN → s.raw.snap.busy → (Integrated.command (rawIn s i)).read NOW_LO) :
    Invariant (step s e i) (advance s src h i e) := by
  refine ⟨Integrated.preserves_on_reset _ _ _ _ _ inv.1 ack hold,?_⟩
  obtain ⟨f,_|_⟩ := e
  · exact ⟨inv.2.engine,inv.2.sync,inv.2.hist,inv.2.measured⟩
  cases r : i.resetN
  · exact reset_valid _ r _
  · exact valid_next inv.2 r _

theorem fast_only (s : State) (src : Integrated.Sources) (h : System.History) (i : Input) (f : Bool)
    (inv : Invariant s src) :
    let u := Integrated.shared s.raw
    let t := step s ⟨f,false⟩ i
    let b := System.view u h
    let x := System.background u i.p f
    x.Sources System.device b 2 f false (fun k => Capture.sample k (System.captureIn u i.p k))
      src (advance s src h i ⟨f,false⟩) ∧
    System.view t.raw h = {b with remaining := x.remaining} ∧ t.eng = s.eng ∧ t.port = s.port := by
  obtain ⟨a,b⟩ := Integrated.fast_only s.raw src h (rawIn s i) f inv.1
  exact ⟨a,b,rfl,rfl⟩

/-- A strict bound through the physical measurement, two passes and both
divisions. Fast edges between system edges leave this measure unchanged. -/
def remaining (s : State) : Nat :=
  if s.eng.c.phase = 1 then
    if s.raw.cal.busy then 140000 - s.raw.cal.age.toNat else 65536
  else (rank s.eng).toNat

theorem decreases (v : Valid s) (run : i.resetN) (busy : s.eng.c.phase ≠ 0)
    (more : (step s ⟨f,true⟩ i).eng.c.phase ≠ 0) :
    remaining (step s ⟨f,true⟩ i) < remaining s := by
  let t := step s ⟨f,true⟩ i
  have ph : t.eng.c.phase = CalControl.advance s.eng.c (Engine.control s.eng (table s i)) := by
    simp [t,step,Engine.step,CalControl.step,sys,Engine.control,table,pins,run]
  change t.eng.c.phase ≠ 0 at more
  have ready : (table s i).ready := by simp only [CalControl.advance,Engine.control] at ph; bv_decide
  have notDefault : s.eng.c.phase ≠ 10 := by simp only [CalControl.advance] at ph; bv_decide
  have age : s.raw.cal.busy → t.raw.cal.busy → t.raw.cal.age.toNat = s.raw.cal.age.toNat + 1 := by
    intro b _
    have bd := (v.sync b).2
    change s.raw.cal.age.toNat ≤ 65576 at bd
    simp [t,step,Integrated.step,System.step,Calibration.step,Calibration.accept,Integrated.shared,b]
    omega
  have wait : t.eng.c.phase = 1 ↔ s.eng.c.phase = 1 ∧ s.raw.cal.busy := by
    have eq : (Engine.control s.eng (table s i)).counting = s.raw.cal.busy := rfl
    have yes : (Engine.control s.eng (table s i)).ready := ready
    simp only [CalControl.advance] at ph; bv_decide
  change remaining t < remaining s
  unfold remaining
  by_cases b : s.eng.c.phase = 1
  · rw [ite_eq_left b]
    cases active : s.raw.cal.busy
    · rw [ite_eq_right (show t.eng.c.phase ≠ 1 by bv_decide)]
      exact (rank t.eng).isLt
    · rw [ite_eq_left (wait.mpr ⟨b,active⟩)]
      have lim := (v.sync active).2
      change s.raw.cal.age.toNat ≤ 65576 at lim
      simp only [ite_true]
      split
      · rename_i hb; have a := age active hb; omega
      · omega
  · rw [ite_eq_right b,ite_eq_right (show t.eng.c.phase ≠ 1 by bv_decide)]
    exact progress (i := table s i) (v.engine.work busy b notDefault) run ready more

end TsSpec.Micro.Public
