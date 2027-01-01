import TsSpec.Session

namespace TsSpec.Driver
open Bus Registers

variable {d : Device} {m n : Shared} {s t : State} {q : Request} {k : Nat} {r : Decision}

theorem Enable.errors (op : Enable d m k q s t n r) (bound : k < d.channels) :
    ((r = .busy ∨ r = .waitReady ∨ r = .unsupported ∨ r = .unchanged) → n = m) ∧
    (r = .timeout → n.enabled.getLsbD k = false ∧ n.cfg.since = m.cfg.since ∧
      n.cfg.missed = m.cfg.missed) ∧
    (r = .fault ∨ r = .snapshotFault → n.bad) := by
  have small := Nat.lt_of_lt_of_le bound d.channelsOK.2
  cases op with
  | noWrite _ _ skip => simp; grind
  | _ => simp [Shared.off,Shared.fail,Config.off,small]

theorem Enable.other (op : Enable d m k q s t n r) (success : r.errno = 0)
    (j : Nat) (valid : j < 32) (other : j ≠ k) :
    n.cfg.selection j = m.cfg.selection j ∧ n.cfg.missed j = m.cfg.missed j ∧
    n.enabled.getLsbD j = m.enabled.getLsbD j := by
  cases op with
  | noWrite => exact ⟨rfl,rfl,rfl⟩
  | disable => simp [Shared.off,Config.off,Config.selection,valid] <;> omega
  | success _ _ seq =>
    rw [seq.update]
    cases up : q.up <;> cases down : q.falling <;>
      simp [Shared.select,Config.set,Config.off,Config.selection,elsewhere other,other,up,down] <;> grind
  | _ => contradiction

/-- The reservation and hardware checks precede the fast path even if
the requested masks equal the cached masks. -/
theorem Enable.authorized (op : Enable d m k q s t n r)
    (enable : q.on) (success : r.errno = 0) :
    m.ready ∧ !m.bad ∧ readStatus d s ∧ m.reserved.getLsbD k = false ∧
    ∃ b, During d s b ∧ calBusy (read d b CAL).1 k = false := by
  cases op with
  | noWrite gap test skip =>
    rcases skip with rfl|rfl|rfl|rfl|⟨rfl,_⟩ <;> try contradiction
    refine ⟨?_,?_,?_,?_,_,gap,?_⟩ <;> unfold inspect decideEnable at test <;> grind
  | success gap test _ =>
    refine ⟨?_,?_,?_,?_,_,gap,?_⟩ <;> unfold inspect decideEnable at test <;> grind
  | disable test => simp [inspect,decideEnable,enable] at test; grind
  | _ => contradiction

/-- A locked NOW snapshot converted by `conv`, or none once the clock
is invalid. gettimex64 and getcyclesx64 differ only in `conv`. -/
def readNow (conv : Int → Int) (m : Shared) (d : Device) (s h t : State) (reply : Response) :=
  if m.bad || !readStatus d t then none
  else some (conv (now d s h reply).toNat)

theorem readNow_ok {conv h reply v} (shot : Snapshot d s h t reply)
    (ok : readNow conv m d s h t reply = some v) :
    !m.bad ∧ t.resetSeen = false ∧ reply.tag = s.serial ∧ reply.elapsed < 10000 ∧
      v = conv reply.tick.toNat := by
  unfold readNow at ok
  split at ok
  · contradiction
  · rename_i good
    simp at good
    obtain ⟨tag,time,_,tick⟩ := shot.success good.2
    rw [tick] at ok
    exact ⟨by simp [good.1],(During.healthy (d := d) (.stop t) good.2).1,tag,time,(Option.some.inj ok).symm⟩

/-- An invalid clock returns an error, never a value. -/
theorem readNow_invalid {conv h reply} (invalid : m.bad ∨ readStatus d t = false) :
    readNow conv m d s h t reply = none := by
  unfold readNow
  rcases invalid with bad|bad <;> simp [bad]

def gettime (m : Shared) (p : PHC) :=
  readNow (fun tick => Timestamp.atTick p.clock tick / 2^32) m

theorem gettime_ok {h reply p ns} (shot : Snapshot d s h t reply)
    (ok : gettime m p d s h t reply = some ns) :
    !m.bad ∧ t.resetSeen = false ∧ reply.tag = s.serial ∧ reply.elapsed < 10000 ∧
      ns = Timestamp.atTick p.clock reply.tick.toNat / 2^32 :=
  readNow_ok shot ok

theorem Enable.sticky (op : Enable d m k q s t n r) : m.bad → n.bad := by
  cases op with
  | success _ _ seq => rw [seq.update]; exact id
  | _ => simp [Shared.fail,Shared.off]

theorem Begin.sticky {p result} (op : Begin d m k p s t n result) : m.bad → n.bad := by
  cases op with
  | start => split <;> exact id
  | _ => simp [Shared.fail]

theorem Call.sticky {b a c period} (op : Call d period b c a) : b.ram.bad → a.ram.bad := by
  cases op with
  | extts _ op => exact op.sticky
  | beginCal op | reject op _ => exact op.sticky
  | finish _ op => cases op <;> simp [Shared.release,Shared.fail,commit]
  | fault => exact fun _ => rfl
  | _ => exact id

variable {period : Nat} {p : PHC} {b a : Boundary}

def Boundary.failed (b : Boundary) (t : State) :=
  {b with hw := t, ram := b.ram.fail, phc := {b.phc with on := false}}

/-- A failed NOW check takes the same shutdown path for time reads,
the worker and output service. -/
theorem Session.snapshotFault {c h u reply}
    (prev : Session d period p b) (entered : 0 < b.life.users c)
    (fresh : b.ram.bad = false) (shot : Snapshot d b.hw h u reply)
    (err : readStatus d u = false) (stop : Stop d b.ram u t) :
    Session d period p (b.failed t) :=
  prev.callback entered (.fault fresh shot.frame err stop (.gap (.stop _)))

/-- Rejoin the concrete shutdown at the first failed STATUS. Subsequent
discards use the hardware state after the mask and output writes. -/
theorem Session.irqFault {count out}
    (prev : Session d period p b) (entered : 0 < b.life.users .irq)
    (fresh : b.ram.bad = false)
    (run : irqResult d b.ram.cfg b.ram.bad b.hw s count out true) :
    ∃ u, readStatus d u = false ∧ Frame d b.hw u ∧
      ∀ v t, Stop d b.ram u v → Frame d v t → Session d period p (b.failed t) := by
  rw [fresh] at run
  obtain ⟨u,pre,err⟩ := run.failure
  exact ⟨u,err,pre,fun _ _ stop tail => prev.callback entered (.fault fresh pre err stop tail)⟩

/-- Any later call preserves the latch, regardless of current hardware
health. Apply again across each subsequent callback. -/
theorem Call.afterFailure {c} (op : Call d period b c a) (bad : b.ram.bad) :
    a.ram.bad ∧
    (∀ conv s h t reply, readNow conv a.ram d s h t reply = none) ∧
    (∀ s t count out, irq d a.ram.cfg a.ram.bad s t count out → out = []) := by
  have failed := op.sticky bad
  exact ⟨failed,fun _ _ _ _ _ => readNow_invalid (.inl failed),
    fun _ _ _ _ run => irq_bad (by simp [failed]) run⟩

end TsSpec.Driver
