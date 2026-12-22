import TsSpec.Micro.Delayed
import TsSpec.Micro.Reference

namespace TsSpec.Micro.Joined

/-- One request in flight. The new value occupies a prefix of the
request/return pipeline. A controller in an active phase owns the
unacknowledged request even during reset release. -/
def linked (r : Fabric.State) (c : Reference.State) :=
  let a := c.requests.getLsbD 0
  let b := c.requests.getLsbD 1
  let v := r.request
  (b = v → a = v) ∧ (c.done = v → b = v) ∧
  (r.received.first = v → c.done = v) ∧
  (r.received.last = v → r.received.first = v) ∧
  (r.done = v → r.received.last = v) ∧ (r.seen = v → r.done = v) ∧
  (Reference.active c → b ≠ c.done)

theorem configured (r : Fabric.State) (c : Reference.State)
    (start : Fabric.initial r) (init : Reference.initial c) : linked r c := by
  simp only [linked, Fabric.initial, Reference.initial, Reference.active, Reference.hold,
    Reference.changeMux, Reference.acquire, Reference.settle] at *
  bv_decide

theorem ack (r : Fabric.State) (c : Reference.State) (ok : linked r c)
    (new : r.received.last ≠ r.done) : r.received.last = r.request := by
  unfold linked at ok
  bv_decide

/-- The two machines sample one another's pre-edge outputs. A warm
reset does not reset either toggle. -/
theorem link_step (r : Fabric.State) (c : Reference.State) (e : Edges)
    (f : Reference.Clock) (i : Fabric.Input) (j : Reference.Input)
    (req : j.request = r.request ∨ j.request = c.requests.getLsbD 0)
    (reply : i.done = c.done ∨ i.done = r.received.first) (ok : linked r c) :
    linked (Fabric.step r e i) (Reference.step c f j) := by
  simp only [linked, Fabric.step, Reference.step, Reference.active, Reference.idle,
    Reference.boot, Reference.hold, Reference.changeMux, Reference.acquire, Reference.settle,
    Fabric.busy, Sync.push] at *
  cases e.sys <;> simp only [ ite_true, Bool.false_eq_true, ite_false] <;> bv_decide


structure State where
  core : System.State
  ref : Reference.State
  left : Sampler.State
  right : Sampler.State

structure Input where
  e : Edges
  osc : Reference.Clock
  phases : Sampler.Clock
  resetN : Bool
  pll : Bool
  refs : BitVec 4
  pins : BitVec 2
  calIn : Bool
  resolved : BitVec 2
  a : System.Access
  active : Bool
  delay : Delayed.Choices
  clock : Crossing.Delay

def reference (s : State) (i : Input) : Reference.Input :=
  ⟨i.resetN, i.refs, i.pll, s.core.reg.selection,
    bif i.clock.outward then s.ref.requests.getLsbD 0 else s.core.reg.request⟩

def bus (s : State) (i : Input) : Integrated.Input :=
  let p : System.Pins :=
    { pll := i.pll
      done := bif i.clock.returning then s.core.reg.received.first else s.ref.done
      current := s.ref.mux
      failure := s.ref.failed
      lost := s.ref.lost
      present := s.ref.present.zeroExtend 7
      measured := Reference.measured s.ref
      pins := i.pins
      calIn := i.calIn
      hit := System.pair (Sampler.hit s.left) (Sampler.hit s.right)
      fall := System.pair s.left.last s.right.last
      ticks := Sampler.tick s.left ++ Sampler.tick s.right
      bins := s.left.bin ++ s.right.bin }
  ⟨p,i.a,i.resetN,i.active⟩

/-- Each strobe takes a resolved sample. Analog resolution, reference
pins and PLL behaviour remain external. The alignment clock is clk_f. -/
def step (s : State) (i : Input) : State :=
  let sample := fun c k => Sampler.step c {i.phases with align := i.e.fast}
    ⟨i.resolved.getLsbD k, s.core.reg.counter⟩
  ⟨Delayed.step s.core i.e (bus s i) i.delay, Reference.step s.ref i.osc (reference s i),
   sample s.left 0, sample s.right 1⟩

def inv (s : State) (src : Integrated.Sources) (prior : Bool) :=
  linked s.core.reg s.ref ∧ Delayed.inv s.core src prior

def update (s : State) (i : Input) (h : System.History) (src : Integrated.Sources) :=
  Delayed.advance s.core src h (bus s i) i.e i.delay

theorem linked_next (s : State) (i : Input) (ok : linked s.core.reg s.ref) :
    linked (step s i).core.reg (step s i).ref := by
  let u := Integrated.shared s.core
  let j := bus s i
  exact link_step s.core.reg s.ref i.e i.osc
    {System.wires u j.p (Integrated.command j) with resetN := i.resetN} (reference s i)
    (by cases en : i.clock.outward <;> simp [reference, en])
    (by cases en : i.clock.returning <;> simp [j, bus, System.wires, en]) ok

theorem start (s : State) (i : Input) (h : System.History)
    (init : Integrated.initial s.core) (controller : Reference.initial s.ref)
    (low : i.resetN = false) (edge : i.e.sys) :
    inv (step s i) (update s i h (fun _ => {})) i.delay.notice := by
  refine ⟨linked_next s i (configured _ _ init.1 controller), ?_⟩
  have eq : i.e = ⟨i.e.fast,true⟩ := by cases a : i.e; simp_all
  unfold step update
  rw [eq]
  exact Delayed.start _ _ _ _ _ init low

theorem preserves (s : State) (i : Input) (h : System.History)
    (src : Integrated.Sources) (prior : Bool) (ok : inv s src prior)
    (limited : i.e.sys → prior → !i.delay.notice)
    (master : s.core.snap.busy → (Integrated.command (bus s i)).read Registers.NOW_LO) :
    inv (step s i) (update s i h src) (bif i.e.sys then i.delay.notice else prior) :=
  ⟨linked_next s i ok.1, Delayed.preserved _ _ _ _ _ _ _ ok.2 limited
    ⟨ack _ _ ok.1,master⟩⟩


def sample (k : Nat) (s : Sampler.State) : Option Event.Event :=
  if Sampler.hit s then some ⟨⟨k,s.last,s.bin.toNat⟩,Sampler.tick s⟩ else none

theorem ports (s : State) (i : Input) (k : Nat) (valid : k < 2) :
    Capture.sample k (System.captureIn (Integrated.shared s.core) (bus s i).p k) =
      sample k (if k = 0 then s.left else s.right) := by
  let r := if k = 0 then s.left else s.right
  let j := System.captureIn (Integrated.shared s.core) (bus s i).p k
  have eq : j.hit = Sampler.hit r ∧ j.fall = r.last ∧ j.bin = r.bin ∧ j.tick = Sampler.tick r := by
    rcases show k = 0 ∨ k = 1 by omega with rfl | rfl <;>
      simp only [j, r, System.captureIn, bus, System.pair, ite_true, show (1 : Nat) ≠ 0 by decide, ite_false] <;> bv_decide
  change Capture.sample k j = sample k r
  simp only [Capture.sample, sample, eq.1, eq.2.1, eq.2.2.1, eq.2.2.2]

theorem decoded (s : State) (i : Input) (k : Nat) (valid : k < 2)
    (init : Sampler.State) (cnt : BitVec 64) (a x b c d f : BitVec 4)
    (history : (if k = 0 then s.left else s.right) = Sampler.pipeline init cnt a x b c d f) :
    Capture.sample k (System.captureIn (Integrated.shared s.core) (bus s i).p k) =
      if x.getLsbD 3 != a.getLsbD 3 then some (Timestamp.decode k (a.getLsbD 3) (cnt+6)
        (Sampler.quarter (bif a.getLsbD 3 then ~~~x else x))) else none := by
  rw [ports s i k valid, history, sample]
  have align := Sampler.alignment init cnt a x b c d f k
  rw [align.1, align.2]

/-- With the link established, the only bus protocol premise in
preserves is that the master holds a stalled read. -/
theorem cycle (s : State) (i : Input) (h : System.History) (src : Integrated.Sources)
    (prior : Bool) (ok : inv s src prior) (run : i.resetN) (edge : i.e.sys) :
    let j := bus s i
    let u := Integrated.shared s.core
    let b := System.view u h
    let x := System.background u j.p i.e.fast
    let t := (step s i).core
    let ref := System.transaction u h i.a
    x.Legal System.device b src ∧
    t.reg.irq = (b.irq && (!b.queue.fifo.isEmpty || (b.pulse.ie && b.pulse.pend))) ∧
    if i.active && !Snapshot.stall u.snap (System.snapIn u i.a) then
      t.reg.valid = !i.a.wr ∧ (if i.a.wr then 0 else t.reg.result) = ref.1 ∧
      System.view t (System.remember h i.a t.reg.result) = x.advance i.a.clear ref.2
    else t.reg.valid = false ∧ System.view t h = x.advance false b := by
  have link := Delayed.cycle s.core src h (bus s i) i.e.fast i.delay prior ok.2 run
  have eq : i.e = ⟨i.e.fast,true⟩ := by cases a : i.e; simp_all
  unfold step
  rw [eq]
  exact ⟨link.1,link.2.2.2⟩

end TsSpec.Micro.Joined
