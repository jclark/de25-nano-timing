import TsSpec.Driver
import TsSpec.Periodic
import TsSpec.Target

namespace TsSpec.Driver.Output
open Bus Registers

variable {d : Device} {s t : State}

/-- The lock excludes other control writes. A start notice can still
arrive in the gap between reading ARM and writing the cancellation. -/
theorem gap (g : During d s t) (clean : t.resetSeen = false) :
    (s.pulse.phase ≠ .armed → t.pulse.phase ≠ .armed) ∧
    (s.pulse.phase = .idle → t.pulse.phase = .idle ∧ t.pulse.count = s.pulse.count ∧
      t.pulse.fired = s.pulse.fired) ∧
    t.pulse.target = s.pulse.target ∧ t.pulse.width = s.pulse.width := by
  induction g with
  | stop => simp
  | reset sticky rest _ => have f := rest.frame.1 sticky; simp [clean] at f
  | @next s t x src legal rest ih =>
    obtain ⟨a,b,u,v⟩ := ih clean
    refine ⟨fun h => a ?_, fun h => ?_, u,v⟩
    · simp [Background.advance, Background.output, h]
      split <;> simp_all <;> split <;> simp
    · have no : x.notice = false := by
        cases eq : x.notice
        · rfl
        · have := legal.notice eq; simp [h] at this
      have quiet := legal.quiet h
      have r := b (by simp [Background.advance, Background.output, h, quiet])
      simpa [Background.advance, Background.output, no, quiet, h] using r

def status (d : Device) (s : State) := (read d s PEROUT).1

def cancelIf (d : Device) (s u : State) :=
  if (status d s).getLsbD 0 then (write d u PEROUT 0x22).2 else u

/-- Zero or more busy observations, followed by a successful poll. -/
structure Disarm (d : Device) (s t : State) : Prop where
  command : ∃ u, During d s u ∧ During d (cancelIf d s u) t
  done : (status d t).getLsbD 2 = false

theorem Disarm.idle (r : Disarm d s t) (cap : d.perout) (clean : t.resetSeen = false) :
    t.pulse.phase = .idle ∧ (status d t).getLsbD 3 = t.pulse.fired := by
  obtain ⟨u,g,w⟩ := r.command
  have off : t.pulse.phase ≠ .armed := by
    apply (gap w clean).1
    unfold cancelIf
    split
    · rw [Bus.command _ _ cap]
      cases eq : u.pulse.phase <;> simp [Output.command, eq]
    · rename_i no
      have skip : cancelIf d s u = u := by unfold cancelIf; rw [ite_eq_right no]
      unfold status at no
      rw [output_status _ _ cap, (output_bits _).1] at no
      apply (gap g (by
        have f := w.frame.1
        rw [skip] at f
        simp [clean] at f
        exact f)).1
      simpa using no
  have done := r.done
  unfold status at done ⊢
  rw [output_status _ _ cap, (output_bits _).2.1] at done
  rw [output_status _ _ cap, (output_bits _).2.2.1]
  cases eq : t.pulse.phase <;> simp_all

def irq (d : Device) (s : State) :=
  if (status d s).getLsbD 6 then some (write d s PEROUT 0x40).2 else none

theorem irq_ack (cap : d.perout) (pending : s.pulse.pend) :
    irq d s = some {s with pulse := {s.pulse with pend := false}} := by
  unfold irq status
  rw [output_status _ _ cap, (output_bits _).2.2.2.1, pending,
    clear_pending _ _ cap _ (by decide)]
  rfl


abbrev Ticks := BitVec 64

def load (d : Device) (s : State) (target width : Ticks) :=
  let a := (write d s TARGET_LO (target.extractLsb' 0 32)).2
  let b := (write d a TARGET_HI (target.extractLsb' 32 32)).2
  let c := (write d b WIDTH_LO (width.extractLsb' 0 32)).2
  (write d c WIDTH_HI (width.extractLsb' 32 32)).2

theorem loaded (cap : d.perout) (idle : s.pulse.phase = .idle) (target width : Ticks) :
    (load d s target width).pulse = {s.pulse with target, width} := by
  simp [load, write, controls, update, program, cap, idle, TARGET_LO, TARGET_HI,
    WIDTH_LO, WIDTH_HI, PEROUT, CTRL, CLEAR, ENABLE, CLKSEL, FALLING, CHSEL, DIV, CAL, CALBIN]
  bv_decide

theorem programmed {a : State} (cap : d.perout) (stop : Disarm d s t)
    (target width : Ticks) (g : During d (load d t target width) a)
    (clean : a.resetSeen = false) (ready : a.ready) :
    let b := (write d a PEROUT 0x23).2
    (status d b).getLsbD 0 ∧ (status d b).getLsbD 3 = false ∧
    b.pulse.target = target ∧ b.pulse.width = width := by
  have reset : t.resetSeen = false := by
    cases eq : t.resetSeen
    · rfl
    · have err := g.frame.1 (show (load d t target width).resetSeen from by
        simp [load, write, controls, update, program, cap, TARGET_LO, TARGET_HI,
          WIDTH_LO, WIDTH_HI, PEROUT, CTRL, CLEAR, ENABLE, CLKSEL, FALLING, CHSEL, DIV,
          CAL, CALBIN, eq] <;> split <;> simp_all)
      simp [clean] at err
  have idle := (stop.idle cap reset).1
  have words := loaded cap idle target width
  obtain ⟨_,keep,u,v⟩ := gap g clean
  have arm := Bus.arm d a cap ready (keep (by rw [words]; exact idle)).1
  rw [words] at u v
  exact ⟨arm.1, arm.2.1, arm.2.2.1.trans u, arm.2.2.2.trans v⟩


structure Schedule where
  start : Nat
  phase : Nat
  period : Nat
  width : Nat
  next : Nat
  cycle : Nat
  high : Nat
  fall : Nat

def edge (p : Schedule) (ns : Nat) :=
  if ns ≤ max p.start p.phase then max p.start p.phase
  else p.phase + ((ns - p.phase + p.period - 1) / p.period) * p.period

def keep (p : Schedule) (armed restart : Bool) (now ns : Nat) :=
  armed && !restart && now < p.cycle && p.next < ns + 100000

def plan (p : Schedule) (restart fired : Bool) (now ns : Nat) (time : Nat → Nat) :=
  let prior := p.next != 0
  let due := if restart || !prior then 0 else if fired then p.next + p.period else p.next
  let fall := if prior && fired then p.cycle + p.high else p.fall
  let minNS := if prior && !fired && due < ns + 100000 && ns + 20000 ≤ due then due
               else ns + 100000
  (due, fall, if fall + 4 > now + 1 then max minNS (time (fall + 3)) else minNS)

/-- At most two grid corrections after rounding. Conversion failure
or exhaustion of the tick epoch stops scheduling. -/
def choose (p : Schedule) (now fall ns : Nat) (tick : Nat → Option Nat) (width fuel : Nat) :
    Option Schedule :=
  match tick ns with
  | none => none
  | some cyc =>
    if cyc < fall + 4 || cyc ≤ now then
      match fuel with
      | 0 => none
      | n+1 => choose p now fall (ns+p.period) tick width n
    else if cyc + max width 4 + 4 ≥ 2^64 then none
    else some {p with next := ns, cycle := cyc, high := max width 4, fall}

theorem safe_target (p : Schedule) (now fall ns : Nat) (tick : Nat → Option Nat)
    (width fuel : Nat) (q : Schedule) (ok : choose p now fall ns tick width fuel = some q) :
    now < q.cycle ∧ fall + 4 ≤ q.cycle ∧ 4 ≤ q.high ∧ q.cycle + q.high + 4 < 2^64 := by
  induction fuel generalizing ns with
  | zero | succ =>
    rw [choose] at ok
    cases h : tick ns <;> simp only [h, reduceCtorEq] at ok
    split at ok
    · first | contradiction | apply_assumption; exact ok
    · split at ok
      · contradiction
      · simp at ok; subst q; simp_all; omega

inductive Result where
  | success | late | failed | busy | deferred
  deriving DecidableEq

def verify (first last : Word) (cycle now : Nat) :=
  if !(first.getLsbD 0 || first.getLsbD 3) then Result.failed
  else if last.getLsbD 0 && cycle ≤ now then .late else .success

def attempts (restart : Bool) (attempt : Nat → Bool → Result) :=
  let a := attempt 0 restart
  if a != .late then a else
  let b := attempt 1 false
  if b != .late then b else
  let c := attempt 2 false
  if c != .late then c else if restart then .busy else .deferred

theorem exhausted (restart : Bool) :
    attempts restart (fun _ _ => .late) = if restart then .busy else .deferred := by
  cases restart <;> rfl

/-- One successful planning pass after cancellation and a fresh NOW.
The caller supplies the clock conversions from the locked mapping. -/
def schedule (p : Schedule) (restart fired : Bool) (now : Nat)
    (time : Nat → Nat) (tick : Nat → Option Nat) (width : Nat) :=
  let (_,fall,minimum) := plan p restart fired now (time now) time
  choose p now fall (edge p minimum) tick width 2

theorem schedule_safe (p q : Schedule) (restart fired : Bool) (now : Nat)
    (time : Nat → Nat) (tick : Nat → Option Nat) (width : Nat)
    (ok : schedule p restart fired now time tick width = some q) :
    now < q.cycle ∧ 4 ≤ q.high ∧ q.cycle + q.high + 4 < 2^64 ∧
    (p.next ≠ 0 → fired → p.cycle + p.high + 4 ≤ q.cycle) := by
  unfold schedule at ok
  dsimp only at ok
  obtain ⟨future,low,high,bound⟩ := safe_target _ _ _ _ _ _ _ _ ok
  refine ⟨future,high,bound,?_⟩
  intro prior yes
  simpa [plan,prior,yes] using low

theorem verify_ok (first last : Word) (cycle now : Nat) :
    verify first last cycle now = .success ↔
      (first.getLsbD 0 ∨ first.getLsbD 3) ∧ (last.getLsbD 0 → now < cycle) := by
  simp [verify]; grind

theorem kept (p : Schedule) (armed restart : Bool) (now ns : Nat)
    (ok : keep p armed restart now ns) :
    armed ∧ !restart ∧ now < p.cycle ∧ p.next < ns + 100000 := by
  simpa [keep, and_assoc] using ok

end TsSpec.Driver.Output
