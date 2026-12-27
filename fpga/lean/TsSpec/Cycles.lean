import TsSpec.Results

/-! Cycles are the MCTC counter converted at the nominal period alone.
Linux reads them through getcyclesx64 and getcrosscycles. The anchor,
adjusted rate and bin table play no part. Since no adjustment changes
the nominal period, no settime, adjtime or adjfine moves them. -/
namespace TsSpec.Driver
open Bus Timestamp

/-- The Q32 product truncated to whole nanoseconds, as an arithmetic
shift of the 128-bit product does. -/
def cycles (c : Clock) (tick : Int) : Int := tick * c.nominal / 2^32

theorem cycles_nonneg {c : Clock} (pos : 0 < c.nominal) {tick : Int} (h : 0 ≤ tick) :
    0 ≤ cycles c tick :=
  Int.ediv_nonneg (Int.mul_nonneg h (Int.le_of_lt pos)) (by decide)

/-- Truncation keeps cycles monotonic in the tick. -/
theorem cycles_mono {c : Clock} (pos : 0 < c.nominal) {a b : Int} (le : a ≤ b) :
    cycles c a ≤ cycles c b :=
  Int.ediv_le_ediv (by decide) (Int.mul_le_mul_of_nonneg_right le (Int.le_of_lt pos))

/-- The counter is zero when the design is configured, so a tick at
the nominal period is the time since then. For 2^63 ns, about 292
years, the cycles fit in the signed nanoseconds Linux takes. -/
theorem cycles_fit {c : Clock} (pos : 0 < c.nominal) {tick : Int} (h : 0 ≤ tick)
    (uptime : tick * c.nominal < 2^63 * 2^32) :
    0 ≤ cycles c tick ∧ cycles c tick < 2^63 :=
  ⟨cycles_nonneg pos h, Int.ediv_lt_of_lt_mul (by decide) uptime⟩

/-- While the clock runs at its nominal rate, its time and the
untruncated cycles differ by a constant. -/
theorem cycles_offset {c : Clock} (nominal : c.rate = c.nominal) (tick : Int) :
    atTick c tick - tick * c.nominal = c.time - c.anchor * c.nominal := by
  simp only [atTick, nominal, Int.sub_mul]
  omega

theorem mapping_nominal (c : Clock) (now : Int) (op : Adjustment) :
    (mapping c now op).nominal = c.nominal := by
  cases op <;> simp only [mapping, adjust]
  split <;> rfl

theorem changeClock_nominal (p : PHC) (op : Adjustment) (first now : Int) (ok : Bool) :
    (changeClock p op first now ok).clock.nominal = p.clock.nominal := by
  unfold changeClock
  split
  · exact mapping_nominal _ _ _
  · rfl

theorem Across.nominal {p q : PHC} (h : Across p q) : q.clock.nominal = p.clock.nominal := by
  induction h with
  | start => rfl
  | service _ _ ih => exact ih
  | adjust _ _ _ _ _ ih => rw [changeClock_nominal]; exact ih

/-- Any sequence of adjustments and output changes leaves the cycles
of every tick unchanged, even when it changes the generation. -/
theorem Across.same_cycles {p q : PHC} (h : Across p q) (tick : Int) :
    cycles q.clock tick = cycles p.clock tick := by
  simp only [cycles, h.nominal]

/-- From probe, every tick has the cycles given by the nominal period
the clock started with. -/
theorem Session.cycles {d : Device} {period : Nat} {p : PHC} {b : Boundary}
    (x : Session d period p b) (tick : Int) :
    Driver.cycles b.phc.clock tick = Driver.cycles p.clock tick :=
  x.invariant.clock.same_cycles tick

/-- getcyclesx64: the snapshot of gettimex64, with the nominal conversion. -/
def getcycles (m : Shared) (p : PHC) := readNow (cycles p.clock) m

theorem getcycles_ok {d : Device} {m : Shared} {s h t : State} {reply : Response} {p : PHC}
    {ns : Int} (shot : Snapshot d s h t reply) (ok : getcycles m p d s h t reply = some ns) :
    !m.bad ∧ t.resetSeen = false ∧ reply.tag = s.serial ∧ reply.elapsed < 10000 ∧
      ns = cycles p.clock reply.tick.toNat :=
  readNow_ok shot ok

/-- On an unadjusted clock getcyclesx64 and gettimex64 return times
from the same tick that differ by the constant offset, up to the
whole nanosecond each rounds down to. -/
theorem getcycles_gettime {d : Device} {m : Shared} {s h t : State} {reply : Response} {p : PHC}
    {ns cyc : Int} (nominal : p.clock.rate = p.clock.nominal)
    (time : gettime m p d s h t reply = some ns) (count : getcycles m p d s h t reply = some cyc) :
    ns = (((now d s h reply).toNat : Int) * p.clock.nominal +
        (p.clock.time - p.clock.anchor * p.clock.nominal)) / 2^32 ∧
      cyc = ((now d s h reply).toNat : Int) * p.clock.nominal / 2^32 := by
  unfold gettime at time
  unfold getcycles at count
  unfold readNow at time count
  split at time
  · contradiction
  · split at count
    · contradiction
    simp only [Option.some.injEq] at time count
    refine ⟨?_, by rw [← count]; rfl⟩
    rw [← time]
    congr 1
    have := cycles_offset nominal (now d s h reply).toNat
    omega

end TsSpec.Driver

namespace TsSpec.Driver.Hub
open Timestamp

inductive CycleResult where
  | failed | pair (system : Ticks) (cycles : Int)

/-- getcrosscycles: one capture, with no generation test and no retry. -/
def crossCycles (a : Attempt) : CycleResult :=
  match a.burst.bind capture with
  | none => .failed
  | some p => if !a.healthy then .failed else .pair p.system (cycles a.finish.clock p.device.toNat)

def CycleValid (a : Attempt) (system : Ticks) (ns : Int) :=
  a.healthy ∧ ∃ b, a.burst = some b ∧ between b.before b.latch b.after ∧
    system = b.latch.system ∧ ns = cycles a.start.clock b.latch.device.toNat

/-- A result is the latched pair, converted as it would have been at
the start of the capture, whatever adjustments happened during it. -/
theorem crossCycles_valid {a : Attempt} {sys : Ticks} {ns : Int}
    (h : crossCycles a = .pair sys ns) : CycleValid a sys ns := by
  unfold crossCycles at h
  split at h
  · contradiction
  · rename_i p got
    split at h
    · contradiction
    · rename_i good
      simp at good h
      obtain ⟨b,eq,read⟩ := Option.bind_eq_some_iff.mp got
      obtain ⟨e,ok⟩ := captured read
      subst p
      rw [a.changes.same_cycles] at h
      exact ⟨good,b,eq,ok,h.1.symm,h.2.symm⟩

/-- A healthy capture always yields a result, even if the mapping
changed during it. getcrosststamp would retry or fail with EAGAIN. -/
theorem crossCycles_changed {a : Attempt} {b : Burst} {x : Pair}
    (healthy : a.healthy) (burst : a.burst = some b) (read : capture b = some x) :
    crossCycles a = .pair x.system (cycles a.start.clock x.device.toNat) := by
  unfold crossCycles
  rw [burst, Option.bind_some, read]
  simp [healthy, a.changes.same_cycles]

end TsSpec.Driver.Hub
