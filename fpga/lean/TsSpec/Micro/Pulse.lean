import TsSpec.Micro.Advance

namespace TsSpec.Micro.System
open TsSpec.Registers

private theorem idle_phase (p : Periodic.State) :
    ((Periodic.view p).phase == .idle) = Periodic.idle p := by
  unfold Periodic.view Periodic.idle
  cases p.arm <;> cases p.request <;> cases p.back.last <;> cases p.fired <;> rfl

private theorem armed_phase (p : Periodic.State) :
    ((Periodic.view p).phase == .armed) = p.arm := by
  simp only [Periodic.view]
  cases p.arm <;> cases Periodic.idle p <;> cases p.fired <;> rfl

private theorem keep (p : Bus.Output) (ready : Bool) (w : Bus.Word) :
    (p.command w ready).target = p.target ∧ (p.command w ready).width = p.width := by
  simp only [Bus.Output.command]
  split
  · exact ⟨rfl,rfl⟩
  · split
    · split <;> exact ⟨rfl,rfl⟩
    · exact ⟨rfl,rfl⟩

private theorem halves (a : Access) (p : Periodic.State) (ready : Bool) :
    let q := program (Periodic.view p) ready a
    q.target = (if Periodic.idle p then writePair p.target (a.write TARGET_LO)
      (a.write TARGET_HI) a.value else p.target) ∧
    q.width = (if Periodic.idle p then writePair p.width (a.write WIDTH_LO)
      (a.write WIDTH_HI) a.value else p.width) := by
  have clear : a.write PEROUT → a.write TARGET_LO = false ∧ a.write TARGET_HI = false ∧
      a.write WIDTH_LO = false ∧ a.write WIDTH_HI = false := by
    simp [Access.write, Access.sel, PEROUT, TARGET_LO, TARGET_HI, WIDTH_LO, WIDTH_HI]; grind
  by_cases ctrl : a.write PEROUT
  · obtain ⟨tl,th,wl,wh⟩ := clear ctrl
    simp [program, ctrl, tl, th, wl, wh, writePair]
    exact keep _ _ _
  · simp only [program, Bool.not_eq_true] at *
    simp only [ctrl, Bool.false_eq_true, ite_false]
    split
    · rename_i no
      simp at no
      simp [no, writePair, Periodic.view]
    · have test : ((Periodic.view p).phase != .idle) = !Periodic.idle p := by
        rw [bne, idle_phase]
      rw [test]
      cases Periodic.idle p <;> exact ⟨rfl,rfl⟩

def armed (p : Bus.Output) := p.phase == .armed

private theorem fields (p : Bus.Output) (ready : Bool) (a : Access) :
    let q := program p ready a
    let ctrl := a.write PEROUT && !a.value.getLsbD 6 &&
    (!(a.value.getLsbD 1 && a.value.getLsbD 0) || (ready && p.phase == .idle))
    let on := ready && a.value.getLsbD 1
    let arm := on && a.value.getLsbD 0
    let accept := ctrl && arm && p.phase == .idle
    armed q = (accept || (armed p && (!ctrl || arm))) ∧
      q.en = (bif ctrl then on else p.en) ∧
      q.ie = (bif ctrl then a.value.getLsbD 5 else p.ie) ∧
      q.pend = (p.pend && !(a.write PEROUT && a.value.getLsbD 6) && (!ctrl || on)) ∧
      q.fired = (p.fired && !accept) ∧ q.count = p.count := by
  simp only [program, Bus.Output.command, armed]
  cases ph : p.phase <;>
    (repeat' split) <;> simp_all (config := {ground := true}) <;> bv_decide

private theorem programmed (x : BitVec 64) (lo hi allow : Bool) (i : Periodic.Input)
    (reset : i.resetN) (mask : i.mask = 0xffffffff) (single : lo → hi = false) :
    Periodic.program i allow lo hi x = if allow then writePair x lo hi i.value else x := by
  simp only [Periodic.program, writePair, reset, mask]
  bv_decide

theorem pulse (s : State) (p : Pins) (h : History) (a : Access) (f : Bool) :
    Periodic.view (step s p a ⟨f,true⟩).pulse = (expected s p h a f).pulse := by
  let ready := Fabric.lock s.reg && !Fabric.busy s.reg
  let q := program (Periodic.view s.pulse) ready a
  let x := background s p f
  let t := Periodic.step s.pulse ⟨f,true⟩ (pulseIn s p a)
  change Periodic.view t = x.output q
  obtain ⟨target,width⟩ := halves a s.pulse ready
  obtain ⟨arm,en,ie,pend,fired,count⟩ := fields (Periodic.view s.pulse) ready a
  unfold armed at arm
  rw [idle_phase, armed_phase] at arm
  simp only [idle_phase] at fired en ie pend arm
  have tl : a.write TARGET_LO → a.write TARGET_HI = false := by
    simp [Access.write, Access.sel, TARGET_LO, TARGET_HI]; grind
  have wl : a.write WIDTH_LO → a.write WIDTH_HI = false := by
    simp [Access.write, Access.sel, WIDTH_LO, WIDTH_HI]; grind
  have pt : t.target = q.target :=
    (programmed s.pulse.target _ _ _ (pulseIn s p a) rfl rfl tl).trans target.symm
  have pw : t.width = q.width :=
    (programmed s.pulse.width _ _ _ (pulseIn s p a) rfl rfl wl).trans width.symm
  have eq : t.arm = (x.ready && !x.notice && q.phase == .armed) ∧
      t.fired = (q.fired || x.notice) ∧ t.enable = (x.ready && q.en) ∧
      t.ie = q.ie ∧ t.pend = (x.ready && q.en && x.enabled && (q.pend || x.notice)) ∧
      t.count = (if x.notice then q.count + 1 else q.count) := by
    unfold q
    rw [arm, fired, en, ie, pend, count]
    simp only [t, x, ready, background, Periodic.step, Periodic.view, pulseIn,
      ite_true]
    bv_decide
  obtain ⟨ar,fi,enable,intr,pending,cnt⟩ := eq
  have idle : Periodic.idle t = (!t.arm && !x.returning) := by
    simp only [Periodic.idle, t, Periodic.step, x, background, Sync.push, ite_true]
    bv_decide
  simp only [Periodic.view, Bus.Background.output, idle, ar, fi, enable, intr, pending, cnt, pt, pw]
  cases (x.ready && !x.notice && q.phase == .armed) <;> rfl

end TsSpec.Micro.System
