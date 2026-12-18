import TsSpec.Channels

/-! Concurrent hardware actions at the acceptance edge. The bus operation
sees the old state. CLEAR suppresses insertion, and new faults and pulse
notifications win over their clears. The environment for this edge is
computed without the address, write data or the post-edge state. -/
namespace TsSpec.Bus

structure Background where
  increments : Nat → BitVec 8
  unreliable : Word
  arrival : Option Event.Event
  idle : Word
  remaining : Nat → Nat
  notice : Bool
  enabled : Bool
  ready : Bool
  returning : Bool
  level : Bool
  calEnd : Bool
  counts : Option (Nat → Word)
  locked : Bool
  measured : Bool
  fault : Bool
  newLoss : Bool
  restore : Bool
  restoring : Bool
  publish : Bool
  active : BitVec 3
  failed : Bool

def Background.output (x : Background) (p : Output) : Output :=
  let armed := x.ready && !x.notice && p.phase == .armed
  let fired := p.fired || x.notice
  {p with
    en := x.ready && p.en
    fired := fired
    phase := if armed then .armed else if !x.returning then .idle else
      if fired then .returning else .cancelling
    count := if x.notice then p.count + 1 else p.count
    level := x.level
    pend := x.ready && p.en && x.enabled && (p.pend || x.notice)}

def Background.calibration (x : Background) (c : Calibration) : Calibration :=
  if x.calEnd then
    {channel := c.channel, done := x.counts.isSome, counts := x.counts.getD (fun _ => 0)}
  else c

def Background.advance (x : Background) (clear : Bool) (b : State) : State :=
  {b with
    missed := fun k => if clear then 0 else b.missed k + x.increments k
    uncertain := b.uncertain ||| x.unreliable
    queue := if clear then b.queue else Event.insert b.queue x.arrival.toList
    disabled := x.idle
    remaining := x.remaining
    pulse := x.output b.pulse
    cal := x.calibration b.cal
    locked := x.locked
    measured := x.measured
    requested := if x.restore then 0 else b.requested
    switching := x.restoring || (b.switching && !x.publish)
    active := if x.publish then x.active else b.active
    failed := if x.publish then x.failed else b.failed
    lost := b.lost || x.fault ||
      (!(x.restoring || (b.switching && !x.publish)) && x.newLoss)}

/-- Per-channel history at the sampler boundary. Each fast edge observes
the two bus enables. A record can wait across disable and bus reset.
The delay is in samples and is independent of timestamp resolution. -/
structure Source where
  masks : List (Bool × Bool) := []
  held : Option Event.Event := none

def Source.permits (s : Source) (latency : Nat) (fall : Bool) :=
  let mask := s.masks[latency-1]?.getD (false,false)
  bif fall then mask.2 else mask.1

def Source.next (s : Source) (b : State) (k : Nat) (fast retire : Bool)
    (issue : Option Event.Event) : Source :=
  let mask := (b.enable.getLsbD k, b.falling.getLsbD k)
  ⟨if fast then mask :: s.masks else s.masks,
   issue.or (if retire then none else s.held)⟩

def Source.Allowed (s : Source) (d : Device) (k latency : Nat) (fast : Bool)
    (sample issue : Option Event.Event) : Prop :=
  ∀ r, issue = some r → fast ∧ s.held = none ∧ sample = some r ∧
    r.header.channel = k ∧ d.valid r ∧ s.permits latency r.header.falling

/-- Every waiting record has a matching enable in the history.
New samples require the enable at the specified latency, even if a
different polarity was enabled more recently. -/
def Source.Sound (s : Source) : Prop :=
  ∀ r, s.held = some r → ∃ xs old, s.masks = xs ++ old ∧
    ({masks := old} : Source).permits 1 r.header.falling

theorem Source.sound_next (s : Source) (d : Device) (b : State) (k latency : Nat)
    (fast retire : Bool) (sample issue : Option Event.Event)
    (sound : s.Sound) (ok : s.Allowed d k latency fast sample issue) :
    (s.next b k fast retire issue).Sound := by
  intro r held
  have enabled : ∃ xs old, s.masks = xs ++ old ∧
      ({masks := old} : Source).permits 1 r.header.falling := by
    cases h : issue with
    | none =>
      cases retire <;> simp [next, h, Option.or] at held
      exact sound r held
    | some a =>
      simp [next, h, Option.or] at held
      subst a
      refine ⟨s.masks.take (latency-1), s.masks.drop (latency-1),
        (List.take_append_drop _ _).symm, ?_⟩
      simpa [permits, List.getElem?_drop] using (ok r h).2.2.2.2.2
  obtain ⟨xs, ys, masks, en⟩ := enabled
  cases fast
  · exact ⟨xs, ys, masks, en⟩
  · exact ⟨(b.enable.getLsbD k, b.falling.getLsbD k) :: xs, ys,
      by simp [next, masks], en⟩

/-- Constraints on autonomous activity, relative to the state *before*
the transfer. A notice can still be in flight during cancellation. -/
structure Background.Legal (x : Background) (d : Device) (b : State)
    (src : Nat → Source) : Prop where
  origin : ∀ k, k < d.channels → (src k).Sound
  idleOff : x.idle &&& (b.enable ||| b.falling ||| ~~~d.mask) = 0
  arrival : ∀ r, x.arrival = some r → b.switching = false ∧
    b.queue.fifo.length < d.depth ∧ d.valid r ∧ (src r.header.channel).held = some r
  enabled : x.enabled = b.pulse.en
  ready : x.ready = b.ready
  notice : x.notice → b.pulse.phase = .armed ∨ b.pulse.phase = .cancelling
  quiet : b.pulse.phase = .idle → x.returning = false
  armed : b.pulse.phase = .armed → x.returning
  calibration : x.calEnd → b.cal.busy
  abort : b.cal.busy → b.ready = false → x.calEnd
  counts : x.counts.isSome → x.calEnd ∧ b.ready
  publish : x.publish → b.switching
  restore : x.restore → x.restoring
  restoring : x.restoring → b.switching

/-- A matching sample consumes a divider step even when the holding
slot is busy. With both masks off the next fast edge resets the phase. -/
def Source.phase (s : Source) (b : State) (k latency : Nat) (fast : Bool)
    (sample : Option Event.Event) : Nat :=
  if !fast then b.remaining k
  else if sample.any (fun r => s.permits latency r.header.falling) then (matching b k).2.remaining k
  else if s.permits latency false || s.permits latency true then b.remaining k else 0

/-- Sample history advances even on a fast edge with no bus clock.
A grant consumes the record even when CLEAR discards the insertion. -/
structure Background.Sources (x : Background) (d : Device) (b : State)
    (latency : Nat) (fast sys : Bool) (sample : Nat → Option Event.Event)
    (src dst : Nat → Source) : Prop where
  phase : ∀ k, k < d.channels →
    x.remaining k = (src k).phase b k latency fast (sample k)
  update : ∀ k, k < d.channels → ∃ issue retire,
    (src k).Allowed d k latency fast (sample k) issue ∧
    (issue.isSome → (matching b k).1) ∧
    dst k = (src k).next b k fast retire issue ∧
    (retire → sys ∧ (x.publish ∨ ∃ r, x.arrival = some r ∧ r.header.channel = k))
  consumed : ∀ r, sys → x.arrival = some r → (dst r.header.channel).held = none

theorem State.idle_off (b : State) (d : Device) :
    b.idle d &&& (b.enable ||| b.falling) = 0 := by
  unfold State.idle
  bv_decide

end TsSpec.Bus
