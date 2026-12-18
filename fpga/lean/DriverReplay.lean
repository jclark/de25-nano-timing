import TsSpec.Polling

/-! Script the production enable and IRQ paths. A posted write is
followed by the driver's STATUS readback. Events may keep arriving
during a drain. Use an identity timestamp conversion in the host shim. -/
open TsSpec TsSpec.Driver TsSpec.Bus TsSpec.Registers

def device : Device where
  channels := 8
  logDepth := 2
  freq := 400000000
  bins := fun _ => 4
  channelsOK := by decide
  depthOK := by decide
  freqOK := by decide
  binsOK := by intros; decide

def rd (o : Nat) (w : Word) := IO.println s!"R {o} {w.toNat}"
def wr (o : Nat) (w : Word) : IO Unit := do
  IO.println s!"W {o} {w.toNat}"
  rd STATUS 1

def masks (c : Config) : IO Unit := do
  wr ENABLE c.rise
  wr FALLING c.fall

def emit (k edges mode : Nat) : IO Unit := do
  let up := edges % 2 == 1
  let down := edges ≥ 2
  let initial : Config := ⟨1 <<< ((k+1)%8), 0, fun _ => 0, fun _ => 0⟩
  let bad : Config := ⟨0, 0, fun _ => 0, fun _ => 0⟩
  let tick := 0x100000010#64
  let missed := 0x87654321#32
  let cfg := initial.set k up down tick missed
  IO.println s!"T {k} {edges} {mode}"
  if mode == 6 then
    masks (initial.off k)
    return
  rd STATUS 1
  if mode == 7 then return
  masks (initial.off k)
  rd IDLE 0
  rd IDLE (if mode == 1 then 0 else (1 : Word) <<< k)
  if mode == 1 then return
  rd (MISSED + 4*(k/4)) missed
  rd NOW_LO (tick.extractLsb' 0 32)
  rd NOW_HI (tick.extractLsb' 32 32)
  rd STATUS (if mode == 2 then 129 else 1)
  if mode == 2 then
    masks bad
    return
  masks cfg
  IO.println s!"S {tick.toNat} {(cfg.missed k).toNat}"
  rd STATUS 1
  let mut invalid := false
  for j in [:2 * device.depth] do
    if mode == 3 && j == 3 then
      rd EVT 0
      return
    let e : Event.Event := ⟨⟨if j == 5 then 8 else k, j % 2 == 1, if j == 6 then 4 else 1⟩,
      tick + BitVec.ofNat 64 j - 1⟩
    rd EVT (pack (some e.header))
    rd EVT_LO (e.tick.extractLsb' 0 32)
    rd EVT_HI (e.tick.extractLsb' 32 32)
    let fail := mode == 4 && j == 1
    rd STATUS (if fail then 513 else 1)
    if fail then
      masks bad
      invalid := true
    if report device cfg invalid e then IO.println s!"E {k} {e.tick.toNat}"

def main : IO Unit := do
  IO.println (String.intercalate " " (polls.map fun p =>
    s!"{(p.1.headD .snapshot).offset} {p.2}"))
  for k in [:8] do
    for edges in [1,2,3] do
      for mode in [:8] do emit k edges mode
