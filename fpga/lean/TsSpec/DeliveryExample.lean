import TsSpec.Delivery
import TsSpec.SelectionExamples

/-! A complete instance of the forward theorem, including probe,
registration and an actual enable transaction on the one-channel device. -/
namespace TsSpec.Driver.Examples.Delivery
open Bus Registers Lifetime Micro.Array

def period := periodQ32 dev.freq
def phc := Probe.phc dev.freq 0 0
def tables := fun _ : Nat => [15 * 2^30 + 25]
def armed := {Examples.armed with tables}
def enabled := (write dev initial CTRL 1).2
def boundary : Boundary := ⟨result enabled,armed,none,phc,{stage := .ready}⟩

theorem configured : Session dev period phc boundary := by
  have clear : Probe.Clear dev initial initial := ⟨_,.stop _,⟨rfl,rfl⟩,by decide,.stop _,rfl⟩
  have x := Session.probe (period := period) (p := phc) clear tables
    (by intro k _; simp [Probe.initial,TableOK,dev,period,tables,periodQ32])
  have a := x.linux (.acquire .clock rfl rfl rfl) rfl (by simp [canLeave,boot,mapped,Stage.level])
  have b := a.linux (.acquire .line rfl rfl rfl) rfl (by simp [canLeave,Boundary.clock,boot,Stage.level])
  have c := b.enableIRQ rfl rfl
    (Memory.Store.immediate dev initial CTRL 1 (by decide) (by decide))
  have ready := c.linux (.acquire .ready rfl rfl rfl) rfl
    (by simp [canLeave,Boundary.clock,boot,Stage.level])
  have entered := ready.linux (.enter .ptp (by
    simp [admitted,Live,Boundary.clock,boot,Client.source,Stage.level])) rfl
    (by simp [canLeave,Boundary.clock,boot,Stage.level,use])
  have op : Enable dev {cold with tables} 0 Examples.request enabled (result enabled) armed .install :=
    .success (.stop _) rfl (install enabled rfl rfl rfl rfl tables)
  have done := entered.callback (c := .ptp) Nat.zero_lt_one (.extts (by decide) op)
  have leave := done.linux (.leave .ptp Nat.zero_lt_one) rfl
    (by simp [canLeave,Boundary.clock,boot,Stage.level,use])
  have zero : (fun i : Client => if i = .ptp then 0 else if i = .ptp then 1 else 0) =
      fun _ => (0 : Nat) := by funext i; cases i <;> rfl
  simp only [Boundary.clock,boot,use,mapped,ite_true,Nat.add_sub_cancel,zero] at leave
  exact leave

def channel : Fin dev.channels := ⟨0,by decide⟩
def payload (k : Fin dev.channels) : Payload dev k := ⟨13,false,⟨0,by exact Nat.zero_lt_one⟩⟩
def low : Micro.Sync Bool := ⟨false,false⟩
def lane : Micro.Capture.State :=
  ⟨low,low,low,false,low,0,false,0,0,0,⟨0,0⟩,0,false,low,false,low,false,false,false⟩
def start : Front dev :=
  ⟨⟨boundary.hw,⟨TsSpec.Event.reset,channel,fun _ => false,fun _ => 0⟩,payload⟩,fun _ => lane⟩
def beat (hit : Bool) (edges : Micro.Edges) : Beat dev :=
  ⟨⟨fun _ => hit,payload,fun _ => ⟨false,false⟩⟩,
   ⟨STATUS,false,0,{},fun _ => false,fun _ => 0,
    {finish with calEnd := false, counts := none, idle := 0}⟩,edges⟩

def warm := beat false Micro.fast
def capture := beat true Micro.fast
def clock := beat false Micro.sys
def settled := warm.next (warm.next start)
def issued := capture.next settled
def first := clock.next issued
def second := clock.next first
def queued := clock.next second

theorem projection : boundary.hw = view settled.dev := by
  have same : (fun i : Nat => if _ : i < dev.channels then (0 : BitVec 8) else 0) =
      fun _ => 0 := by funext i; simp
  exact congrArg (fun m => {boundary.hw with missed := m}) same.symm

theorem ordered_capture : ordered settled := by
  have init := Micro.Array.configured start (by intro k; simp [start,Micro.Capture.initial,lane,low])
    (by intro k; rfl)
  exact preserves _ _ _ _ (preserves _ _ _ _ init)

def event := (payload channel).record

private theorem legal (s : Front dev) (r : Option TsSpec.Event.Event)
    (arrival : (actions s.dev (Micro.Array.request s clock.cycle)).arrival = r)
    (value : ∀ e, r = some e → e = event)
    (space : s.dev.fifo.queue.fifo.length < dev.depth) (steady : s.dev.reg.switching = false)
    (ready : s.dev.reg.ready) (pulse : s.dev.reg.pulse = {}) (idle : s.dev.reg.cal.busy = false) :
    clock.Legal s := by
  refine ⟨rfl,rfl,rfl,fun _ => ⟨fun _ => ⟨[(true,false)],r⟩,?_⟩⟩
  constructor
  · intro _ _ e eq
    change r = some e at eq
    rw [value _ eq]
    exact ⟨[],_,rfl,rfl⟩
  · exact BitVec.zero_and
  · intro e eq
    rw [arrival] at eq
    have v : dev.valid e := by rw [value _ eq]; exact ⟨channel.isLt,(payload channel).bin.isLt⟩
    exact ⟨steady,space,v,eq⟩
  · exact (congrArg Output.en pulse).symm
  · exact ready.symm
  · intro h; contradiction
  · intro; rfl
  · change s.dev.reg.pulse.phase = _ → _
    rw [pulse]; intro h; contradiction
  · intro h; contradiction
  · change s.dev.reg.cal.busy → _
    rw [idle]; intro h; contradiction
  · intro h; contradiction
  · intro h; contradiction
  · intro h; contradiction
  · intro h; contradiction

theorem clocks : Window dev channel issued queued 3 := by
  have a := legal issued none rfl (by simp) (by decide) rfl rfl rfl rfl
  have b := legal first none rfl (by simp) (by decide) rfl rfl rfl rfl
  have c := legal second (some event) rfl (by simp) (by decide) rfl rfl rfl rfl
  exact (((Window.start issued).next clock a).next clock b).next clock c

def popped := (read dev (view queued.dev) EVT).2

theorem service :
    Driver.Delivery.Pass dev armed 4 (view queued.dev) popped 1 [event] := by
  have record : Record dev (view queued.dev) popped popped popped event :=
    ⟨rfl,.stop _,.stop _,.stop _,rfl,rfl⟩
  have valid : ∀ e ∈ (view queued.dev).queue.fifo, dev.valid e := by
    change ∀ e ∈ [event], dev.valid e
    simp only [List.mem_singleton]
    intro e eq; rw [eq]; exact ⟨channel.isLt,(payload channel).bin.isLt⟩
  have empty : ∀ e ∈ popped.queue.fifo, dev.valid e := by
    change ∀ e ∈ ([] : List TsSpec.Event.Event), dev.valid e
    simp
  exact .pop record valid (.stop _) (.empty empty rfl)

/-- The enable transaction observed tick 12. Tick 13 at 100 MHz is
130 ns. The centre rounds to 3/8 tick (3.75 ns) in EVT. The signed
residual relative to 134 ns is -0.25 ns. -/
theorem edge (frac : Bool) :
    Driver.Delivery.InterruptHigh (view queued.dev) ∧
    Session dev period phc {boundary with hw := popped} ∧
    Driver.Delivery.Reported dev boundary frac (view queued.dev) 1 [event] event ∧
    Driver.Delivery.PublicReport dev boundary frac (view queued.dev) 1 [event] event ∧
    (CalPort.pop dev (view queued.dev) armed.port).1 = 0x80006000 ∧
    (observed dev armed (view queued.dev) popped popped).bind
      (notifyEvent armed.skew phc.clock frac) = some ⟨0,134,if frac then -(2^30) else 0⟩ ∧
    [event].filterMap (convert armed phc.clock frac) =
      [⟨0,134,if frac then -(2^30) else 0⟩] := by
  have live : admitted boundary.life .irq :=
    ⟨.inl (by decide),by intro eq; contradiction⟩
  have legal : capture.Legal settled := ⟨rfl,rfl,rfl,by intro edge; contradiction⟩
  obtain ⟨line,history,_,reported,_⟩ := Driver.Delivery.capture_to_notification
    configured (by decide) (by decide) projection live rfl rfl ordered_capture legal
    (k := channel) rfl ⟨rfl,rfl⟩ (by decide) clocks (by decide) (by decide) rfl (.stop _)
    service rfl frac (by unfold Driver.Delivery.InRange; decide)
  have setup : Calibrated dev boundary := ⟨0,0,configured⟩
  exact ⟨line,history,reported,reported.public_event setup,rfl,
    by cases frac <;> rfl,by cases frac <;> rfl⟩

end TsSpec.Driver.Examples.Delivery
