import TsSpec.Micro.Clock
import TsSpec.Calibration

/-! Two channels and four bins. Burst timing uses only the system clock.
The frozen bank is distinct from the counters on the fast side. -/
namespace TsSpec.Micro.Calibration

structure State where
  busy : Bool
  done : Bool
  channel : BitVec 5
  age : BitVec 17
  mask : BitVec 2
  mux : BitVec 2
  run : Bool
  gate : Bool
  selectFast : Sync (BitVec 2)
  gateFast : Sync Bool
  ack : Bool
  ackSys : Sync Bool
  hit : Nat → BitVec 2
  increment : BitVec 4
  live : Nat → BitVec 19
  frozen : Nat → BitVec 19

def initial (s : State) : Prop :=
  s.busy = false ∧ s.done = false ∧ s.channel = 0 ∧ s.age = 0 ∧
  s.mask = 0 ∧ s.mux = 0 ∧ s.run = false ∧ s.gate = false ∧
  s.selectFast.first = 0 ∧ s.selectFast.last = 0 ∧
  s.gateFast.first = false ∧ s.gateFast.last = false ∧ s.ack = false ∧
  s.ackSys.first = false ∧ s.ackSys.last = false

structure Input where
  resetN : Bool
  switching : Bool
  locked : Bool
  start : Bool
  channel : BitVec 5
  idle : BitVec 2
  hit : BitVec 2
  falling : BitVec 2
  bin : BitVec 4

def one (j : BitVec 5) : BitVec 2 := 1#2 <<< j

def accept (s : State) (i : Input) :=
  !s.busy && i.start && !i.switching && i.locked && (one i.channel &&& i.idle) != 0

def abort (s : State) (i : Input) :=
  s.busy && (i.switching || !i.locked || (s.age == 16 && s.ackSys.last) ||
    (s.age == 65552 && !s.ackSys.last))

def finish (s : State) := s.busy && s.age == 65576

def State.packed (s : State) :=
  s.frozen 0 ++ s.frozen 1 ++ s.frozen 2 ++ s.frozen 3

def step (s : State) (e : Edges) (i : Input) : State :=
  let start := accept s i
  let stop := abort s i
  let close := s.busy && s.age == 65560
  let hold := i.resetN && !stop && !finish s
  let drive := i.resetN && !stop && !close
  let any := fun k => BitVec.ofBool (s.hit k != 0)
  let hits := any 3 ++ any 2 ++ any 1 ++ any 0
  let same := fun k => BitVec.ofBool (i.bin.extractLsb' 0 2 == BitVec.ofNat 2 k) ++
    BitVec.ofBool (i.bin.extractLsb' 2 2 == BitVec.ofNat 2 k)
  { busy := bif e.sys then hold && (start || s.busy) else s.busy
    done := bif e.sys then i.resetN && !stop && !start &&
      (bif finish s then !s.ackSys.last else s.done) else s.done
    channel := bif !e.sys then s.channel else bif !i.resetN then 0 else
      bif start then i.channel else s.channel
    age := bif !e.sys then s.age else bif start then 0 else
      bif s.busy then s.age + 1 else s.age
    mask := bif e.sys then (bif hold then (bif start then one i.channel else s.mask) else 0) else s.mask
    mux := bif e.sys then (bif drive then (bif start then one i.channel else s.mux) else 0) else s.mux
    run := bif e.sys then drive && (start || s.run) else s.run
    gate := bif e.sys then i.resetN && !stop && !(s.busy && s.age == 65552) &&
      (s.gate || (s.busy && s.age == 16)) else s.gate
    selectFast := if e.fast then s.selectFast.push s.mux else s.selectFast
    gateFast := if e.fast then s.gateFast.push s.gate else s.gateFast
    ack := bif e.fast then s.gateFast.last else s.ack
    ackSys := if e.sys then s.ackSys.push s.ack else s.ackSys
    hit := fun k => bif e.fast then
      s.selectFast.last &&& i.hit &&& ~~~i.falling &&& same k else s.hit k
    increment := bif e.fast then hits else s.increment
    live := fun k =>
      let inc := (BitVec.ofBool (s.increment.getLsbD k)).zeroExtend 19
      bif e.fast && s.gateFast.last then
        (bif s.ack then s.live k + inc else inc) else s.live k
    frozen := fun k => bif !e.sys then s.frozen k else bif !i.resetN then 0 else
      bif finish s then s.live k else s.frozen k }

def running (s : State) : List (Edges × Input) → Prop
  | [] => True
  | (e,i) :: xs => s.busy = true ∧ running (step s e i) xs

theorem start_age (s : State) (i : Input) (run : i.resetN) (go : accept s i) :
    let a := step s sys i
    a.busy = true ∧ a.done = false ∧ a.age = 0 ∧ a.mask = one i.channel := by
  have no : s.busy = false := by simp [accept] at go; grind
  simp [step, sys, run, go, abort, finish, no]

/-- Count system edges, including the edge on which BUSY drops.
The fast clock and external gate acknowledgement can stall indefinitely. -/
theorem bounded (s : State) (xs : List (Edges × Input)) (h : running s xs)
    (age : s.age.toNat ≤ 65576) :
    (xs.filter fun x => x.1.sys).length + s.age.toNat ≤ 65577 := by
  induction xs generalizing s with
  | nil => simp; omega
  | cons x xs ih =>
    obtain ⟨e,i⟩ := x
    obtain ⟨busy, tail⟩ := h
    have no : accept s i = false := by simp [accept, busy]
    cases hs : e.sys
    · have next := ih _ tail (by simpa [step, hs] using age)
      simpa [step, hs] using next
    · by_cases last : s.age.toNat = 65576
      · have eq : s.age = 65576#17 := BitVec.eq_of_toNat_eq last
        cases xs with
        | nil => simp [hs]; omega
        | cons => simp [running, step, hs, finish, busy, eq] at tail
      · have inc : (step s e i).age.toNat = s.age.toNat + 1 := by
          simp [step, hs, busy, no, BitVec.toNat_add]
          omega
        have next := ih _ tail (by omega)
        simp [hs]; omega

theorem publish (s : State) (i : Input) (run : i.resetN) (endBurst : finish s)
    (ok : abort s i = false) (ack : s.ackSys.last = false) :
    let a := step s sys i
    a.busy = false ∧ a.done = true ∧ a.frozen = s.live := by
  have no : accept s i = false := by simp [finish] at endBurst; simp [accept, endBurst.1]
  simp [step, sys, run, endBurst, no, ok, ack]

def view (s : State) : Bus.Calibration :=
  ⟨s.channel.toNat, s.busy, s.done, fun k => (s.frozen k).zeroExtend 32⟩

theorem result (s : State) (i : Input) (b : Bus.State) (ready : b.ready)
    (run : i.resetN) (endBurst : finish s) (ok : abort s i = false)
    (ack : s.ackSys.last = false) :
    view (step s sys i) = (Bus.finishCal {b with cal := view s}
      (some (fun k => (s.live k).zeroExtend 32))).cal := by
  have busy : s.busy = true := (Bool.and_eq_true_iff.mp endBurst).1
  have no : accept s i = false := by simp [accept, busy]
  simp [Bus.State.ready] at ready
  simp [Bus.finishCal, Bus.State.ready, view, step, sys, endBurst, no, ok, ack, run, busy, ready.1, ready.2]

end TsSpec.Micro.Calibration
