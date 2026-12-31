import TsSpec.Late

/-! Witnesses on one channel. The actual bus masks the write while a
timed-out calibration is still running. All acceptance gaps can be empty. -/
namespace TsSpec.Driver.Examples
open Bus Registers Memory

def dev : Device := {
  channels := 1, logDepth := 1, freq := 100000000, falling := false
  bins := fun _ => 1, channelsOK := by decide, depthOK := by decide
  freqOK := by decide, binsOK := by intros; decide }

def cold : Shared := {cfg := ⟨0,0,fun _ => 0,fun _ => 0⟩, ready := true, tables := fun _ => [25]}
def request : Request := ⟨true,true,false⟩
def initial : State := {disabled := 1, locked := true, resetSeen := false}
def busy := (write dev initial CAL 0x100).2
def response : Response := {elapsed := 1, tick := 12}
def seen (s : State) := (read dev s NOW_LO response).2
def armed := cold.select 0 request 12 0
def result (s : State) := masks dev (seen s) armed.cfg

def install (s : State) (off : masks dev s (cold.off 0).cfg = s)
    (idle : (read dev s IDLE).1.getLsbD 0) (ok : readStatus dev (seen s))
    (data : armed = cold.select 0 request (now dev s (seen s) response)
      (missedWord dev s 0 {})) (tables := cold.tables) :
    Capture dev {cold with tables} 0 request s (result s) {armed with tables} where
  idle := s
  offState := s
  missed := s
  low := s
  high := seen s
  check := seen s
  issueOn := seen s
  response := response
  off := by
    have w := Edges.immediate dev s (cold.off 0).cfg
    rw [off] at w
    exact w
  poll := .hit idle
  gap := .stop _
  sample := .stop _
  snapshot := ⟨.stop _,.stop _⟩
  good := ok
  before := .stop _
  update := congrArg (fun m : Shared => {m with tables}) data
  writes := Edges.immediate _ _ _

/-- The same request succeeds on the idle device. -/
theorem success : Enable dev cold 0 request initial (result initial) armed .install ∧
    (result initial).enable = 1 ∧ armed.cfg.since 0 = 12 :=
  ⟨.success (.stop _) rfl (install initial rfl rfl rfl rfl),rfl,rfl⟩

/-- A genuine START, final busy poll, then reacquisition with a healthy
status. A software timeout does not cancel the hardware burst. -/
theorem timeout : Begin dev cold 0 false initial busy (cold.hold 0) .pending ∧
    pollCal busy dev 0 100 true = .finish .timeout none ∧
    EndCal dev (cold.hold 0) 0 false busy .timeout none busy cold .timeout := by
  have posted := Store.immediate dev initial CAL (startWord 0) (a := CAL) (by decide) (by decide)
  refine ⟨Begin.start (.stop _) rfl (.hit rfl) posted, rfl, ?_⟩
  have e := EndCal.checked (d := dev) (m := cold.hold 0) (k := 0) (probing := false)
    (s := busy) (result := .timeout) (centers := none) rfl rfl rfl
  rw [commit_none] at e
  exact e

def omitBusy (s : State) :=
  decideEnable false request.on cold.ready (!cold.bad && readStatus dev s)
    (cold.reserved.getLsbD 0) false (matchesEdges cold.cfg 0 request) true true

def later := finishCal (result busy) (some (fun _ => 4096))

/-- After polling times out RAM has no reservation. Omitting only the
BUSY check makes a fully flushed transaction report a false success.
Even the unmodified retry then skips the required write. -/
theorem lost_enable :
    (read dev busy CAL).1.getLsbD 9 ∧ cold.reserved = 0 ∧
    omitBusy busy = .install ∧ Nonempty (Capture dev cold 0 request busy (result busy) armed) ∧
    armed.enabled = 1 ∧ (result busy).enable = 0 ∧ later.cal.busy = false ∧
    Enable dev armed 0 request later later armed .unchanged ∧ later.enable = 0 :=
  ⟨rfl,rfl,rfl,⟨install busy rfl rfl rfl rfl⟩,rfl,rfl,rfl,
   .noWrite (.stop _) rfl (by simp),rfl⟩

def completed := finishCal busy (some (fun _ => 4096))

theorem retry :
    Enable dev cold 0 request busy busy cold .busy ∧
    Enable dev cold 0 request completed (result completed) armed .install ∧
    (result completed).enable = 1 :=
  ⟨.noWrite (.stop _) rfl (by simp),
   .success (.stop _) rfl (install completed rfl rfl rfl rfl),rfl⟩

open Lifetime

def finish : Background := {
  increments := fun _ => 0, unreliable := 0, arrival := none, idle := 1
  remaining := fun _ => 0, notice := false, enabled := false, ready := true
  returning := false, level := false, calEnd := true, counts := some (fun _ => 4096)
  locked := true, measured := false, fault := false, newLoss := false
  restore := false, restoring := false, publish := false, active := 0, failed := false }

theorem completion : During dev busy completed := by
  have ok : finish.Legal dev busy (fun _ => {}) := by
    constructor <;> try decide
    all_goals simp [finish, Source.Sound,busy,initial,dev,write,controls,update]
  exact .next finish _ ok (.stop _)

def running := use (use {stage := .sysfs} .bins 1) .ptp 1
def live (p : PHC) : Boundary := ⟨initial,cold,none,p,running⟩

theorem published_at (p : PHC) (period : Nat) (wide : 25 < period) :
    Session dev period p (live p) := by
  have clear : Probe.Clear dev initial initial := ⟨_,.stop _,⟨rfl,rfl⟩,by decide,.stop _,rfl⟩
  have x := Session.probe (period := period) (p := p) clear (fun _ => [25])
    (by intro k _; simp [Probe.initial,TableOK,dev,wide])
  have a := Session.linux x (.acquire .clock rfl rfl rfl) rfl (by simp [canLeave,boot,mapped,Stage.level])
  have b := Session.linux a (.acquire .line rfl rfl rfl) rfl (by simp [canLeave,Boundary.clock,boot,Stage.level])
  have c := Session.linux b (.acquire .ready rfl rfl rfl) rfl (by simp [canLeave,Boundary.clock,boot,Stage.level])
  have d := Session.linux c (.acquire .worker rfl rfl rfl) rfl (by simp [canLeave,Boundary.clock,boot,Stage.level])
  have e := Session.linux d (.acquire .sysfs rfl rfl rfl) rfl (by simp [canLeave,Boundary.clock,boot,Stage.level])
  have f := Session.linux e (.enter .bins (by simp [admitted,Live,Boundary.clock,boot,mapped,Client.source]))
    rfl (by simp [canLeave,Boundary.clock,boot,Stage.level,use])
  exact Session.linux f (.enter .ptp (by simp [admitted,Live,Boundary.clock,boot,Client.source,Stage.level,use]))
    rfl (by simp [canLeave,Boundary.clock,boot,Stage.level,use])

theorem published (p : PHC) : Session dev 100 p (live p) := published_at p 100 (by decide)

def calibrated := commit (cold.hold 0) 0 (some [50])

/-- A sysfs caller sleeps while PTP tries the same channel. It fails
both during the reservation and after the timeout. Completion then
allows a fresh enable. All these prefixes share one execution. -/
theorem interleaved (p : PHC) :
    Session dev 100 p ⟨result completed,{armed with tables := calibrated.tables},none,p,running⟩ := by
  have a := Session.callback (published p) (c := .bins) Nat.zero_lt_one (.beginCal timeout.1)
  have race : Enable dev (cold.hold 0) 0 request busy busy (cold.hold 0) .busy :=
    .noWrite (.stop _) rfl (by simp)
  have b := Session.callback a (c := .ptp) Nat.zero_lt_one (.extts (by decide) race)
  have c : Session dev 100 p ⟨busy,cold.hold 0,some ⟨0,false,pollCal busy dev 0 100 true⟩,p,running⟩ :=
    Session.outside b (.poll true)
  rw [timeout.2.1] at c
  have e := Session.callback c (c := .bins) Nat.zero_lt_one
    (.finish (k := 0) (r := .timeout) (cs := none) rfl timeout.2.2)
  have f := Session.callback e (c := .ptp) Nat.zero_lt_one (.extts (by decide) retry.1)
  have g : Session dev 100 p ⟨completed,calibrated,none,p,running⟩ :=
    f.publish rfl (by decide) (k := 0) (xs := [50])
      ⟨completion,rfl,rfl,rfl,by decide,by simp [cold],rfl,rfl,by decide,rfl⟩
  have op : Enable dev calibrated 0 request completed (result completed)
      {armed with tables := calibrated.tables} .install :=
    .success (.stop _) rfl (install completed rfl rfl rfl rfl calibrated.tables)
  exact Session.callback g (c := .ptp) Nat.zero_lt_one (.extts (by decide) op)

def failed := ({finish with counts := none} : Background).advance false busy

theorem failed_completion : During dev busy failed := by
  let fail := {finish with counts := none}
  have ok : fail.Legal dev busy (fun _ => {}) := by
    constructor <;> try decide
    all_goals simp [fail,finish,Source.Sound,busy,initial,dev,write,controls,update]
  exact .next fail _ ok (.stop _)

/-- The same timeout at 100 MHz can lead to either a new 5 ns centre
or the original 25 Q32 units. While BUSY, neither can be read. -/
theorem late_readback :
    let p := Probe.phc dev.freq 0 0
    let b := Late.returned (live p) busy (cold.hold 0)
    ∃ s, Late.Returned dev s 0 b ∧ Late.showCenter dev b 0 0 = none ∧
      Late.Completion dev s 0 b completed (some [4096]) true ∧
      Late.Completion dev s 0 b failed none true ∧
      Late.showCenter dev (Late.settled dev s 0 b completed (some [4096]) true) 0 0 =
        some 21474836480 ∧
      Late.showCenter dev (Late.settled dev s 0 b failed none true) 0 0 = some 25 := by
  let p := Probe.phc dev.freq 0 0
  let b := Late.returned (live p) busy (cold.hold 0)
  have h : Calibrated dev (live p) := ⟨0,0,published_at p _ (by decide)⟩
  obtain ⟨_,_,_,_,s,_,owner⟩ := Late.timeout h Nat.zero_lt_one timeout.1
    (.stop _) rfl (.stop _) rfl rfl rfl rfl
  have success : Late.Completion dev s 0 b completed (some [4096]) true :=
    ⟨owner,completion,rfl,rfl,by rw [(Late.command owner.accepted ..).2.2.1]; rfl,fun _ => rfl⟩
  have fail : Late.Completion dev s 0 b failed none true :=
    ⟨owner,failed_completion,rfl,rfl,by rw [(Late.command owner.accepted ..).2.2.1]; rfl,
      fun no => by contradiction⟩
  obtain ⟨skip,w,yes,high⟩ := success.readback 0 0 (by decide) (by decide)
  obtain ⟨_,v,no,low⟩ := fail.readback 0 0 (by decide) (by decide)
  refine ⟨s,owner,skip,success,fail,yes.trans ?_,no.trans ?_⟩
  · rw [show Late.choice dev 0 (some [4096]) true = some [21474836480] by decide] at high
    exact congrArg some (BitVec.eq_of_toNat_eq (Option.some.inj high.symm))
  · exact congrArg some (BitVec.eq_of_toNat_eq (Option.some.inj low.symm))

/-- An enable after hardware publication still sees the reservation
until software finishes its status check. -/

theorem readout (p : PHC) :
    Session dev 100 p ⟨completed,calibrated,none,p,running⟩ ∧ calibrated.tables 0 = [50] := by
  have a := Session.callback (published p) (c := .bins) Nat.zero_lt_one (.beginCal timeout.1)
  have b := Session.outside a (.gap completion)
  have c := Session.outside b (.poll false)
  change Session dev 100 p ⟨completed,cold.hold 0,some ⟨0,false,pollCal completed dev 0 100 false⟩,p,running⟩ at c
  rw [show pollCal completed dev 0 100 false = .finish .success (some [50]) by rfl] at c

  have race : Enable dev (cold.hold 0) 0 request completed completed (cold.hold 0) .busy :=
    .noWrite (.stop _) rfl (by simp)
  have f := Session.callback c (c := .ptp) Nat.zero_lt_one (.extts (by decide) race)

  have op : EndCal dev (cold.hold 0) 0 false completed .success (some [50]) completed
      calibrated .success := .checked rfl rfl rfl
  exact ⟨Session.callback f (c := .bins) Nat.zero_lt_one
    (.finish (k := 0) (r := .success) (cs := some [50]) rfl op),rfl⟩

/-- CPU 0 starts the burst. CPU 1 begins with a stale RAM view, takes
the lock and runs an enable while CPU 0 reaches its polling deadline. -/
theorem two_cpus :
    ∃ r, Lock.Execution dev 100 busy r (some ⟨0,false,.finish .timeout none⟩) ∧
      r.holder = some ⟨1,false⟩ ∧ (r.view 1).reserved = 1 ∧ r.published.reserved = 1 := by
  let ram : Lock.RAM := ⟨cold,fun _ => cold,fun _ => false,none⟩
  have init : History dev 100 initial cold none :=
    History.init initial (by decide) cold rfl rfl rfl rfl
  have a := Lock.Execution.enter (Lock.Execution.boot (r := ram) init rfl) 0 rfl
  have b := Lock.Execution.publish a (h := ⟨0,false⟩) rfl (.start timeout.1)
  have c := Lock.Execution.enter b 1 rfl
  have race : Enable dev (cold.hold 0) 0 request busy busy (cold.hold 0) .busy :=
    .noWrite (.stop _) rfl (by simp)
  have d := Lock.Execution.outside c 0 (by intro h e; cases e; decide) (.poll true)
  have e := Lock.Execution.run d (h := ⟨1,false⟩) rfl (.enable (by decide) race)
  rw [timeout.2.1] at e
  exact ⟨_,e,rfl,rfl,rfl⟩

end TsSpec.Driver.Examples
