import TsSpec.Delivery

/-! The sleeping START owner returns while BUSY is set. The logical
bank follows hardware completion, independently of the owner's errno. -/
namespace TsSpec.Driver.Late
open Bus Registers

variable {d : Device} {b a : Boundary} {k : Nat} {s t u : State} {m : Shared}

theorem bits (small : k < 32) :
    startWord k &&& 0x1900 = 0x100 ∧ (startWord k).getLsbD 8 ∧
    ((startWord k).extractLsb' 0 5).toNat = k :=
  (by decide : ∀ i : Fin 32, startWord i.val &&& 0x1900 = 0x100 ∧
    (startWord i.val).getLsbD 8 ∧ ((startWord i.val).extractLsb' 0 5).toNat = i.val) ⟨k,small⟩

/-- BUSY at the final poll and a clean STATUS exclude a refused START.
Recover the device state at acceptance of the posted write. -/
theorem acceptance (start : Begin d b.ram k false b.hw s m .pending)
    (waited : During d s t) (busy : t.cal.busy) (clean : t.resetSeen = false) :
    t.cal.channel = k ∧ ∃ origin, origin.canStart d k ∧
      During d b.hw origin ∧ During d (write d origin CAL (startWord k)).2 t := by
  have bound := (start.owner.1 rfl).2.2.1
  obtain ⟨_,bit,which⟩ := bits (Nat.lt_of_lt_of_le bound d.channelsOK.2)
  generalize result : CalResult.pending = r at start
  cases start with
  | reject _ _ skip => grind
  | fault | timeout => contradiction
  | start g test poll post =>
    obtain ⟨origin,before,after⟩ := post.split (by decide) (by decide)
    have later := after.join waited
    have go : origin.canStart d k := by
      apply Classical.byContradiction; intro no
      rw [start_guard,which,ite_eq_right (by simp [no])] at later
      have free := (eligible.free test).2.2.2
      rw [(cal_flags ..).1] at free
      have eq := ((poll.result.1.join before).join later).stable.frozen clean free
      rw [eq,free] at busy
      contradiction
    refine ⟨?_,origin,go,(g.join poll.result.1).join before,later⟩
    rw [later.stable.channel clean,start_guard,which,bit,go]
    rfl

/-- The acceptance state remains available to the hardware specification
after the continuation and the reservation have both disappeared. -/
structure Returned (d : Device) (origin : State) (k : Nat) (b : Boundary) : Prop where
  session : Calibrated d b
  accepted : origin.canStart d k
  inFlight : During d (write d origin CAL (startWord k)).2 b.hw
  released : b.job = none
  busy : b.hw.cal.busy
  channel : b.hw.cal.channel = k
  clean : b.hw.resetSeen = false

def returned (b : Boundary) (t : State) (m : Shared) :=
  {b with hw := t, ram := m.release, job := none}

theorem timeout (history : Calibrated d b) (entered : 0 < b.life.users .bins)
    (start : Begin d b.ram k false b.hw s m .pending)
    (sleep : During d s t) (busy : t.cal.busy) (resume : During d t u)
    (still : u.cal.busy) (ready : m.ready) (fresh : !m.bad) (ok : readStatus d u) :
    pollCal t d k (periodQ32 d.freq) true = .finish .timeout none ∧
    EndCal d m k false u .timeout none u m.release .timeout ∧
    m.release.reserved = 0 ∧ m.release.tables = b.ram.tables ∧
    ∃ origin, During d b.hw origin ∧ Returned d origin k (returned b u m) := by
  have expired : pollCal t d k (periodQ32 d.freq) true = .finish .timeout none := by
    simp only [pollCal,(cal_flags ..).1,busy,ite_true]
  have last : EndCal d m k false u .timeout none u m.release .timeout := by
    rw [← commit_none m k]
    exact .checked ready fresh ok
  have clean := (During.healthy (d := d) (.stop _) ok).1
  obtain ⟨ch,origin,go,path,after⟩ := acceptance start (sleep.join resume) still clean
  refine ⟨expired,last,rfl,start.tables,origin,path,⟨?_,go,after,rfl,still,ch,clean⟩⟩
  obtain ⟨tick,ns,h⟩ := history
  have wait := (h.callback entered (.beginCal start)).outside (.gap sleep)
  have poll := wait.outside (.poll true)
  dsimp only at poll
  rw [expired] at poll
  exact ⟨tick,ns,(poll.outside (.gap resume)).callback entered
    (.finish (k := k) (r := .timeout) (cs := none) rfl last)⟩

theorem Returned.wait (x : Returned d s k b) (gap : During d b.hw t)
    (busy : t.cal.busy) (clean : t.resetSeen = false) : Returned d s k {b with hw := t} := by
  obtain ⟨tick,ns,h⟩ := x.session
  exact ⟨⟨tick,ns,h.outside (.gap gap)⟩,x.accepted,x.inFlight.join gap,x.released,busy,
    (gap.stable.channel clean).trans x.channel,clean⟩

theorem Returned.blocked (x : Returned d s k b) :
    b.ram.reserved = 0 ∧ b.ram.enabled.getLsbD k = false ∧
    calBusy (read d b.hw CAL).1 k ∧
    (∀ w, (write d b.hw CAL w).2 = b.hw) ∧
    (∀ q : Request, q.on → (q.falling → d.falling) → b.ram.ready → !b.ram.bad →
      readStatus d b.hw → Enable d b.ram k q b.hw b.hw b.ram .busy) := by
  obtain ⟨_,_,run⟩ := x.session
  have h := run.invariant.history
  have pos := (period_bounds d).1
  have guard : calBusy (read d b.hw CAL).1 k := by
    simp only [calBusy,(cal_flags ..).1,(cal_flags ..).2.2,x.busy,x.channel,beq_self_eq_true]
    rfl
  have readBusy := (cal_flags d b.hw).1.trans x.busy
  refine ⟨(h.boundary pos x.clean).2.2.mpr x.released,?_,guard,
    fun w => busy_start d b.hw w readBusy,?_⟩
  · rw [show b.ram.enabled = _ from (h.safe pos).1.1,BitVec.getLsbD_or]
    apply Bool.eq_false_iff.mpr; intro on
    have allowed := ((h.boundary pos x.clean).2.1 k on).2
    simp [State.allowed,x.busy,x.channel,BitVec.getLsbD_shiftLeft] at allowed
  · intro q on supported live good ok
    refine .noWrite (.stop _) ?_ (by simp)
    unfold inspect decideEnable
    grind

/-- The hardware outcome is computed from the measurement at the final
edge and the availability of the clock. A failed measurement can have
no histogram. The driver never issues another START to learn this. -/
def choice (d : Device) (k : Nat) (hist : Option (List Nat)) (live : Bool) :=
  if live then hist.bind fun h =>
    if h.sum < 524288 then
      (Setup.binCenters (periodQ32 d.freq) h).filter
        (CalPort.valid (d.bins k) (periodQ32 d.freq))
    else none
  else none

variable {hist : Option (List Nat)} {live : Bool}

theorem command (go : s.canStart d k) (port : CalPort.State)
    (hist : Option (List Nat)) (live : Bool) :
    let r := CalPort.execute d s port (startWord k) hist live
    let pick := choice d k hist live
    r.1.cal.busy = false ∧ r.1.cal.channel = k ∧ r.1.cal.done = pick.isSome ∧
    r.2.active = (fun j => if j = k then pick.getD (port.active k) else port.active j) ∧
    r.2.skew = port.skew := by
  simp only [State.canStart,Bool.and_eq_true,Bool.not_eq_true'] at go
  obtain ⟨⟨⟨ready,free⟩,cap⟩,idle⟩ := go
  have bound := (Bool.and_eq_true_iff.mp cap).1
  obtain ⟨op,bit,which⟩ := bits (Nat.lt_of_lt_of_le (of_decide_eq_true bound) d.channelsOK.2)
  simp only [CalPort.execute,op,which,cap,ready,free,idle,CalPort.candidate,bit,ite_true]
  have same : (fun j => if j = k then port.active k else port.active j) = port.active := by
    funext j; split <;> simp_all
  cases hist with
  | none => simp [choice,CalPort.finish,CalPort.stage,CHSEL,same]
  | some h =>
    by_cases small : h.sum < 524288
    · cases row : Setup.binCenters (periodQ32 d.freq) h with
      | none => simp [choice,small,row,CalPort.finish,CalPort.stage,CHSEL,same]
      | some xs =>
        cases live <;> cases ok : CalPort.valid (d.bins k) (periodQ32 d.freq) xs <;>
          simp [choice,small,row,ok,CalPort.finish,CalPort.stage,CHSEL,Option.filter,same]
    · simp [choice,small,CalPort.finish,CalPort.stage,CHSEL,same]

/-- Correlate the background CAL transition with the command's DONE
and frozen histogram. On failure the count registers are immaterial.
There is no premise on the banks after completion. -/
structure Completion (d : Device) (s : State) (k : Nat) (b : Boundary)
    (t : State) (hist : Option (List Nat)) (live : Bool) : Prop extends Returned d s k b where
  gap : During d b.hw t
  reset : t.resetSeen = false
  idle : t.cal.busy = false
  done : t.cal.done = (CalPort.execute d s b.ram.port (startWord k) hist live).1.cal.done
  frozen : t.cal.done → hist = some (histogram t.cal (d.bins k))

def settled (d : Device) (s : State) (k : Nat) (b : Boundary)
    (t : State) (hist : Option (List Nat)) (live : Bool) :=
  let r := CalPort.execute d s b.ram.port (startWord k) hist live
  {b with hw := t, ram := {b.ram with tables := r.2.active}}

theorem Completion.result (x : Completion d s k b t hist live) :
    let a := settled d s k b t hist live
    let pick := choice d k hist live
    Calibrated d a ∧ a.job = none ∧ a.ram.reserved = 0 ∧ a.ram.skew = b.ram.skew ∧
    calBusy (read d a.hw CAL).1 k = false ∧
    (∀ j, j ≠ k → a.ram.tables j = b.ram.tables j) ∧
    (t.cal.done = false → a.ram.tables = b.ram.tables) ∧
    (t.cal.done → pick = some (a.ram.tables k) ∧
      Setup.binCenters (periodQ32 d.freq) (histogram t.cal (d.bins k)) = some (a.ram.tables k)) := by
  obtain ⟨_,_,done,rows,_⟩ := command x.accepted b.ram.port hist live
  have outcome := x.done.trans done
  obtain ⟨released,off,_⟩ := x.toReturned.blocked
  obtain ⟨tick,ns,run⟩ := x.session
  have bound := x.accepted
  simp only [State.canStart,Device.canCal,Bool.and_eq_true,decide_eq_true_eq] at bound
  have same : (fun j => if j = k then b.ram.port.active k else b.ram.port.active j) =
      b.ram.tables := by funext j; split <;> simp_all [Shared.port]
  have picked (xs : List Nat) (yes : t.cal.done) (eq : choice d k hist live = some xs) :
      (histogram t.cal (d.bins k)).sum < 524288 ∧
      Setup.binCenters (periodQ32 d.freq) (histogram t.cal (d.bins k)) = some xs := by
    rw [x.frozen yes] at eq
    simp [choice,Option.filter_eq_some_iff] at eq
    exact ⟨eq.2.1,eq.2.2.1⟩
  dsimp only [settled]
  rw [rows]
  refine ⟨⟨tick,ns,?_⟩,x.released,released,rfl,?_,fun j ne => by simp [ne,Shared.port],?_,?_⟩
  · cases eq : choice d k hist live with
    | none =>
      simp only [Option.getD_none,same]
      exact run.outside (.gap x.gap)
    | some xs =>
      have yes : t.cal.done := by rw [outcome,eq]; rfl
      obtain ⟨small,line⟩ := picked xs yes eq
      exact run.publish x.released (period_bounds d).1
        ⟨x.gap,x.reset,x.busy,x.channel,bound.1.2.1,by simp [released,off],x.idle,yes,small,line⟩
  · simp only [calBusy,(cal_flags ..).1,x.idle,Bool.false_and]
  · intro no
    cases eq : choice d k hist live with
    | none => exact same
    | some xs => rw [no,eq] at outcome; contradiction
  · intro yes
    cases eq : choice d k hist live with
    | none => rw [eq,yes] at outcome; contradiction
    | some xs => simpa using (picked xs yes eq).2

/-- The two indexed words of calibration_show while cal_lock excludes a
new command. Its initial BUSY check applies to every channel. -/
def showCenter (d : Device) (b : Boundary) (j i : Nat) : Option (BitVec 64) :=
  if (read d b.hw CAL).1.getLsbD 9 then none else
  let word := CalPort.read b.ram.port d j i
  some (word CAL_HI ++ word CAL_LO)

theorem Completion.readback (x : Completion d s k b t hist live)
    (j i : Nat) (bound : j < d.channels) (bin : i < d.bins j) :
    let a := settled d s k b t hist live
    let row := if j = k then (choice d k hist live).getD (b.ram.tables k) else b.ram.tables j
    showCenter d b j i = none ∧ ∃ w, showCenter d a j i = some w ∧ row[i]? = some w.toNat := by
  let a := settled d s k b t hist live
  obtain ⟨_,_,h⟩ := x.result.1
  obtain ⟨pos,fits⟩ := period_bounds d
  obtain ⟨len,_,range⟩ := h.tables pos j bound
  change (a.ram.tables j).length = _ at len
  rw [← len] at bin
  let v := (a.ram.tables j)[i]
  have small : v < 2^64 := Nat.lt_of_lt_of_le (range v (List.getElem_mem _)) fits
  have join (w : BitVec 64) : w.extractLsb' 32 32 ++ w.extractLsb' 0 32 = w := by bv_decide
  refine ⟨by simp only [showCenter,(cal_flags ..).1,x.busy,ite_true],BitVec.ofNat 64 v,?_,?_⟩
  · change showCenter d a j i = _
    have idle : a.hw.cal.busy = false := x.idle
    simp only [showCenter,(cal_flags ..).1,idle,CalPort.read,CAL_HI,CAL_LO,
      Nat.not_le.mpr bound,ite_false,Bool.false_eq_true,Shared.port,List.getElem?_eq_getElem bin,
      Option.getD_some,join]
    rfl
  · have rows := (command x.accepted b.ram.port hist live).2.2.2.1
    change a.ram.tables = _ at rows
    have val : (BitVec.ofNat 64 v).toNat = v := Nat.mod_eq_of_lt small
    rw [val]
    exact (congrArg (fun table => (table j)[i]?) rows).symm.trans
      (List.getElem?_eq_getElem bin)

/-- Any retry projects to the same banks. In particular an enable cannot
revive the former row. A subsequent drain uses the new session. -/
theorem Completion.retry (x : Completion d s k b t hist live)
    {q : Request} {n : Shared} {r : Decision}
    (entered : 0 < b.life.users .ptp)
    (op : Enable d (settled d s k b t hist live).ram k q t u n r) :
    let a := {b with hw := u, ram := n}
    Calibrated d a ∧ n.tables k = (choice d k hist live).getD (b.ram.tables k) ∧
    (∀ xs, choice d k hist live = some xs → xs ≠ b.ram.tables k → n.tables k ≠ b.ram.tables k) ∧
    (∀ (frac : Bool) start count out e,
      Delivery.Reported d a frac start count out e →
      Delivery.PublicReport d a frac start count out e) := by
  have bound := x.accepted
  simp only [State.canStart,Device.canCal,Bool.and_eq_true,decide_eq_true_eq] at bound
  have after : Calibrated d {b with hw := u, ram := n} := by
    obtain ⟨tick,ns,h⟩ := x.result.1
    exact ⟨tick,ns,h.callback entered (.extts bound.1.2.1 op)⟩
  have row : n.tables k = (choice d k hist live).getD (b.ram.tables k) := by
    rw [op.tables]
    simp only [settled,(command x.accepted b.ram.port hist live).2.2.2.1,ite_true]
    rfl
  exact ⟨after,row,fun xs e ne => by rw [row,e]; exact ne,
    fun _ _ _ _ _ sent => sent.public_event after⟩

end TsSpec.Driver.Late
