import TsSpec.Tables
import TsSpec.Cycles

/-! The PHC and the calibration engine get their nominal period from
the same FREQ register. The IRQ handler sees only the public words. -/
namespace TsSpec.Driver
open Bus Registers

variable {d : Device} {b : Boundary} {m : Shared} {s l h t : State} {e : Event.Event}

/-- Initial multiplier and base multiplier at probe. The counter snapshot
and the system time used to anchor the PHC are external inputs. -/
def Probe.phc (freq : Word) (tick : BitVec 64) (ns : Int) : PHC :=
  let base := periodQ32 freq
  ⟨⟨tick.toNat,ns * 2^32,base,base⟩,0,false⟩

/-- The calibrated instance of the general session model. Other proofs,
such as lock ordering, can still use arbitrary PHCs and periods. -/
def Calibrated (d : Device) (b : Boundary) :=
  ∃ tick ns, Session d (periodQ32 d.freq) (Probe.phc d.freq tick ns) b

theorem Probe.setup {x ch} (accepted : describeBins x ch = some d)
    (clear : Clear d s t) (tick : BitVec 64) (ns : Int) :
    let period := periodQ32 x.freq
    let p := phc x.freq tick ns
    d.freq = x.freq ∧ p.clock.rate = period ∧ p.clock.nominal = period ∧
    Calibrated d (boot t (fun i => equalBins period (d.bins i)) p) := by
  have tables := (initial_tables accepted).2.2
  have freq : d.freq = x.freq := by
    unfold describeBins at accepted
    dsimp only at accepted
    split at accepted
    · cases accepted; rfl
    · contradiction
  refine ⟨freq,rfl,rfl,tick,ns,?_⟩
  rw [freq]
  exact .probe clear _ tables

theorem Calibrated.nominal (history : Calibrated d b) :
    b.phc.clock.nominal = periodQ32 d.freq := by
  obtain ⟨_,_,run⟩ := history
  exact run.invariant.clock.nominal

theorem period_bounds (d : Device) : 0 < periodQ32 d.freq ∧ periodQ32 d.freq ≤ 2^64 := by
  have pos : 0 < d.freq.toNat := Nat.pos_of_ne_zero (fun z =>
    d.freqOK (BitVec.eq_of_toNat_eq z))
  unfold periodQ32
  constructor
  · apply (Nat.lt_div_iff_mul_lt pos).mpr
    omega
  · exact Nat.le_trans (Nat.div_le_self _ _) (by omega)

/-- Decode the three data words in mctc_pop. The low half of EVT is a
phase. No bin number or table is available to this operation. -/
def decodeEvent (evt lo hi : Word) : Option Timestamp.Edge :=
  if evt.getLsbD 31 then
    some ⟨(evt.extractLsb' 16 8).toNat,evt.getLsbD 30,hi ++ lo,evt.extractLsb' 0 16⟩
  else none

def observed (d : Device) (m : Shared) (s l h : State) :=
  decodeEvent (CalPort.pop d s m.port).1 (read d l EVT_LO).1 (read d h EVT_HI).1

/-- The public pop changes exactly the raw queue and latch used by the
locked read sequence. The two later words reconstruct that same latch. -/
theorem Record.observed (rec : Record d s l h t e) (valid : ∀ r ∈ s.queue.fifo, d.valid r)
    (m : Shared) :
    let pop := CalPort.pop d s m.port
    pop.2 = (read d s EVT).2 ∧ pop.2.queue.latch = e.tick ∧
    Driver.observed d m s l h = some (CalPort.event m.port (periodQ32 d.freq) e) := by
  obtain ⟨xs,head,_⟩ := rec.head valid
  have small := Nat.lt_of_lt_of_le (valid e (by simp [head])).1 d.channelsOK.2
  obtain ⟨header,latch⟩ := CalPort.public_event m.port d s e xs head small
  refine ⟨by simp [CalPort.pop,head],latch,?_⟩
  unfold unpack at header
  unfold Driver.observed decodeEvent
  split at header
  · rename_i yes
    rw [ite_eq_left yes,← rec.tick]
    simp only [Option.some.injEq,Event.Header.mk.injEq] at header
    rw [header.1,header.2.1,BitVec.eq_of_toNat_eq header.2.2]
    rfl
  · contradiction

/-- Conversion of the returned edge uses the skew for the decoded
channel. The input contains no raw event or calibration state. -/
def notifyEvent (skew : Nat → Int) (clock : Timestamp.Clock) (frac : Bool)
    (edge : Timestamp.Edge) :=
  notify (skew edge.channel) clock frac edge

theorem Record.convert (rec : Record d s l h t e) (valid : ∀ r ∈ s.queue.fifo, d.valid r)
    (history : Calibrated d b) (frac : Bool) :
    (Driver.observed d b.ram s l h).bind (notifyEvent b.ram.skew b.phc.clock frac) =
      Driver.convert b.ram b.phc.clock frac e := by
  rw [(rec.observed valid b.ram).2.2]
  unfold Driver.convert
  rw [history.nominal,Int.toNat_natCast]
  rfl

end TsSpec.Driver
