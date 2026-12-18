import TsSpec.Micro.Advance

namespace TsSpec.Micro.System
open TsSpec.Registers

theorem writeSel (s : State) (p : Pins) (a : Access) (o : Nat) (bound : o < 256) :
    Fabric.write (wires s p a) o = a.write o := by
  unfold Fabric.write
  rw [address s p a o bound]; rfl

theorem control (s : State) (p : Pins) (a : Access) (o : Nat) (bound : o < 256) :
    Fabric.control (wires s p a) o = a.write o := by
  unfold Fabric.control
  rw [writeSel s p a o bound]
  simp [wires]

theorem clear (s : State) (p : Pins) (a : Access) :
    Fabric.clear (wires s p a) = a.clear := by
  unfold Fabric.clear
  rw [control s p a CLEAR (by decide)]; rfl

theorem mask (s : State) (h : History) (ok : valid s) :
    (view s h).allowed device = (~~~s.cal.mask).zeroExtend 32 := by
  have test : ∀ k : BitVec 5,
      3#32 &&& ~~~(1#32 <<< k.toNat) = (~~~Calibration.one k).zeroExtend 32 := by decide
  have m : device.mask = 3 := by decide
  simp only [Bus.State.allowed, view, histogram, m, ok.2.1]
  by_cases busy : s.cal.busy
  · simp only [busy, ite_true, Bool.cond_true]; exact test _
  · simp [busy]

def reg (s : State) (p : Pins) (a : Access) (f : Bool) :=
  Fabric.step s.reg ⟨f,true⟩ (wires s p a)

theorem controls (s : State) (p : Pins) (h : History) (a : Access) (f : Bool) (ok : valid s) :
    let r := reg s p a f
    let b := expected s p h a f
    r.irqEnable = b.irq ∧ r.enable.zeroExtend 32 = b.enable ∧ r.falling.zeroExtend 32 = b.falling ∧
      r.ch.toNat = b.ch ∧ r.index.toNat = b.calbin ∧ r.resetSeen = b.resetSeen := by
  simp (disch := decide) only [reg, Fabric.step, ite_true, clear, control, writeSel, expected,
    Bus.Background.advance, effects, mask s h ok]
  simp only [view, wires, Fabric.merge, Fabric.mask]
  have ch (u v : BitVec 5) (c : Bool) :
      (bif c then u else v).toNat = if c then u.toNat else v.toNat := by cases c <;> rfl
  have idx (c : Bool) (w : BitVec 32) (v : BitVec 16) :
      (bif c then w.setWidth 16 else v).toNat =
        if c then (w.extractLsb' 0 16).toNat else v.toNat := by
    cases c <;> simp <;> rfl
  simp only [ch]
  refine ⟨?_, ?_, ?_, ?_, ?_⟩ <;> try bv_decide
  rw [← idx]
  congr 1
  bv_decide

theorem divider (s : State) (p : Pins) (h : History) (a : Access) (f : Bool) :
    divs (reg s p a f) = (expected s p h a f).div := by
  have bit : ∀ (u : BitVec 2) (k : BitVec 5),
      ((u.zeroExtend 32).getLsbD k.toNat && device.divMask.getLsbD k.toNat) =
        ((k == 0 && u.getLsbD 0) || (k == 1 && u.getLsbD 1)) := by decide
  have sel : setDiv (view s h) a =
      (a.write DIV && ((s.reg.ch == 0 && (idle s p).getLsbD 0) ||
        (s.reg.ch == 1 && (idle s p).getLsbD 1))) := by
    unfold setDiv
    rw [idle_word s p h, Bool.and_assoc]
    exact congrArg (fun x => a.write DIV && x) (bit (idle s p) s.reg.ch)
  simp only [expected, Bus.Background.advance, effects, sel]
  funext j
  have applyFn (b : Bool) (u v : Nat → BitVec 24) : (if b then u else v) j =
      if b then u j else v j := by cases b <;> rfl
  rw [applyFn]
  simp (disch := decide) only [reg, divs, Fabric.step, ite_true, Fabric.setDiv, writeSel]
  have merge (u : BitVec 24) : Fabric.merge (wires s p a) u = a.value.extractLsb' 0 24 := by
    simp only [Fabric.merge, Fabric.mask, wires]; bv_decide
  simp only [merge, show (wires s p a).idle = idle s p from rfl,
    show (wires s p a).resetN = true from rfl, show (view s h).ch = s.reg.ch.toNat from rfl,
    show (view s h).div = divs s.reg from rfl, divs]
  have k0 : (s.reg.ch == 0) = decide (0 = s.reg.ch.toNat) := by
    exact (show ∀ k : BitVec 5, (k == 0) = decide (0 = k.toNat) by decide) _
  have k1 : (s.reg.ch == 1) = decide (1 = s.reg.ch.toNat) := by
    exact (show ∀ k : BitVec 5, (k == 1) = decide (1 = k.toNat) by decide) _
  have cond (q : Prop) [Decidable q] (x y : BitVec 24) :
      (if q then x else y) = (bif decide q then x else y) := by
    by_cases t : q <;> simp [t]
  rcases show j = 0 ∨ j = 1 ∨ 1 < j by omega with rfl | rfl | gt
  · simp only [↓reduceIte]
    rw [cond (0 = s.reg.ch.toNat), ← k0]
    bv_decide
  · simp only [↓reduceIte]
    rw [cond (1 = s.reg.ch.toNat), ← k1]
    bv_decide
  · simp [show j ≠ 0 by omega, show j ≠ 1 by omega]; grind

def ordered (s : State) := Fabric.resync s.reg → s.reg.request = s.reg.done

theorem switch_guard (s : State) (p : Pins) (h : History) (a : Access) :
    switch (view s h) a = (a.write CLKSEL && !Fabric.busy s.reg && !s.cal.busy &&
      !(Periodic.status s.pulse).getLsbD 1 && s.reg.enable == 0 && s.reg.falling == 0 &&
      (!Fabric.lock s.reg || idle s p == 3) && (a.value.extractLsb' 0 3).ule 4) := by
  have test : ∀ k : BitVec 3, decide (0 < device.refs ∧ k.toNat ≤ device.refs) = k.ule 4 := by decide
  have m : device.mask = 3 := by decide
  simp only [switch, Bus.State.canSwitch, idle_word s p h, test, m]
  simp only [view, histogram, Periodic.view, Periodic.status]
  have align (x : BitVec 2) : (x.zeroExtend 32 == (3 : Bus.Word)) = (x == 3) := by revert x; decide
  rw [align]
  bv_decide

theorem clocks (s : State) (p : Pins) (h : History) (a : Access) (f : Bool)
    (order : ordered s) :
    let r := reg s p a f
    let b := expected s p h a f
    Fabric.lock r = b.locked ∧ Fabric.busy r = b.switching ∧
    r.selection = b.requested ∧ r.active = b.active ∧ r.failed = b.failed ∧
    (r.lost || Fabric.lostNow r) = b.lost ∧ r.health.last.getLsbD 1 = b.measured := by
  simp (disch := decide) only [reg, Fabric.step, ite_true, clear, control, expected,
    Bus.Background.advance, effects, switch_guard s p h a]
  simp only [view, background, wires, Fabric.lostNow, Fabric.lock, Fabric.busy, Sync.push,
    Fabric.resync, ordered] at order ⊢
  bv_decide

theorem irq (s : State) (p : Pins) (h : History) (a : Access) (f : Bool) :
    let b := view s h
    (reg s p a f).irq =
      (b.irq && (!b.queue.fifo.isEmpty || (b.pulse.ie && b.pulse.pend))) := by
  simp only [reg, Fabric.step, view, wires, Ring.view, Periodic.view, ite_true]
  cases Ring.empty s.fifo <;> cases (Ring.level s.fifo == 1) <;> rfl

end TsSpec.Micro.System
