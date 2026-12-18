import TsSpec.Protocol

/-! Emit independent transactions and their expected driver and FIFO results.
A gap code 1 inserts a record, 2 resets, 3 loses lock, and 0 leaves the device alone. -/
open TsSpec.Event TsSpec.Protocol

def device : TsSpec.Bus.Device where
  channels := 2
  logDepth := 3
  freq := 400000000
  bins := fun _ => 4
  refs := 4
  channelsOK := by decide
  depthOK := by decide
  freqOK := by decide
  binsOK := by intros; decide

def sample (i : Nat) : Event :=
  ⟨⟨i % 2, i % 3 == 1, i % 4⟩,
   BitVec.ofNat 64 (if i == 0 then 2^64-1 else i * 0x100000005)⟩

def gap (i code : Nat) : Gap :=
  ⟨if code == 1 then [sample i] else [], code == 2, code == 3⟩

def emit (size a b c status : Nat) : IO Unit := do
  let queue := (List.range size).map sample
  let trace : Trace := ⟨gap 3 a, gap 4 b, gap 5 c⟩
  let st := BitVec.ofNat 32 status
  let initial : TsSpec.Bus.State := {
    queue := ⟨queue, 0⟩
    locked := st.getLsbD 0
    switching := st.getLsbD 1
    failed := st.getLsbD 2
    lost := st.getLsbD 3
    active := st.extractLsb' 4 3
    nowFailed := st.getLsbD 7
    measured := st.getLsbD 8
    resetSeen := st.getLsbD 9 }
  let ((result, final), accesses) := execute device initial trace
  let (rc, e) := match result with
    | .record e => (1, e)
    | .empty => (0, sample 0)
    | .failed => (2, sample 0)
  let words := [size, a, b, c, status, rc, e.header.channel, e.header.falling.toNat,
                e.header.bin, e.tick.toNat, final.queue.latch.toNat, final.queue.fifo.length] ++
                accesses.flatMap (fun (o, w) => [o, w.toNat])
  IO.println (String.intercalate " " (words.map toString))

def main : IO Unit := do
  for size in [0, 1, 2, 3] do
    for a in [0, 1, 2, 3] do
      if size == 0 then emit size a 0 0 1
      else
        for b in [0, 1, 2, 3] do
          for c in [0, 1, 2, 3] do
            for st in [1, 0, 3, 9, 129, 513, 0x1fff0175] do
              emit size a b c st
