import TsSpec.Discovery

/-! Resource lifetime. Levels are the order of acquisition. A Linux
unregistration primitive first prevents new entries, then waits for
in-flight callbacks. Probe failure may start unwinding at any level. -/
namespace TsSpec.Driver.Lifetime
open Bus Registers

inductive Stage where
  | absent | mapped | clock | line | ready | worker | sysfs
  deriving DecidableEq

def Stage.level : Stage → Nat
  | .absent => 0
  | .mapped => 1
  | .clock => 2
  | .line => 3
  | .ready => 4
  | .worker => 5
  | .sysfs => 6

inductive Client where
  | ptp | irq | work | bins
  deriving DecidableEq

def Client.source : Client → Stage
  | .ptp => .clock
  | .irq => .line
  | .work => .worker
  | .bins => .sysfs

structure Life where
  stage : Stage := .absent
  removing : Bool := false
  closing : Bool := false
  halted : Bool := false
  users : Client → Nat := fun _ => 0

def Live (x : Life) (c : Client) :=
  c.source.level < x.stage.level ∨ (c.source = x.stage ∧ x.closing = false)

def admitted (x : Life) (c : Client) :=
  Live x c ∧ (c = .work → x.halted = false)

def ready (x : Life) := decide (Stage.ready.level ≤ x.stage.level) && !x.halted

def use (x : Life) (c : Client) (n : Nat) :=
  {x with users := fun i => if i = c then n else x.users i}

inductive Event : Life → Life → Prop where
  | acquire {x : Life} (next : Stage) (openProbe : x.removing = false) (live : !x.halted)
      (order : next.level = x.stage.level + 1) : Event x {x with stage := next}
  | enter {x : Life} (c : Client) (allowed : admitted x c) :
      Event x (use x c (x.users c + 1))
  | leave {x : Life} (c : Client) (running : 0 < x.users c) :
      Event x (use x c (x.users c - 1))
  | close (x : Life) : Event x {x with removing := true, closing := true}
  | release {x : Life} (next : Stage) (closed : x.closing)
      (order : x.stage.level = next.level + 1)
      (waited : ∀ c, c.source = x.stage → x.users c = 0) :
      Event x {x with stage := next, closing := false}
  | shutdown {x : Life} (stopped : x.users .work = 0) : Event x {x with halted := true}

def Safe (x : Life) :=
  (∀ c, 0 < x.users c → c.source.level ≤ x.stage.level) ∧
  (x.closing → x.removing) ∧ (x.halted → x.users .work = 0)

theorem Stage.unique {a b : Stage} (h : a.level = b.level) : a = b := by
  cases a <;> cases b <;> first | rfl | contradiction

variable {x y : Life}
theorem Event.safe (e : Event x y) (h : Safe x) : Safe y := by
  obtain ⟨bounds,closed,halt⟩ := h
  cases e with
  | acquire next _ _ order =>
    exact ⟨fun c running => Nat.le_trans (bounds c running) (by simp only; omega),closed,halt⟩
  | enter c allowed =>
    refine ⟨?_,closed,?_⟩
    · intro i run
      by_cases same : i = c
      · subst i
        exact allowed.1.elim Nat.le_of_lt (fun a => by simp [use,a.1])
      · exact bounds i (by simpa [use,same] using run)
    · intro done
      have ne : Client.work ≠ c := by
        intro eq
        have := allowed.2 eq.symm
        change x.halted = true at done
        grind
      simp [use, ne,halt done]
  | leave c _ =>
    refine ⟨?_,closed,?_⟩
    · intro i run
      apply bounds
      simp [use] at run
      split at run <;> grind
    · intro done
      have stopped := halt done
      simp [use]
      split <;> grind
  | close => exact ⟨bounds, fun _ => rfl, halt⟩
  | release next _ order waited =>
    refine ⟨?_,by simp,halt⟩
    intro c run
    have lim := bounds c run
    have ne : c.source.level ≠ x.stage.level := by
      intro eq
      have := waited c (Stage.unique eq)
      change 0 < x.users c at run
      omega
    simp only; omega
  | shutdown stopped => exact ⟨bounds,closed,fun _ => stopped⟩

inductive Prefix : Life → Prop where
  | start : Prefix {}
  | next {x y : Life} (prev : Prefix x) (e : Event x y) : Prefix y

theorem Prefix.safe (h : Prefix x) : Safe x := by
  induction h with
  | start => simp [Safe]
  | next _ e ih => exact e.safe ih

theorem Prefix.live (h : Prefix x) (c : Client) (running : 0 < x.users c) :
    Stage.mapped.level ≤ x.stage.level ∧ Stage.clock.level ≤ x.stage.level ∧
    (c = .irq → Stage.line.level ≤ x.stage.level) := by
  have := h.safe.1 c running
  cases c <;> simp [Stage.level,Client.source] at * <;> omega

theorem Prefix.unmapped (h : Prefix x) (off : x.stage = .absent) :
    ∀ c, x.users c = 0 := by
  intro c
  by_cases ne : x.users c = 0
  · exact ne
  have b := (h.live c (Nat.pos_of_ne_zero ne)).1
  rw [off] at b; contradiction

theorem Prefix.quiet (h : Prefix x) (down : x.halted) :
    x.users .work = 0 ∧ ¬admitted x .work ∧ ready x = false := by
  exact ⟨h.safe.2.2 down,by simp [admitted,down],by simp [ready,down]⟩

theorem no_enable {d : Device} {s t : State} {m n : Shared} {q k r}
    (op : Enable d m k q s t n r) (disabled : m.ready = false) (on : q.on) :
    r = .unsupported ∨ r = .waitReady := by
  cases op <;> simp [inspect,decideEnable,on,disabled] at * <;> grind

end TsSpec.Driver.Lifetime
