import TsSpec.Micro.Crossing

namespace TsSpec.Micro.Disable
open Crossing Capture

structure Skew where
  rise : Bool
  fall : Bool
  ping : Bool
  pong : Bool

def step (s : State) (e : Edges) (i : Input) (d : Skew) : State :=
  {Capture.step s e i with
    rising := receive s.rising e.fast d.rise i.rising
    falling := receive s.falling e.fast d.fall i.falling
    outward := receive s.outward e.fast d.ping s.ping
    inward := receive s.inward e.sys d.pong s.pong}

theorem ideal (s : State) (e : Edges) (i : Input) :
    step s e i ⟨false,false,false,false⟩ = Capture.step s e i := rfl

structure Period where
  a : Skew
  b : Skew
  c : Skew
  d : Skew
  aligned : Bool

def Period.bounded (w : Period) :=
  (w.a.rise → !w.b.rise) ∧ (w.a.fall → !w.b.fall) ∧ (w.a.ping → !w.b.ping)

def run (s : State) (i : Input) (w : Period) :=
  let t := step (step (step s fast i w.a) fast i w.b) fast i w.c
  if w.aligned then step t both i w.d else step (step t sys i w.d) fast i w.d

def quiet (s : State) :=
  !s.rising.first ∧ !s.rising.last ∧ !s.falling.first ∧ !s.falling.last ∧ s.remaining = 0 ∧
  s.outward.last = s.pong ∧ (s.ping = s.pong → s.outward.first = s.pong)

theorem reset_phase (s : State) (i : Input) (w : Period)
    (off : Capture.off i) (bounded : w.bounded) : quiet (run s i w) := by
  cases a : w.aligned <;>
    simp only [quiet, run, step, Capture.step, receive, fast, sys, both, a, Sync.push,
      Bool.false_eq_true, ite_true, ite_false, Bool.cond_true, Bool.cond_false,
      Period.bounded, Capture.off, matching, selected] at * <;> bv_decide

/-- A system-period projection. After four fast clocks pong has caught
up. The system edge can still sample the old pong, or defer it once. -/
structure Round where
  ping : Bool
  pong : Bool
  first : Bool
  last : Bool
  disabled : Bool
  seen : Bool
  idle : Bool

def view (s : State) : Round :=
  ⟨s.ping, s.pong, s.inward.first, s.inward.last, s.disabled, s.seen, s.idle⟩

def next (s : Round) (late early : Bool) : Round :=
  let returned := s.last == s.ping
  ⟨s.ping ^^ returned, s.ping, bif late then s.first else bif early then s.ping else s.pong,
    s.first, s.disabled || s.ping != s.pong, returned || s.seen,
    bif returned then s.seen && (s.disabled || (early && s.ping != s.pong)) else s.idle⟩

theorem projection (s : State) (i : Input) (w : Period) (drained : quiet s)
    (off : Capture.off i) (live : i.resetN) (bounded : w.bounded) :
    view (run s i w) = next (view s) w.d.pong
      (!w.a.ping || s.outward.first == s.ping) := by
  cases a : w.aligned <;>
    simp only [view, next, quiet, run, step, Capture.step, receive, fast, sys, both, a,
      Sync.push, Bool.false_eq_true, ite_true, ite_false, Bool.cond_true, Bool.cond_false,
      Period.bounded, Capture.off, Round.mk.injEq] at * <;> bv_decide

def rounds (s : Round) (late early : Nat → Bool) : Nat → Round
  | 0 => s
  | n+1 => next (rounds s late early n) (late n) (early n)

private theorem bound (s : Round) (late early : Nat → Bool)
    (limited : ∀ n, late n → !late (n+1)) :
    (rounds s late early 10).idle := by
  have h0 := limited 0
  have h1 := limited 1
  have h2 := limited 2
  have h3 := limited 3
  have h4 := limited 4
  have h5 := limited 5
  have h6 := limited 6
  have h7 := limited 7
  have h8 := limited 8
  simp only [rounds, next] at *
  bv_decide

def periods (s : State) (i : Input) (w : Nat → Period) : Nat → State
  | 0 => s
  | n+1 => run (periods s i w n) i (w n)

/-- One period to drain the masks, then at most ten for the two
round trips. All phase alignments and delay choices may vary. -/
theorem disabled (s : State) (i : Input) (w : Nat → Period)
    (off : Capture.off i) (live : i.resetN) (stable : ∀ n, (w n).bounded)
    (limited : ∀ n, (w n).d.pong → !(w (n+1)).d.pong) :
    Capture.idle (periods s i w 11) i ∧ (periods s i w 11).remaining = 0 := by
  let late := fun n => (w (n+1)).d.pong
  let early := fun n => !(w (n+1)).a.ping ||
    (periods s i w (n+1)).outward.first == (periods s i w (n+1)).ping
  have clean (n : Nat) : quiet (periods s i w (n+1)) :=
    reset_phase _ _ _ off (stable n)
  have repr (n : Nat) : view (periods s i w (n+1)) =
      rounds (view (periods s i w 1)) late early n := by
    induction n with
    | zero => rfl
    | succ n ih =>
      rw [periods, projection _ _ _ (clean n) off live (stable (n+1)), ih, rounds]
  have ready := bound (view (periods s i w 1)) late early (fun n => limited (n+1))
  rw [← repr 10] at ready
  exact ⟨Bool.and_eq_true_iff.mpr ⟨ready,off⟩, (clean 10).2.2.2.2.1⟩

theorem deadline (c : Progress.Clocks) (s : State) (i : Input) (w : Nat → Period)
    (off : Capture.off i) (live : i.resetN) (stable : ∀ n, (w n).bounded)
    (limited : ∀ n, (w n).d.pong → !(w (n+1)).d.pong) :
    Bus.Job.disable.By c.sys fun n =>
      Capture.idle (periods s i w n) i ∧ (periods s i w n).remaining = 0 := by
  refine ⟨11, ?_, disabled s i w off live stable limited⟩
  exact Nat.le_trans (Nat.mul_le_mul_left 11 c.system) (by decide)

end TsSpec.Micro.Disable
