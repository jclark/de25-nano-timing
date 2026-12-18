import TsSpec.Micro.Clock
import TsSpec.ClockBus

/-! NOW_LO. The actual toggle, two synchronisers and a nine-bit timer
replace the abstract transaction number and completion input. -/
namespace TsSpec.Micro.Snapshot

structure Input where
  resetN : Bool
  switching : Bool
  clear : Bool
  read : Bool
  tick : BitVec 64

structure State where
  request : Bool := false
  toFast : Sync Bool := ⟨false, false⟩
  sample : BitVec 64 := 0
  ack : Bool := false
  toSys : Sync Bool := ⟨false, false⟩
  busy : Bool := false
  elapsed : BitVec 9 := 0
  high : BitVec 32 := 0
  failed : Bool := false

def initial (s : State) : Prop :=
  s.request = false ∧ s.toFast.first = false ∧ s.toFast.last = false ∧
  s.sample = 0 ∧ s.ack = false ∧ s.toSys.first = false ∧ s.toSys.last = false ∧
  s.elapsed = 0 ∧ s.failed = false

def expired (s : State) := decide (s.elapsed ≥ 256)
def done (s : State) := s.busy && s.toSys.last == s.request
def stall (s : State) (i : Input) := i.read && !done s && !expired s
def low (s : State) := if expired s then 0 else s.sample.extractLsb' 0 32

def step (s : State) (e : Edges) (i : Input) : State :=
  let capture := e.fast && s.toFast.last != s.ack
  let issue := i.read && i.resetN && !s.busy && !i.switching &&
    s.toSys.last == s.request && !expired s
  let timeout := i.read && expired s
  let accept := i.read && done s
  { request := if e.sys && issue then !s.request else s.request
    toFast := if e.fast then s.toFast.push s.request else s.toFast
    sample := if capture then i.tick else s.sample
    ack := if capture then s.toFast.last else s.ack
    toSys := if e.sys then s.toSys.push s.ack else s.toSys
    busy := if !e.sys then s.busy else if !i.resetN || timeout || accept then false
            else issue || s.busy
    elapsed := if !e.sys then s.elapsed else if i.resetN && stall s i then s.elapsed + 1 else 0
    high := if !e.sys then s.high else if !i.resetN || timeout then 0
            else bif accept then s.sample.extractLsb' 32 32 else s.high
    failed := if e.sys then i.resetN && !i.clear && (s.failed || timeout) else s.failed }

/-- A held read cannot wait beyond 256 system edges, even with the
fast clock stopped. Each list entry denotes one system edge, optionally
coincident with a fast edge, or a fast-only step. -/
def waiting (s : State) : List (Edges × Input) → Prop
  | [] => True
  | (e,i) :: rest => i.resetN = true ∧ stall s i = true ∧ waiting (step s e i) rest

theorem bounded (s : State) (xs : List (Edges × Input)) (h : waiting s xs) :
    (xs.filter fun x => x.1.sys).length ≤ 256 - s.elapsed.toNat := by
  induction xs generalizing s with
  | nil => simp
  | cons x xs ih =>
    obtain ⟨e, i⟩ := x
    obtain ⟨run, wait, more⟩ := h
    have next := ih _ more
    have lim : s.elapsed.toNat < 256 := by
      have : s.elapsed < 256#9 := by simp [stall, expired] at wait; exact wait.2
      exact this
    cases h : e.sys <;>
      simp [List.filter, step, h, run, wait, BitVec.toNat_add] at next ⊢ <;> omega

/-- Start with a drained handshake. The third fast edge after issue
supplies both words, even if the tick changes on every edge. Two
system edges after the sample the bus can accept the held read. -/
theorem fresh (s : State) (i : Input) (a b c : Input)
    (run : i.resetN) (read : i.read) (stable : i.switching = false)
    (idle : s.busy = false) (start : s.elapsed = 0)
    (f : s.toFast = ⟨s.request, s.request⟩) (ack : s.ack = s.request)
    (r : s.toSys = ⟨s.request, s.request⟩) :
    let issued := step s sys i
    let sample := step (step (step issued fast a) fast b) fast c
    let back := step sample sys i
    let ready := step back sys i
    stall s i ∧ stall sample i ∧ stall back i ∧ ¬stall ready i ∧
      done ready ∧ (step ready sys i).high ++ low ready = c.tick := by
  simp only [stall, step, low, done, expired, sys, fast, Sync.push, run, read,
    stable, idle, start, f, ack, r, Bool.false_eq_true, ite_true, ite_false]
  bv_decide

/-- A late acknowledgement cannot complete a new read. The bus has
to issue a new toggle first, or time out again. -/
theorem late (s : State) (i : Input) (rd : i.read) (waiting : s.busy = false)
    (time : expired s = false) (behind : s.toSys.last ≠ s.request) :
    stall s i ∧ (step s sys i).request = s.request ∧ (step s sys i).busy = false := by
  simp [stall, done, step, sys, rd, waiting, time, behind]

theorem reply (s : State) (i : Input) (d : Bus.Device) (b : Bus.State)
    (run : i.resetN) (rd : i.read) (ok : done s) (time : expired s = false)
    (stable : b.switching = false) :
    let r : Bus.Response := {tag := b.serial, tick := s.sample, elapsed := s.elapsed.toNat * 10}
    let (word, a) := Bus.read d b Registers.NOW_LO r
    word = low s ∧ (Bus.read d a Registers.NOW_HI).1 = (step s sys i).high := by
  have lim : s.elapsed.toNat < 256 := by
    have : s.elapsed < 256#9 := by simpa [expired] using time
    exact this
  change (Bus.snapshotRead b _).1 = low s ∧
    (Bus.snapshotRead b _).2.snapshot.extractLsb' 32 32 = _
  simp [Bus.snapshotRead, stable, show s.elapsed.toNat * 10 < 10000 by omega,
    step, sys, rd, run, ok, time, low]

theorem timeout (s : State) (i : Input) (run : i.resetN) (rd : i.read)
    (normal : i.clear = false) (time : expired s) :
    stall s i = false ∧ low s = 0 ∧ (step s sys i).high = 0 ∧
    (step s sys i).failed = true ∧ (step s sys i).busy = false := by
  simp [step, sys, stall, low, rd, run, normal, time]

end TsSpec.Micro.Snapshot
