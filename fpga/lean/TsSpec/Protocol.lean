import TsSpec.Bus

/-!
# One locked raw driver read

Only successful insertions, lock loss and reset can intervene. The first gap includes
any insertion on the EVT clock. Reset invalidates outstanding snapshots.
-/
namespace TsSpec.Protocol
open TsSpec.Event TsSpec.Registers TsSpec.Bus

structure Gap where
  arrivals : List Event := []
  resetSeen : Bool := false
  lockLost : Bool := false

def Gap.fault (g : Gap) := g.resetSeen || g.lockLost

def between (s : Bus.State) (g : Gap) : Bus.State :=
  let a := if g.resetSeen then ({serial := s.serial + 1} : Bus.State) else
    if g.lockLost then s.loseLock else s
  {a with queue := Event.insert a.queue g.arrivals}

structure Trace where
  beforeLo : Gap := {}
  beforeHi : Gap := {}
  beforeStatus : Gap := {}

def interrupted (t : Trace) : Bool :=
  t.beforeLo.fault || t.beforeHi.fault || t.beforeStatus.fault

def healthy (w : Word) : Bool := w &&& 0x28b == 1

theorem reset_rejects (w : Word) (h : w.getLsbD 9 = true) :
    healthy w = false := by unfold healthy; bv_decide

inductive Result where
  | empty
  | failed
  | record (e : Event)

/-- Keep the actual read addresses and words for replay. -/
def access (d : Device) (s : Bus.State) (o : Nat) : (Nat × Word) × Bus.State :=
  let (word, next) := Bus.read d s o
  ((o, word), next)

def execute (d : Device) (s : Bus.State) (t : Trace) :
    (Result × Bus.State) × List (Nat × Word) :=
  let (header, popped) := access d s EVT
  let a := between popped t.beforeLo
  match unpack header.2 with
  | none => ((.empty, a), [header])
  | some h =>
    let (low, a') := access d a EVT_LO
    let (high, b) := access d (between a' t.beforeHi) EVT_HI
    let (status, c) := access d (between b t.beforeStatus) STATUS
    ((if healthy status.2 then .record ⟨h, high.2 ++ low.2⟩ else .failed, c),
      [header, low, high, status])

def read (d : Device) (s : Bus.State) (t : Trace) := (execute d s t).1

def finalState (s : Bus.State) (t : Trace) :=
  between (between (between s t.beforeLo) t.beforeHi) t.beforeStatus

theorem empty_read (d : Device) (s : Bus.State) (old : BitVec 64) (t : Trace) :
    read d {s with queue := ⟨[], old⟩} t =
      (.empty, between {s with queue := ⟨[], old⟩} t.beforeLo) := by rfl

private theorem join (x : BitVec 64) :
    x.extractLsb' 32 32 ++ x.extractLsb' 0 32 = x := by bv_decide

private theorem status_bits (level : BitVec 13) (active : BitVec 3)
    (rst measured timeout lost failed switching locked : Bool) :
    healthy (0#3 ++ level ++ 0#6 ++ BitVec.ofBool rst ++ BitVec.ofBool measured ++
      BitVec.ofBool timeout ++ active ++ BitVec.ofBool lost ++ BitVec.ofBool failed ++
      BitVec.ofBool switching ++ BitVec.ofBool locked) =
      (locked && !switching && !lost && !timeout && !rst) := by
  unfold healthy
  rw [show (0x28b : Word) = (0#3 ++ 0#13 ++ 0#6 ++ 1#1 ++ 0#1 ++ 1#1 ++
    0#3 ++ 1#1 ++ 0#1 ++ 1#1 ++ 1#1) from rfl]
  repeat' rw [BitVec.and_append]
  simp only [BitVec.and_zero]
  cases rst <;> cases timeout <;> cases lost <;> cases switching <;> cases locked <;> rfl

theorem status_ok (s : Bus.State) :
    healthy s.status = (s.ready && !s.lost && !s.nowFailed && !s.resetSeen) := by
  exact status_bits _ _ _ _ _ _ _ _ _

private theorem gap_health (s : Bus.State) (g : Gap) :
    healthy (between s g).status = (!g.fault && healthy s.status) := by
  rw [status_ok, status_ok]
  cases h : g.resetSeen <;> cases l : g.lockLost <;>
    simp [between, Gap.fault, h, l, State.ready, State.loseLock]

theorem final_health (s : Bus.State) (t : Trace) :
    healthy (finalState s t).status = (!interrupted t && healthy s.status) := by
  simp only [finalState, gap_health, interrupted]
  bv_decide

/-- The status check observes sticky RESET directly from the bus model.
The complete FIFO and latch postcondition applies even on rejection. -/
theorem transaction (d : Device) (s : Bus.State) (e : Event) (xs : List Event)
    (old : BitVec 64) (t : Trace) (valid : d.valid e) :
    read d {s with queue := ⟨e :: xs, old⟩} t =
      (if !interrupted t && healthy s.status then .record e else .failed,
       finalState {s with queue := ⟨xs, e.tick⟩} t) := by
  let p := {s with queue := (⟨xs, e.tick⟩ : Event.State)}
  let a := between p t.beforeLo
  let b := between a t.beforeHi
  have hd := Registers.header e.header (Nat.lt_of_lt_of_le valid.1 d.channelsOK.2)
    (Nat.lt_trans valid.2 (Nat.lt_succ_of_le (d.binsOK _ valid.1).2))
  have eq : read d {s with queue := ⟨e :: xs, old⟩} t =
      (if healthy (finalState p t).status then
        .record ⟨e.header, hi b.queue ++ lo a.queue⟩ else .failed, finalState p t) := by
    have pop : access d {s with queue := ⟨e :: xs, old⟩} EVT =
        ((EVT, pack (some e.header)), p) := rfl
    unfold read execute
    simp only [pop, hd]
    rfl
  rw [eq, final_health]
  have same : healthy p.status = healthy s.status := by rw [status_ok, status_ok]; rfl
  rw [same]
  split
  · rename_i ok
    simp [interrupted, Gap.fault] at ok
    obtain ⟨⟨⟨⟨lr, ll⟩, ⟨hr, hl⟩⟩, _⟩, _⟩ := ok
    simp [b, a, between, p, lr, ll, hr, hl, Event.insert, hi, lo, join]
  · rfl

theorem recover (d : Device) (s : Bus.State) (sameCycle : List Event) :
    let a := {s with queue := Event.insert s.queue sameCycle}
    let b := (write d a CLEAR 1).2
    b.queue = ⟨[], s.queue.latch⟩ ∧
    (Bus.read d b EVT_HI).1 ++ (Bus.read d s EVT_LO).1 = s.queue.latch ∧
    (Bus.read d (between s {resetSeen := true}) EVT_HI).1 = 0 :=
  by
    refine ⟨rfl, join s.queue.latch, ?_⟩
    change (0#64).extractLsb' 32 32 = 0
    decide

/-- Drain only the predecessors. Their values are immaterial. The reader
uses the same offset accesses for each pop, with arbitrary later arrivals. -/
def drainBus (d : Device) (s : Bus.State) : List Arrivals → Bus.State
  | [] => s
  | a :: rest =>
    let (header, p) := Bus.read d s EVT
    if header.getLsbD 31 then
      let l := (Bus.read d (between p ⟨a.beforeLo, false, false⟩) EVT_LO).2
      let h := (Bus.read d (between l ⟨a.beforeHi, false, false⟩) EVT_HI).2
      let checked := (Bus.read d h STATUS).2
      drainBus d (between checked ⟨a.afterHi, false, false⟩) rest
    else p

private theorem packed_valid (h : Header) : (pack (some h)).getLsbD 31 = true := by
  unfold pack
  generalize BitVec.ofNat 8 h.channel = ch
  generalize BitVec.ofNat 16 h.bin = bin
  bv_decide

theorem drain_state (d : Device) (s : Bus.State) (ops : List Arrivals) :
    drainBus d s ops = {s with queue := afterReads s.queue ops} := by
  induction ops generalizing s with
  | nil => rfl
  | cons a rest ih =>
    obtain ⟨q, hq⟩ : ∃ q, s = {s with queue := q} := ⟨s.queue, rfl⟩
    rw [hq]
    cases q with
    | mk fifo old =>
      cases fifo with
      | nil => rfl
      | cons e xs =>
        let p := {s with queue := (⟨xs, e.tick⟩ : Event.State)}
        have pop : Bus.read d {s with queue := ⟨e :: xs, old⟩} EVT =
            (pack (some e.header), p) := rfl
        rw [drainBus]
        simp only [pop, packed_valid, ite_true, afterReads, read_head]
        rw [ih]
        rfl

end TsSpec.Protocol
