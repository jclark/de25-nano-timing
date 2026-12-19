import TsSpec.OutputDriver
import TsSpec.Timestamp

namespace TsSpec.Driver
open Timestamp Bus

structure PHC where
  clock : Clock
  generation : Nat
  on : Bool

inductive Adjustment where
  | rate (mult : Int)
  | shift (ns : Int)
  | set (ns : Int)

def allowed (p : PHC) (first : Int) : Adjustment → Bool
  | .rate m => decide (m > 0)
  | .shift n => let ns := atTick p.clock first / 2^32 + n
                decide (n ≠ 0 ∧ 0 ≤ ns ∧ ns < 2^63)
  | .set n => decide (0 ≤ n ∧ n < 2^63)

def mapping (c : Clock) (now : Int) : Adjustment → Clock
  | .rate m => adjust c now m
  | .set n => {c with anchor := now, time := n * 2^32}
  | .shift n =>
    let b := if c.time / 2^32 + n < 0 then adjust c now c.rate else c
    {b with time := b.time + n * 2^32}

theorem shift_exact (c : Clock) (now n tick : Int) :
    atTick (mapping c now (.shift n)) tick = atTick c tick + n * 2^32 := by
  simp only [mapping]
  split
  · have eq := reanchor c now tick
    simp only [atTick, adjust] at eq ⊢; omega
  · simp only [atTick]; omega

theorem set_exact (c : Clock) (now ns : Int) :
    atTick (mapping c now (.set ns)) now = ns * 2^32 := by simp [mapping, atTick]

theorem rate_exact (c : Clock) (now m : Int) :
    atTick (mapping c now (.rate m)) now = atTick c now := continuous _ _ _

def changeClock (p : PHC) (op : Adjustment) (first now : Int) (rearmed : Bool) :=
  if allowed p first op then
    {p with clock := mapping p.clock now op, generation := p.generation+1, on := p.on && rearmed}
  else p

theorem rejected (p : PHC) (op : Adjustment) (first now : Int) (ok : Bool)
    (bad : allowed p first op = false) : changeClock p op first now ok = p := by
  simp [changeClock, bad]

theorem rearm_failure (p : PHC) (op : Adjustment) (first now : Int) (ok : allowed p first op) :
    let q := changeClock p op first now false
    q.clock = mapping p.clock now op ∧ q.generation = p.generation+1 ∧ !q.on := by
  simp [changeClock, ok]

/-- Successful disarm before a time step. For adjtime the range check
uses the earlier snapshot. The anchor uses the fresh snapshot below. -/
structure StepRead (d : Device) (s stop low high check : State) (r : Response) : Prop where
  disarm : Output.Disarm d s stop
  gap : During d stop low
  snap : Snapshot d low high check r
  good : readStatus d check

theorem StepRead.safe {d : Device} {s stop low high check : State} {r : Response}
    (x : StepRead d s stop low high check r) (cap : d.perout) :
    now d low high r = r.tick ∧ low.pulse.phase = .idle ∧
    low.pulse.count = stop.pulse.count ∧ low.pulse.fired = stop.pulse.fired := by
  have clean := ((x.snap.high.join (t := high) x.snap.check).healthy x.good).1
  have ok : low.resetSeen = false := by
    change (snapshotRead low r).2.resetSeen = false at clean
    unfold snapshotRead at clean
    split at clean <;> exact clean
  have prior : stop.resetSeen = false := by
    have f := x.gap.frame.1
    simp [ok] at f; exact f
  exact ⟨(x.snap.success x.good).2.2.2,
    (Output.gap x.gap ok).2.1 (x.disarm.idle cap prior).1⟩

/-- Arbitrarily many attempts to adjust the clock while a capture sleeps.
Interrupt and worker operations can change the output without changing time. -/
inductive Across : PHC → PHC → Prop where
  | start (p) : Across p p
  | service {p q} (prev : Across p q) (on : Bool) : Across p {q with on}
  | adjust {p q} (prev : Across p q) (op : Adjustment) (first now : Int) (ok : Bool) :
      Across p (changeClock q op first now ok)

theorem Across.stable {p q : PHC} (h : Across p q) :
    p.generation ≤ q.generation ∧ (p.generation = q.generation → p.clock = q.clock) := by
  induction h with
  | start => simp
  | service _ _ ih => exact ih
  | adjust _ _ _ _ _ ih =>
    unfold changeClock
    split
    · simp only
      omega
    · exact ih

/-- The generation test at reacquisition suffices even if several updates
cancel each other. Require fewer than a full turn of the 64-bit generation. -/
theorem Across.convert {p q : PHC} (h : Across p q)
    (limit : q.generation < p.generation + 2^64)
    (same : BitVec.ofNat 64 p.generation = BitVec.ofNat 64 q.generation) (tick : Int) :
    atTick q.clock tick = atTick p.clock tick := by
  have bits := congrArg BitVec.toNat same
  simp only [BitVec.toNat_ofNat] at bits
  obtain ⟨order, unchanged⟩ := h.stable
  rw [unchanged (by omega)]

end TsSpec.Driver
