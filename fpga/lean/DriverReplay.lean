import TsSpec.Setup
import TsSpec.Adjust
import TsSpec.Polling
import TsSpec.Missed

/-! Script the production driver paths. A posted write is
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

def emit (k edges mode : Nat) (depth := device.depth) : IO Unit := do
  let up := edges % 2 == 1
  let down := edges ≥ 2
  let initial : Config := ⟨1 <<< ((k+1)%8), 0, fun _ => 0, fun _ => 0⟩
  let bad : Config := ⟨0, 0, fun _ => 0, fun _ => 0⟩
  let tick := 0x100000010#64
  let missed := 0x87654321#32
  let cfg := initial.set k up down tick missed
  IO.println s!"T {k} {edges} {mode} {depth}"
  if mode == 6 then
    masks (initial.off k)
    return
  rd STATUS 1
  let cal : Calibration := { busy := mode == 8, channel := (k+2)%8 }
  rd CAL cal.word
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
  for j in [:drainLimit depth] do
    if mode == 3 && j == 3 then
      rd EVT 0
      break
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
  if invalid then return
  let en := cfg.rise ||| cfg.fall
  let s : State := { missed := fun j => cfg.missed j + BitVec.ofNat 8 (if mode == 3 then 256 else 251+j)
                     uncertain := if mode == 5 then 1 <<< k else 0 }
  for bank in [:2] do
    if en &&& (15 <<< (4*bank)) == 0 then continue
    rd (MISSED + 4*bank) (read device s (MISSED + 4*bank)).1
    rd UNCERTAIN (read device s UNCERTAIN).1
    if (checkMissed device s s (4*bank) en 0).incomplete then IO.println s!"U {bank} 1"
    for j in [4*bank:4*bank+4] do
      let n := (checkMissed device s s j en (cfg.missed j)).count
      if en.getLsbD j && n != 0 then IO.println s!"M {j} {n.toNat}"

def snap (tick : Nat) : IO Unit := do
  rd NOW_LO (BitVec.ofNat 32 tick)
  rd NOW_HI (BitVec.ofNat 32 (tick / 2^32))
  rd STATUS 1

def periodic (mode : Nat) : IO Unit := do
  let p : Driver.Output.Schedule := ⟨0,27,1000000,500000,1000027,1000027,500000,0⟩
  let fired := mode == 2 || mode == 4
  let restart := mode == 1 || mode == 7
  let now := if mode == 6 then 950000 else 100
  let some q := Driver.Output.schedule p restart fired now id some p.width
    | throw (IO.userError "schedule rejected")
  let late := if mode == 7 || mode == 8 then 3 else if mode == 9 then 1 else 0
  let keep := Driver.Output.keep p (mode != 4) restart now now
  let target := if keep then p.cycle else q.cycle + min late 2 * p.period
  let result := Driver.Output.attempts restart fun i _ =>
    if mode == 3 then .failed else
    Driver.Output.verify (if mode == 5 then 0 else 0x23) 0x23 1 (if i < late then 1 else 0)
  let err := match result with
    | .busy => 2
    | .failed => 1
    | _ => 0
  IO.println s!"P {mode} {target} {q.high} {now} {restart.toNat} {err}"
  if mode == 4 then
    rd PEROUT 0x6a
    wr PEROUT 0x40
    rd PEROUT 0x2a
  let st := if mode == 4 then 0x2a else 0x23
  let mut prior := p
  let mut atTick := now
  for i in [:3] do
    rd PEROUT st
    if keep then return
    rd PEROUT st
    if mode != 4 then wr PEROUT 0x22
    rd PEROUT 0x26
    if mode == 3 then
      rd PEROUT 0x26
      wr PEROUT 0
      return
    rd PEROUT (if fired then 0x2a else 0x22)
    snap atTick
    let some next := Driver.Output.schedule prior (restart && i == 0) fired atTick id some p.width
      | throw (IO.userError "retry rejected")
    wr TARGET_LO (BitVec.ofNat 32 next.cycle)
    wr TARGET_HI (BitVec.ofNat 32 (next.cycle / 2^32))
    wr WIDTH_LO (BitVec.ofNat 32 next.high)
    wr WIDTH_HI (BitVec.ofNat 32 (next.high / 2^32))
    IO.println s!"W {PEROUT} 35"
    rd PEROUT (if mode == 5 then 0 else 0x23)
    if mode == 5 then return
    atTick := if i < late then next.cycle else atTick + 100
    snap atTick
    rd PEROUT 0x23
    if i >= late || i == 2 then return
    snap atTick
    prior := next

def adjustTest (mode : Nat) : IO Unit := do
  let c : Timestamp.Clock := ⟨0,50*2^32+17,2^32,2^32⟩
  let op := match mode with
    | 0 => Adjustment.rate (2^32 + 4294)
    | 1 => Adjustment.set 123
    | 2 => Adjustment.shift (-80)
    | _ => Adjustment.shift 10
  let t := mapping c 100 op
  IO.println s!"A {mode} {t.anchor} {t.time / 2^32} {t.time % 2^32} {t.rate}"
  snap 100

def main : IO Unit := do
  IO.println (String.intercalate " " (polls.map fun p =>
    s!"{(p.1.headD .snapshot).offset} {p.2}"))
  for k in [:8] do
    for edges in [1,2,3] do
      for mode in [:8] do emit k edges mode
  emit 2 3 0 4096
  emit 2 1 8
  for mode in [:10] do periodic mode
  for mode in [:4] do adjustTest mode
  for mode in [:9] do
    let hist : List Nat := match mode with
      | 4 => [0,0,1024,3072]
      | 5 => [1024,0,0,3072]
      | 6 => [1024,3072,0,0]
      | 7 => [4095,0,0,0]
      | _ => [1024,1024,1024,1024]
    let s : State := { locked := true, disabled := 255, resetSeen := false }
    let some (t,_) := Setup.reserve device s 2 0 0 | throw (IO.userError "reserve")
    let done := finishCal t (if mode == 1 then none else
      some (fun k => BitVec.ofNat 32 hist[k]!))
    let final := if mode == 8 then t else
      if mode == 2 then {done with cal := {done.cal with channel := 3}} else done
    let result := Setup.counts device final 2
    let table := result.bind fun counts =>
      Setup.binCenters (2^32) ((List.finRange 4).map fun k => (counts k).toNat)
    let good := mode != 3
    IO.println s!"C {if mode == 8 then 2 else if good && table.isSome then 0 else 1}"
    rd STATUS s.status
    rd CAL s.cal.word
    rd IDLE (s.idle device)
    IO.println s!"W {CAL} 258"
    rd CAL t.cal.word
    IO.println s!"r {CAL} {t.cal.word.toNat}"
    IO.println s!"r {CAL} {final.cal.word.toNat}"
    if let some counts := result then
      for k in List.finRange 4 do
        IO.println s!"w {CALBIN} {k.val}"
        IO.println s!"r {STATUS} 1"
        IO.println s!"r {CAL_COUNT} {(counts k).toNat}"
    rd STATUS (if mode == 3 then 513 else 1)
    if mode == 3 then masks ⟨0,0,fun _ => 0,fun _ => 0⟩
    for center in Setup.install [1,2,3,4] table false true good do
      IO.println center
    if calBusy final.cal.word 2 then
      -- The poll timed out. Retry the same enable before and after completion.
      rd STATUS 1
      rd CAL final.cal.word
      rd STATUS 1
      rd CAL done.cal.word
      let off : Config := ⟨0,0,fun _ => 0,fun _ => 0⟩
      masks off
      rd IDLE (done.idle device)
      rd MISSED 0
      snap 100
      masks (off.set 2 true false 100 0)
  for result in [SwitchResult.success, .failure true true] do
    let d := {device with refs := 1, refsOK := by decide}
    let s : State := { locked := true, disabled := 255, resetSeen := false }
    let st := (Setup.switch d s 1 result).2
    IO.println s!"K {st.toNat}"
    IO.println s!"r {IDLE} 255"
    IO.println s!"w {CLKSEL} 1"
    IO.println s!"r {STATUS} 3"
    IO.println s!"r {STATUS} 3"
    IO.println s!"r {STATUS} {st.toNat}"
