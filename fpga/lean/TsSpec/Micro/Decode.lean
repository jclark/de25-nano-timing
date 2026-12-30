import TsSpec.Micro.System

/-! Factor the offset-based bus specification into independent register
effects. The decoder proof ranges over the entire 256-byte aperture. -/
namespace TsSpec.Micro.System
open TsSpec.Registers

def readWord (s : State) (b : Bus.State) (r : Bus.Response) (a : Access) :=
  bif a.sel ID then 0x4d435431 else
  bif a.sel INFO then device.info else
  bif a.sel FREQ then device.freq else
  bif a.sel STATUS then b.status else
  bif a.sel CTRL then BitVec.ofNat 32 b.irq.toNat else
  bif a.sel ENABLE then b.enable else bif a.sel FALLING then b.falling else
  bif a.sel NOW_LO then (Bus.snapshotRead b r).1 else
  bif a.sel NOW_HI then b.snapshot.extractLsb' 32 32 else
  bif a.sel EVT then pack (Event.evt b.queue).1 else
  bif a.sel EVT_LO then Event.lo b.queue else bif a.sel EVT_HI then Event.hi b.queue else
  bif a.sel CLKSEL then b.requested.zeroExtend 32 else
  bif a.sel REFOK then (s.reg.present.last.extractLsb' 0 4).zeroExtend 32 else
  bif a.sel MISSED then b.bank device 0 else
  bif a.sel REFFREQ then 10000000 else bif a.sel DIVMASK then device.divMask &&& device.mask else
  bif a.sel PEROUT then b.pulse.word else
  bif a.sel TARGET_LO then b.pulse.target.extractLsb' 0 32 else
  bif a.sel TARGET_HI then b.pulse.target.extractLsb' 32 32 else
  bif a.sel WIDTH_LO then b.pulse.width.extractLsb' 0 32 else
  bif a.sel WIDTH_HI then b.pulse.width.extractLsb' 32 32 else
  bif a.sel VERSION then 2 else bif a.sel IDLE then b.idle device else
  bif a.sel CHSEL then BitVec.ofNat 32 b.ch else
  bif a.sel CHINFO then device.chinfo b.ch else
  bif a.sel DIV then
    (if (device.divMask &&& device.mask).getLsbD b.ch then (b.div b.ch).zeroExtend 32 else 0) else
  bif a.sel CAL then b.cal.word else
  bif a.sel CALBIN then BitVec.ofNat 32 b.calbin else
  bif a.sel CAL_COUNT then (if b.cal.done && b.calbin < device.bins b.cal.channel then
    b.cal.counts b.calbin else 0) else
  bif a.sel UNCERTAIN then b.uncertain else 0

def writePair (x : BitVec 64) (low high : Bool) (w : Bus.Word) :=
  if low then x.extractLsb' 32 32 ++ w else if high then w ++ x.extractLsb' 0 32 else x

def program (p : Bus.Output) (ready : Bool) (a : Access) : Bus.Output :=
  if a.write PEROUT then p.command a.value ready
  else if !(a.write TARGET_LO || a.write TARGET_HI || a.write WIDTH_LO || a.write WIDTH_HI) then p
  else if p.phase != .idle then p
  else {p with target := writePair p.target (a.write TARGET_LO) (a.write TARGET_HI) a.value
               width := writePair p.width (a.write WIDTH_LO) (a.write WIDTH_HI) a.value}

def start (b : Bus.State) (a : Access) :=
  a.write CAL && a.value.getLsbD 8 && b.canStart device (a.value.extractLsb' 0 5).toNat

def switch (b : Bus.State) (a : Access) :=
  a.write CLKSEL && b.canSwitch device (a.value.extractLsb' 0 3)

def setDiv (b : Bus.State) (a : Access) :=
  a.write DIV && (b.idle device).getLsbD b.ch && device.divMask.getLsbD b.ch

def effects (b : Bus.State) (r : Bus.Response) (a : Access) : Bus.State :=
  let m := a.value &&& b.allowed device
  let now := (Bus.snapshotRead b r).2
  {b with
    queue := if a.clear then Event.clear b.queue else if a.read EVT then (Event.evt b.queue).2 else b.queue
    irq := if a.write CTRL then a.value.getLsbD 0 else b.irq
    enable := if a.write ENABLE then m else b.enable
    falling := if a.write FALLING then m else b.falling
    disabled := if a.write ENABLE || a.write FALLING then b.disabled &&& ~~~m else b.disabled
    div := if setDiv b a then fun k => if k = b.ch then a.value.extractLsb' 0 24 else b.div k else b.div
    ch := if a.write CHSEL then (a.value.extractLsb' 0 5).toNat else b.ch
    calbin := if a.write CALBIN then (a.value.extractLsb' 0 16).toNat else b.calbin
    cal := if start b a then {channel := (a.value.extractLsb' 0 5).toNat, busy := true} else b.cal
    pulse := program b.pulse b.ready a
    requested := if switch b a then a.value.extractLsb' 0 3 else b.requested
    switching := if switch b a then true else b.switching
    missed := if a.clear then fun _ => 0 else b.missed
    uncertain := if a.clear then 0 else b.uncertain
    lost := if a.clear then false else b.lost
    resetSeen := if a.clear then false else b.resetSeen
    nowFailed := if a.clear then false else if a.read NOW_LO then now.nowFailed else b.nowFailed
    snapshot := if a.read NOW_LO then now.snapshot else b.snapshot
    serial := if a.read NOW_LO then now.serial else b.serial }

-- Split a finite address space using kernel reduction on each numeral.
private theorem enumerate {P : Fin 64 → Prop} {n : Nat} (h : n < 64)
    (first : P ⟨n,h⟩) (rest : ∀ j : Fin 64, n+1 ≤ j.val → P j) :
    ∀ j : Fin 64, n ≤ j.val → P j := by
  intro j le
  by_cases eq : j.val = n
  · exact (show (⟨n,h⟩ : Fin 64) = j by exact Fin.ext eq.symm) ▸ first
  · exact rest j (by omega)

set_option maxHeartbeats 3000000 in
theorem decode (s : State) (h : History) (b : Bus.State) (a : Access) :
    let r := response s h a
    (if a.wr then Bus.write device b a.offset a.value else Bus.read device b a.offset r) =
      (if a.wr then 0 else readWord s b r a, effects b r a) := by
  dsimp only
  obtain ⟨j, wr, w⟩ := a
  have lo : 0 ≤ j.val := Nat.zero_le _
  revert lo
  revert j
  iterate 64
    refine enumerate (by decide) ?_ ?_
    rotate_left
  · intros; omega
  all_goals cases wr <;> try rfl
  all_goals
    simp (config := {ground := true}) only [effects, start, switch, setDiv, Access.clear,
      Access.read, Access.write, Access.sel, Access.offset, Bool.false_and, Bool.true_and,
      Bool.false_or, Bool.true_or, Bool.false_eq_true, ite_false, ite_true, program, Bus.read,
      Bus.write, Bus.controls, Bus.update, Bus.program, writePair, readWord, Bus.snapshotRead]
    first
    | rfl
    | simp (config := {ground := true}) [List.mem_cons, CTRL, CLEAR, ENABLE, CLKSEL, FALLING,
        PEROUT, TARGET_LO, TARGET_HI, WIDTH_LO, WIDTH_HI, CHSEL, DIV, CAL, CALBIN]
      split <;> first | rfl | simp_all

end TsSpec.Micro.System
