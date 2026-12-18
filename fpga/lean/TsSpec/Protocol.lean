import TsSpec.Registers

/-!
# One locked 0.1 read
The reader owns EVT through STATUS. CLEAR and other readers are excluded.
A gap contains any successful insertions in arbitration order. If reset
occurs, only insertions following the last reset survive in that gap.
An insertion on the EVT cycle belongs to the first gap, after the pop.
-/
namespace TsSpec.Protocol
open TsSpec.Event TsSpec.Registers

structure Gap where
  arrivals : List Event := []
  resetSeen : Bool := false

def between (s : State) (g : Gap) : State :=
  insert (if g.resetSeen then reset else s) g.arrivals

structure Trace where
  beforeLo : Gap := {}
  beforeHi : Gap := {}
  beforeStatus : Gap := {}

def interrupted (t : Trace) : Bool :=
  t.beforeLo.resetSeen || t.beforeHi.resetSeen || t.beforeStatus.resetSeen

/-- The bits examined by the reader. The remaining bits are unconstrained. -/
def healthy (w : BitVec 32) : Bool := w &&& 0x28b == 1

theorem reset_rejects (w : BitVec 32) (h : w.getLsbD 9 = true) :
    healthy w = false := by
  unfold healthy
  bv_decide

inductive Result where
  | empty
  | failed
  | record (e : Event)

/-- Read the actual packed words. The status argument supplies the final
bus observation, including any independent clock fault. -/
def finish (decoded : Option Header) (popped : State) (t : Trace) (status : BitVec 32) : Result × State :=
  let a := between popped t.beforeLo
  match decoded with
  | none => (.empty, a)
  | some header =>
    let b := between a t.beforeHi
    let c := between b t.beforeStatus
    (if healthy status then .record ⟨header, hi b ++ lo a⟩ else .failed, c)

def read (s : State) (t : Trace) (status : BitVec 32) : Result × State :=
  let (h, popped) := evt s
  finish (unpack (pack h)) popped t status

theorem empty_read (old : BitVec 64) (t : Trace) (st : BitVec 32) :
    read ⟨[], old⟩ t st = (.empty, between ⟨[], old⟩ t.beforeLo) := by
  rfl

private theorem join (x : BitVec 64) :
    x.extractLsb' 32 32 ++ x.extractLsb' 0 32 = x := by bv_decide

/-- The interface requires RESET to remain visible through STATUS.
Given this guarantee the result is the old head or a failure, and the
queue and latch have exactly the effects of one pop and the three gaps. -/
theorem transaction (e : Event) (xs : List Event) (old : BitVec 64)
    (t : Trace) (st : BitVec 32)
    (ch : e.header.channel < 32) (bin : e.header.bin < 65535)
    (sticky : interrupted t = true → st.getLsbD 9 = true) :
    read ⟨e :: xs, old⟩ t st =
      (if healthy st then .record e else .failed,
       between (between (between ⟨xs, e.tick⟩ t.beforeLo) t.beforeHi) t.beforeStatus) := by
  change finish (unpack (pack (some e.header))) ⟨xs, e.tick⟩ t st = _
  rw [Registers.header e.header ch bin]
  simp only [finish]
  by_cases ok : healthy st = true
  · have no : interrupted t = false := by
      cases h : interrupted t with
      | false => rfl
      | true => have := reset_rejects st (sticky h); simp [ok] at this
    simp [interrupted] at no
    simp [ok, between, no.1.1, no.1.2, Event.insert, lo, hi, join]
  · simp [ok]

/-- An explicit recovery can discard queued events without damaging
either word of an existing latch. A reset instead zeroes both. -/
theorem recover (s : State) (sameCycle : List Event) :
    clear (insert s sameCycle) = ⟨[], s.latch⟩ ∧
    hi (clear s) ++ lo s = s.latch ∧ hi reset ++ lo reset = 0#64 :=
  ⟨rfl, join _, rfl⟩

end TsSpec.Protocol
