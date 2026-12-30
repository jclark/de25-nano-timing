import TsSpec.Micro.Service
import TsSpec.Missed

/-! Parameterised event path. The control registers use their bus
semantics. The queue, latch, grant, cursor, acknowledgements and missed
bytes use the clocked FIFO. The payload has the advertised bin width. -/
namespace TsSpec.Micro.Array
open Bus Registers

structure Payload (d : Device) (ch : Fin d.channels) where
  tick : BitVec 64
  fall : Bool
  bin : Fin (d.bins ch)

variable {d : Device}

def Payload.record {k : Fin d.channels} (p : Payload d k) : Event.Event :=
  ⟨⟨k.val,p.fall,p.bin.val⟩,p.tick⟩

structure State (d : Device) where
  reg : Bus.State
  fifo : Fifo.State d.channels
  slot : (k : Fin d.channels) → Payload d k

structure Cycle (d : Device) where
  offset : Nat
  wr : Bool
  word : Word
  reply : Response
  request : Fin d.channels → Bool
  delta : Fin d.channels → BitVec 4
  background : Background

def view (s : State d) : Bus.State :=
  {s.reg with queue := s.fifo.queue, missed := fun k =>
    if h : k < d.channels then s.fifo.missed ⟨k,h⟩ else 0}

def Cycle.clear (i : Cycle d) := i.wr && i.offset == CLEAR && i.word.getLsbD 0
def Cycle.pop (i : Cycle d) := !i.wr && i.offset == EVT

def input (s : State d) (i : Cycle d) : Fifo.Input d.channels :=
  ⟨true, s.reg.switching, i.background.publish, i.clear, i.pop, i.request,
    fun k => (s.slot k).record, i.delta⟩

def actions (s : State d) (i : Cycle d) : Background :=
  let j := input s i
  {i.background with
    arrival := (Fifo.grant d.depth s.fifo j).map j.payload
    increments := fun k => if h : k < d.channels then
      let ch : Fin d.channels := ⟨k,h⟩
      (i.delta ch).zeroExtend 8 + (if j.resync && Fifo.pending s.fifo j ch then 1 else 0)
      else 0}

def access (b : Bus.State) (i : Cycle d) :=
  if i.wr then write d b i.offset i.word else read d b i.offset i.reply

def step (s : State d) (i : Cycle d) (slots : (k : Fin d.channels) → Payload d k) : State d :=
  ⟨(actions s i).advance i.clear (access (view s) i).2,
   Fifo.step d.depth s.fifo (input s i), slots⟩

private theorem frame (b : Bus.State) (i : Cycle d) (no : i.clear = false) :
    (access b i).2.queue = (if i.pop then (Event.evt b.queue).2 else b.queue) ∧
    (access b i).2.missed = b.missed := by
  cases wr : i.wr
  · simp only [access, Cycle.pop, wr, Bus.read, Bool.not_false, Bool.true_and,
      Bool.false_eq_true, ite_false, beq_iff_eq]
    split
    · simp
    · unfold snapshotRead
      (repeat' split) <;> exact ⟨rfl,rfl⟩
  · simp [Cycle.clear, wr] at no
    simp only [access, Cycle.pop, wr, Bus.write, ite_true, Bool.not_true, Bool.false_and,
      Bool.false_eq_true, ite_false]
    by_cases member : i.offset ∈ controls
    · rw [ite_eq_left member]
      simp [controls] at member
      generalize eq : i.offset = o at *
      rcases member with h|h|h|h|h|h|h|h|h|h|h|h|h|h <;> subst o <;>
        simp (config := {ground := true}) [update, program, CLEAR] at no ⊢ <;>
        (repeat' split) <;> first | exact ⟨rfl,rfl⟩ | simp_all
    · rw [ite_eq_right member]; exact ⟨rfl,rfl⟩


theorem cycle (s : State d) (i : Cycle d) (slots : (k : Fin d.channels) → Payload d k) :
    view (step s i slots) = (actions s i).advance i.clear (access (view s) i).2 := by
  let b := (actions s i).advance i.clear (access (view s) i).2
  have q : (step s i slots).fifo.queue = b.queue := by
    cases cl : i.clear
    · have first := (frame (view s) i cl).1
      simp only [step, Fifo.step, Fifo.update, b, Background.advance, first, cl,
        input, Bool.not_true, Bool.false_eq_true, ite_false]
      rfl
    · obtain ⟨wr,off,bit⟩ : i.wr ∧ i.offset = CLEAR ∧ i.word.getLsbD 0 := by
        simpa [Cycle.clear, and_assoc] using cl
      have clear : (access (view s) i).2.queue = Event.clear s.fifo.queue := by
        simp only [access, wr, off, ite_true]
        change (if i.word.getLsbD 0 then _ else (view s)).queue = _
        rw [bit]; rfl
      have pop : i.pop = false := by simp [Cycle.pop, wr]
      rw [show b.queue = Event.clear s.fifo.queue by
            simp only [b, Background.advance, cl, ite_true, clear]]
      exact (Fifo.cleared _ _ _ rfl cl pop).1
  have m : (fun k => if h : k < d.channels then (step s i slots).fifo.missed ⟨k,h⟩ else 0) =
      b.missed := by
    funext k
    cases cl : i.clear
    · have old := (frame (view s) i cl).2
      simp only [b, Background.advance, old]
      by_cases valid : k < d.channels <;>
        simp [step, cl, view, actions, Fifo.step, input,
          valid, BitVec.add_assoc]
    · simp [b, step, Background.advance, cl, input, Fifo.step]
  change {b with queue := (step s i slots).fifo.queue, missed := _} = b
  rw [q, m]

theorem valid_arrival (s : State d) (i : Cycle d) (r : Event.Event)
    (got : (actions s i).arrival = some r) : d.valid r := by
  obtain ⟨k,_,rfl⟩ := Option.map_eq_some_iff.mp got
  exact ⟨k.isLt, (s.slot k).bin.isLt⟩

def board : Device where
  channels := 21
  logDepth := 6
  bins := fun _ => 12
  freq := 400000000
  internal := 0x100000
  divMask := 0xf0000
  refs := 4
  channelsOK := by decide
  depthOK := by decide
  freqOK := by decide
  binsOK := by intros; decide

theorem production (s : State board) (i : Cycle board) (slots : (k : Fin board.channels) → Payload board k)
    (size : s.fifo.queue.fifo.length ≤ 64) :
    view (step s i slots) = (actions s i).advance i.clear (access (view s) i).2 ∧
    (step s i slots).fifo.queue.fifo.length ≤ 64 :=
  ⟨cycle s i slots, Fifo.capacity board.depth s.fifo (input s i) size⟩

end TsSpec.Micro.Array
