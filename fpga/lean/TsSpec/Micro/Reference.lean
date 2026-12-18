import TsSpec.Micro.Clock
import TsSpec.ClockBus
import TsSpec.Window

/-! The independent 50 MHz controller, with the production detector,
reset and settling intervals. Lock and external pins are inputs. -/
namespace TsSpec.Micro.Reference

structure Clock where
  rise : Bool
  fall : Bool

structure Input where
  resetN : Bool
  pins : BitVec 4
  locked : Bool
  selection : BitVec 3
  request : Bool

structure State where
  release : BitVec 2
  divider : BitVec 3
  high : Bool
  delayed : Bool
  pins : Sync (BitVec 4)
  previous : BitVec 4
  gate : BitVec 19
  gates : BitVec 4
  count : Nat → BitVec 19
  good : BitVec 4
  present : BitVec 4
  lock : BitVec 2
  requests : BitVec 2
  phase : BitVec 3
  age : BitVec 19
  timeout : BitVec 19
  want : BitVec 3
  mux : BitVec 3
  had : Bool
  reset : Bool
  done : Bool
  failed : Bool
  lost : Bool

def initial (s : State) : Prop :=
  s.release = 0 ∧ s.divider = 0 ∧ s.high = false ∧ s.delayed = false ∧
  s.pins.first = 0 ∧ s.pins.last = 0 ∧ s.previous = 0 ∧ s.gate = 0 ∧ s.gates = 0 ∧
  s.good = 0 ∧ s.present = 0 ∧ s.lock = 0 ∧ s.requests = 0 ∧ s.phase = 0 ∧
  s.age = 0 ∧ s.timeout = 0 ∧ s.want = 0 ∧ s.mux = 0 ∧ s.had = false ∧
  s.reset = true ∧ s.done = false ∧ s.failed = false ∧ s.lost = false ∧
  s.count 0 = 0 ∧ s.count 1 = 0 ∧ s.count 2 = 0 ∧ s.count 3 = 0

def boot := 0#3
def idle := 1#3
def hold := 2#3
def changeMux := 3#3
def acquire := 4#3
def settle := 5#3

def pick (sel : BitVec 3) (pins : BitVec 4) (fallback : Bool) :=
  bif sel == 1 then pins.getLsbD 0 else bif sel == 2 then pins.getLsbD 1 else
  bif sel == 3 then pins.getLsbD 2 else bif sel == 4 then pins.getLsbD 3 else fallback

def pin (s : State) (i : Input) := pick s.mux i.pins (s.high || s.delayed)
def measured (s : State) := !s.gates.ult 2

def inWindow (x : BitVec 19) := !x.ult 104602 && !(105114#19).ult x

def goodMask (s : State) :=
  let ok := fun k => BitVec.ofBool (inWindow (s.count k))
  ok 3 ++ ok 2 ++ ok 1 ++ ok 0

def active (s : State) :=
  s.phase == hold || s.phase == changeMux || s.phase == acquire || s.phase == settle

def step (s : State) (e : Clock) (i : Input) : State :=
  let run := s.release.getLsbD 1
  let roll := s.gate == 524287
  let lock := s.lock.getLsbD 1
  let valid := lock && !s.timeout.ult 32
  let request := s.phase == idle && s.requests.getLsbD 1 != s.done
  let accept := request && pick i.selection s.present (i.selection == 0)
  let reject := request && !accept
  let release := s.phase == boot && s.age.getLsbD 5
  let switch := s.phase == hold && s.age.getLsbD 4
  let restart := s.phase == changeMux && s.age.getLsbD 4
  let waiting := s.phase == acquire || s.phase == settle
  let expired := waiting && s.timeout == 524287
  let retry := expired && s.want != 0
  let qualify := s.phase == acquire && !expired && valid
  let success := s.phase == settle && !expired && lock && s.age.getLsbD 10
  let finish := success || reject || (expired && !retry)
  let phase := bif !run then boot else bif release || finish then idle else
    bif accept || retry then hold else bif switch then changeMux else
    bif restart || (s.phase == settle && !lock) then acquire else
    bif qualify then settle else bif s.phase.ult 6 then s.phase else idle
  let clear := !run || accept || switch || restart || retry || qualify
  { release := bif !i.resetN then 0 else bif e.rise then s.release.extractLsb' 0 1 ++ 1#1 else s.release
    divider := bif !e.rise then s.divider else bif s.divider == 4 then 0 else s.divider + 1
    high := bif e.rise then s.divider == 4 || s.divider == 0 else s.high
    delayed := bif e.fall then s.high else s.delayed
    pins := if e.rise then s.pins.push i.pins else s.pins
    previous := bif e.rise then s.pins.last else s.previous
    gate := bif !e.rise then s.gate else bif run then s.gate + 1 else 0
    gates := bif !e.rise then s.gates else bif !run then 0 else
      bif roll && s.gates != 15 then s.gates + 1 else s.gates
    count := fun k =>
      let inc := BitVec.ofBool (s.pins.last.getLsbD k && !s.previous.getLsbD k)
      bif !e.rise then s.count k else bif !run then 0 else
        (bif roll then 0 else s.count k) + inc.zeroExtend 19
    good := bif !e.rise then s.good else bif !run then 0 else bif roll then goodMask s else s.good
    present := bif !e.rise then s.present else bif !run then 0 else
      bif roll then s.good &&& goodMask s else s.present
    lock := bif e.rise then s.lock.extractLsb' 0 1 ++ BitVec.ofBool i.locked else s.lock
    requests := bif e.rise then s.requests.extractLsb' 0 1 ++ BitVec.ofBool i.request else s.requests
    phase := bif e.rise then phase else s.phase
    age := bif !e.rise then s.age else bif clear then 0 else s.age + 1
    timeout := bif !e.rise then s.timeout else bif run && (release || restart) then 0 else
      bif s.timeout == 524287 then s.timeout else s.timeout + 1
    want := bif e.rise && run && accept then i.selection else bif e.rise && run && retry then 0 else s.want
    mux := bif e.rise && run && switch then s.want else s.mux
    had := bif !e.rise then s.had else run && !accept && (s.had || success || (s.phase == idle && valid))
    reset := bif !e.rise then s.reset else !run || accept || retry || (s.reset && !release && !restart)
    done := s.done ^^ (e.rise && run && finish)
    failed := bif e.rise && run && request then reject else s.failed || (e.rise && run && expired)
    lost := bif !e.rise then s.lost else (!accept || !run) &&
      (s.lost || (run && s.phase == idle && s.had && !lock)) }

def rising : Clock := ⟨true, false⟩

/-- When the synchronised toggle arrives, an absent reference
completes immediately with failure and leaves the mux alone. -/
theorem dispatch (s : State) (i : Input) (run : s.release.getLsbD 1)
    (ready : s.phase = idle) (req : s.requests.getLsbD 1 ≠ s.done) :
    let a := step s rising i
    if pick i.selection s.present (i.selection == 0) then
      active a ∧ a.reset ∧ a.want = i.selection ∧ a.done = s.done
    else
      a.phase = idle ∧ a.failed ∧ a.done ≠ s.done ∧ a.mux = s.mux := by
  simp only [step, rising, active, hold, changeMux, acquire, settle, idle, boot] at *
  split <;> bv_decide

/-- One attempt has two 17-clock waits followed by at most 2^19
clocks for lock and settling. Reserve another attempt for fallback.
Changing between acquire and settle never reloads the timeout. -/
def budget (s : State) : BitVec 21 :=
  let wait := bif s.age.getLsbD 4 then 1#21 else
    17#21 - (s.age.extractLsb' 0 4).zeroExtend 21
  let attempt := bif s.phase == hold then 524305 + wait else
    bif s.phase == changeMux then 524288 + wait else 524288 - s.timeout.zeroExtend 21
  attempt + (bif s.want == 0 then 0 else 524322)

theorem maximum (s : State) : budget s ≤ 1048644#21 := by
  unfold budget
  bv_decide

theorem progress (s : State) (i : Input) (run : s.release.getLsbD 1) (busy : active s) :
    let a := step s rising i
    a.done ≠ s.done ∨ (active a ∧ budget a < budget s) := by
  simp only [step, rising, budget, active, hold, changeMux, acquire, settle, idle, boot] at *
  bv_decide

/-- A prefix of an attempt with no completion or reset. -/
def outstanding (s : State) : List Input → Prop
  | [] => active s = true
  | i :: xs => s.release.getLsbD 1 ∧ active s ∧
      (step s rising i).done = s.done ∧ outstanding (step s rising i) xs

theorem bounded (s : State) (xs : List Input) (h : outstanding s xs) :
    xs.length < (budget s).toNat := by
  induction xs generalizing s with
  | nil =>
    have pos : 0#21 < budget s := by unfold budget; bv_decide
    exact pos
  | cons i xs ih =>
    obtain ⟨run, busy, same, more⟩ := h
    have less : (budget (step s rising i)).toNat < (budget s).toNat :=
      ((progress s i run busy).resolve_left (by simp [same])).2
    have tail := ih _ more
    simp; omega

end TsSpec.Micro.Reference
