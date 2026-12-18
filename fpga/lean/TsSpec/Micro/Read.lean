import TsSpec.Micro.Decode

namespace TsSpec.Micro.System
open TsSpec.Registers

def valid (s : State) :=
  Ring.level s.fifo ≤ 2 ∧
  s.cal.mask = (bif s.cal.busy then Calibration.one s.cal.channel else 0) ∧
  (s.snap.busy → Fabric.busy s.reg = false)

theorem address (s : State) (p : Pins) (a : Access) (o : Nat) (bound : o < 256) :
    Fabric.addr (wires s p a) o = a.sel o := by
  exact (a.select o bound).symm

theorem idle_word (s : State) (p : Pins) (h : History) :
    (view s h).idle device = (idle s p).zeroExtend 32 := by
  have m : device.mask = 3 := by decide
  simp only [Bus.State.idle, view, idle, pair, Capture.idle, Capture.off, captureIn, m]
  bv_decide

theorem status_word (s : State) (p : Pins) (h : History) (a : Access) (ok : valid s) :
    (view s h).status = Fabric.status s.reg (wires s p a) := by
  have level : BitVec.ofNat 13 (Ring.view s.fifo).fifo.length = (Ring.level s.fifo).zeroExtend 13 := by
    have cases : Ring.level s.fifo = 0 ∨ Ring.level s.fifo = 1 ∨ Ring.level s.fifo = 2 := by
      have := ok.1
      bv_decide
    rcases cases with eq | eq | eq <;> simp [Ring.view, Ring.empty, eq]
  simp only [Bus.State.status, view, Fabric.status, wires, level]
  bv_decide

theorem now (s : State) (h : History) (a : Access) (ok : valid s)
    (ready : Snapshot.stall s.snap (snapIn s a) = false) (rd : a.read NOW_LO) :
    Bus.snapshotRead (view s h) (response s h a) =
      (Snapshot.low s.snap, {view s h with
        snapshot := if Snapshot.expired s.snap then 0 else s.snap.sample
        serial := h.serial + 1, nowFailed := s.snap.failed || Snapshot.expired s.snap}) := by
  cases time : Snapshot.expired s.snap
  · have done : Snapshot.done s.snap := by simpa [Snapshot.stall, snapIn, rd, time] using ready
    have stable := ok.2.2 (Bool.and_eq_true_iff.mp done).1
    have limit : s.snap.elapsed.toNat < 256 := by
      have : s.snap.elapsed < 256#9 := by simpa [Snapshot.expired] using time
      exact this
    simp [Bus.snapshotRead, response, view, Snapshot.low, time, stable,
      show s.snap.elapsed.toNat * 10 < 10000 by omega]
  · simp [Bus.snapshotRead, response, view, Snapshot.low, time]

theorem bins (s : State) (p : Pins) (h : History) (a : Access) :
    (if (view s h).cal.done && (view s h).calbin < device.bins (view s h).cal.channel then
       (view s h).cal.counts (view s h).calbin else 0) = Fabric.calCount s.reg (wires s p a) := by
  have lt : s.reg.index.ult 4 = decide (s.reg.index.toNat < 4) := by
    apply Bool.eq_iff_iff.mpr
    rw [BitVec.ult_iff_lt, decide_eq_true_eq]; rfl
  simp only [view, histogram, device, Fabric.calCount, wires, lt]
  by_cases small : s.reg.index.toNat < 4
  · have vals : s.reg.index = 0 ∨ s.reg.index = 1 ∨ s.reg.index = 2 ∨ s.reg.index = 3 := by
      have hlt : s.reg.index < 4#16 := small
      bv_decide
    rcases vals with eq | eq | eq | eq <;> by_cases done : s.cal.done = true <;>
      simp [Calibration.State.packed, eq, done] <;> bv_decide
  · simp [small]

theorem indexed (s : State) (h : History) :
    device.chinfo (view s h).ch = (bif s.reg.ch.ult 2 then 0x10004 else 0) ∧
    (if (device.divMask &&& device.mask).getLsbD (view s h).ch then
      ((view s h).div (view s h).ch).zeroExtend 32 else 0) = (Fabric.divisor s.reg).zeroExtend 32 := by
  have mask : device.divMask &&& device.mask = 3 := by decide
  have tests : ∀ k : BitVec 5, k.ult 2 = decide (k.toNat < 2) ∧
      (k == 0) = decide (k.toNat = 0) ∧ (k == 1) = decide (k.toNat = 1) := by decide
  obtain ⟨lt,zero,one⟩ := tests s.reg.ch
  simp only [mask, view, Bus.Device.chinfo, divs, Fabric.divisor, lt, zero, one]
  rcases show s.reg.ch.toNat = 0 ∨ s.reg.ch.toNat = 1 ∨ 2 ≤ s.reg.ch.toNat by omega with k | k | k
  · simp [device, k]
  · simp [device, k]
  · simp [device, Nat.not_lt.mpr k, show s.reg.ch.toNat ≠ 0 by omega, show s.reg.ch.toNat ≠ 1 by omega]

theorem data (s : State) (p : Pins) (h : History) (a : Access) (ok : valid s)
    (ready : Snapshot.stall s.snap (snapIn s a) = false) (rd : a.wr = false) :
    Fabric.data s.reg (wires s p a) = readWord s (view s h) (response s h a) a := by
  have bank : (view s h).bank device 0 =
      0#16 ++ s.fifo.missed.extractLsb' 0 8 ++ s.fifo.missed.extractLsb' 8 8 := by
    simp [Bus.State.bank, view, device]
  have pulse : (view s h).pulse.word = Periodic.status s.pulse :=
    Periodic.status_read s.pulse (view s h) device rfl
  have sample (x : Bus.Word) : (bif a.sel NOW_LO then (Bus.snapshotRead (view s h) (response s h a)).1
      else x) = (bif a.sel NOW_LO then Snapshot.low s.snap else x) := by
    by_cases n : a.sel NOW_LO
    · rw [now s h a ok ready (by simp [Access.read, rd, n]), n]
    · simp [n]
  have ctrl : BitVec.ofNat 32 s.reg.irqEnable.toNat =
      (BitVec.ofBool s.reg.irqEnable).zeroExtend 32 := by cases s.reg.irqEnable <;> decide
  have widen {m n : Nat} (x : BitVec m) : BitVec.ofNat n x.toNat = x.setWidth n := by
    apply BitVec.eq_of_toNat_eq; simp
  have hi : (view s h).snapshot.extractLsb' 32 32 = s.snap.high := by
    change (s.snap.high ++ h.low).extractLsb' 32 32 = _; bv_decide
  have cal : (view s h).cal.word =
      0#21 ++ BitVec.ofBool s.cal.done ++ BitVec.ofBool s.cal.busy ++ 0#4 ++ s.cal.channel := by
    simp only [view, Bus.Calibration.word, histogram, widen]; bv_decide
  simp (disch := decide) only [Fabric.data, address, readWord, bank, pulse, sample, status_word s p h a ok,
    idle_word s p h, (indexed s h).1, (indexed s h).2, bins s p h a, hi, cal]
  simp only [view, wires, Ring.output, Event.lo, Event.hi, Ring.view, Periodic.view, ctrl, widen]
  have info : device.info = 0x740102 := by decide
  have mask : device.divMask &&& device.mask = 3 := by decide
  simp only [info, mask, show device.freq = 400000000 from rfl]
  have unique : a.sel CHINFO → !(a.sel DIV || a.sel CAL || a.sel CALBIN || a.sel CAL_COUNT) := by
    simp [Access.sel, CHINFO, DIV, CAL, CALBIN, CAL_COUNT]; omega
  bv_decide

end TsSpec.Micro.System
