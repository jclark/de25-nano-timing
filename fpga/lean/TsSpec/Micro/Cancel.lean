import TsSpec.Micro.Crossing

/-! The arm and its acknowledgement may each be delayed. A separate
start toggle crossing back can independently be one system edge late.
The four-stage return path must still drain the start before IDLE. -/
namespace TsSpec.Micro.Crossing
open Periodic

def pulse (s : Periodic.State) (e : Edges) (i : Periodic.Input)
    (d : Delay) (notice : Bool) :=
  {Periodic.step s e i with
    toFast := receive s.toFast e.fast d.outward s.request
    ack := receive s.ack e.sys d.returning s.toFast.last
    startSys := receive s.startSys e.sys notice s.started}

theorem ideal_pulse (s : Periodic.State) (e : Edges) (i : Periodic.Input) :
    pulse s e i ⟨false,false⟩ false = Periodic.step s e i := rfl

def safe (s : Periodic.State) (late : Bool) :=
  Periodic.ordered s ∧
  (s.started ≠ s.seen → s.startSys.first = s.seen → !late → s.request || s.ack.first)

theorem power (s : Periodic.State) (init : Periodic.initial s) : safe s false := by
  refine ⟨Periodic.configured s init, ?_⟩
  unfold Periodic.initial at init
  bv_decide

theorem pulse_step (s : Periodic.State) (e : Edges) (i : Periodic.Input)
    (d : Delay) (prior late : Bool) (ok : safe s prior)
    (bound : e.sys → prior → !late) :
    safe (pulse s e i d late) (bif e.sys then late else prior) := by
  simp only [safe, pulse, Periodic.ordered, Periodic.step, reported, idle, fire,
    receive, Sync.push, apply_ite Sync.first, apply_ite Sync.last] at *
  bv_decide

theorem cancelled (s : Periodic.State) (late : Bool) (ok : safe s late) (quiet : idle s) :
    !s.toFast.first ∧ !s.toFast.last ∧ s.started = s.startSys.first ∧
    s.startSys.first = s.startSys.last ∧ s.startSys.last = s.seen ∧ !fire s := by
  simp only [safe, Periodic.ordered, reported, idle, fire] at *
  bv_decide

/-- Four fast edges per period. After three fast edges the outbound
request is visible, even if the first observation was late. -/
def tick (s : Periodic.State) (i : Periodic.Input) (a b c d : Delay)
    (aligned notice : Bool) :=
  let t := pulse (pulse (pulse s fast i a false) fast i b false) fast i c false
  if aligned then pulse t both i d notice
  else pulse (pulse t sys i d notice) fast i d false

def shift (r : Return) (late : Bool) : Return :=
  ⟨r.request && !r.d, bif late then r.a else r.request, r.a, r.b, r.c⟩

theorem projection (s : Periodic.State) (i : Periodic.Input) (a b c d : Delay)
    (aligned notice : Bool) (off : !s.arm) (noWrite : !i.ctrl)
    (bound : a.outward → !b.outward) :
    let t := tick s i a b c d aligned notice
    !t.arm ∧ handshake t = shift (handshake s) d.returning := by
  cases aligned <;>
    simp only [tick, pulse, handshake, shift, Periodic.step, fast, sys, both, receive,
      Sync.push, Bool.cond_true, Bool.cond_false, Bool.false_eq_true, ite_false, ite_true,
      Return.mk.injEq] <;> bv_decide

def after (r : Return) (late : Nat → Bool) : Nat → Return
  | 0 => r
  | n+1 => shift (after r late n) (late n)

theorem cancel_bound (r : Return) (late : Nat → Bool)
    (limited : ∀ n, late n → !late (n+1)) :
    !(after r late 11).request ∧ !(after r late 11).d := by
  have h0 := limited 0
  have h1 := limited 1
  have h2 := limited 2
  have h3 := limited 3
  have h4 := limited 4
  have h5 := limited 5
  have h6 := limited 6
  have h7 := limited 7
  have h8 := limited 8
  have h9 := limited 9
  simp only [after, shift] at *
  bv_decide

structure Period where
  a : Delay
  b : Delay
  c : Delay
  d : Delay
  aligned : Bool
  notice : Bool

def periods (s : Periodic.State) (i : Periodic.Input) (w : Nat → Period) : Nat → Periodic.State
  | 0 => s
  | n+1 =>
    let p := w n
    tick (periods s i w n) i p.a p.b p.c p.d p.aligned p.notice

theorem cancel (clocks : Progress.Clocks) (s : Periodic.State) (i : Periodic.Input)
    (w : Nat → Period) (off : !s.arm) (noWrite : !i.ctrl)
    (outward : ∀ n, (w n).a.outward → !(w n).b.outward)
    (back : ∀ n, (w n).d.returning → !(w (n+1)).d.returning) :
    Bus.Job.cancel.By clocks.sys fun n => Periodic.idle (periods s i w n) := by
  let late := fun n => (w n).d.returning
  have repr (n : Nat) : !(periods s i w n).arm ∧
      handshake (periods s i w n) = after (handshake s) late n := by
    induction n with
    | zero => exact ⟨off,rfl⟩
    | succ n ih =>
      have p := projection _ _ _ _ (w n).c (w n).d (w n).aligned (w n).notice
        ih.1 noWrite (outward n)
      rw [ih.2] at p
      exact p
  have endState := cancel_bound (handshake s) late back
  rw [← (repr 11).2] at endState
  have low := (repr 11).1
  refine ⟨11,Nat.le_trans (Nat.mul_le_mul_left 11 clocks.system) (by decide),?_⟩
  simp only [handshake, Periodic.idle] at endState ⊢
  bv_decide

end TsSpec.Micro.Crossing
