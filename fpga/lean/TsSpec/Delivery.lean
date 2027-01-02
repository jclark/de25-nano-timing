import TsSpec.PublicEvent
import TsSpec.Micro.Fabric
import TsSpec.Micro.Delivery

/-! Forward delivery. The older drain relation admits a discarded
conversion. Here conversion is performed on the selected records
and the FIFO position determines the position in the report stream. -/
namespace TsSpec.Driver.Delivery
open Bus Registers

variable {d : Device} {s t : State} {m : Shared} {fuel count : Nat}
  {out : List Event.Event}

theorem arrivals (g : During d s t) (clean : t.resetSeen = false) :
    ∃ tail, t.queue.fifo = s.queue.fifo ++ tail := by
  induction g with
  | stop => exact ⟨[],by simp⟩
  | reset sticky rest _ => have err := rest.frame.1 sticky; grind
  | next x _ _ _ ih =>
    obtain ⟨tail,eq⟩ := ih clean
    exact ⟨x.arrival.toList ++ tail,by rw [eq]; simp [Background.advance,Event.insert]⟩

/-- A healthy service pass. A pop consists of EVT, both timestamp
words and STATUS. A failed STATUS ends the guarantee of delivery. -/
inductive Pass (d : Device) (m : Shared) :
    Nat → State → State → Nat → List Event.Event → Prop where
  | limit {s : State} : Pass d m 0 s s 0 []
  | empty {n} {s : State} (valid : ∀ e ∈ s.queue.fifo, d.valid e) (none : unpack (read d s EVT).1 = none) :
      Pass d m (n+1) s (read d s EVT).2 0 []
  | pop {n r l h u v} {s t : State} {count : Nat} {out : List Event.Event}
      (record : Record d s l h u r)
      (valid : ∀ e ∈ s.queue.fifo, d.valid e)
      (gap : During d (read d u STATUS).2 v)
      (rest : Pass d m n v t count out) :
      Pass d m (n+1) s t (count+1) (if report d m.cfg m.bad r then r :: out else out)

theorem Pass.drain (pass : Pass d m fuel s t count out) :
    Drain d m.cfg fuel m.bad s t count out m.bad := by
  induction pass with
  | limit => exact .limit
  | empty _ e => exact .empty e
  | pop rec v gap _ ih => simpa using Drain.pop true rec v gap ih

theorem Pass.clean (pass : Pass d m fuel s t count out) (endOK : t.resetSeen = false) :
    s.resetSeen = false := by
  cases pass with
  | limit | empty => exact endOK
  | pop rec =>
    have reads := rec.low.join (rec.high.join rec.status)
    exact (reads.healthy rec.good).1

theorem remaining {l h u v : State} {r : Event.Event} (rec : Record d s l h u r)
    (gap : During d (read d u STATUS).2 v) (clean : v.resetSeen = false)
    {xs : List Event.Event} (queue : s.queue.fifo = r :: xs) :
    ∃ tail, v.queue.fifo = xs ++ tail := by
  have path := ((rec.low.join (t := l) rec.high).join (t := h) rec.status).join (t := u) gap
  obtain ⟨tail,eq⟩ := arrivals path clean
  have old : (read d s EVT).2.queue.fifo = xs := by
    change (Event.evt s.queue).2.fifo = _
    simp [Event.evt,queue]
  exact ⟨tail,by rw [eq,old]⟩

/-- Actual reads preceding a given pop in the drain, including records
discarded by selection and conversion. The last gap ends at EVT. -/
inductive Before (d : Device) : State → List Event.Event → State → Prop where
  | first (s : State) : Before d s [] s
  | next {s l h u v p : State} {r prior}
      (rec : Record d s l h u r) (gap : During d (read d u STATUS).2 v)
      (rest : Before d v prior p) : Before d s (r :: prior) p

def Popped (d : Device) (s : State) (prior : List Event.Event) (e : Event.Event) :=
  ∃ p l h u, Before d s prior p ∧ Record d p l h u e ∧ ∀ r ∈ p.queue.fifo, d.valid r

/-- Position is tracked even when two distinct arrivals have equal
timestamps. Report filtering only removes older entries. -/
theorem Pass.prefix (pass : Pass d m fuel s t count out) (clean : t.resetSeen = false)
    (prior : List Event.Event) (e : Event.Event) (after : List Event.Event)
    (queue : s.queue.fifo = prior ++ e :: after) (room : prior.length < fuel)
    (selected : report d m.cfg m.bad e) :
    prior.length < count ∧ Popped d s prior e ∧
    ∃ tail, out = prior.filter (report d m.cfg m.bad) ++ e :: tail := by
  induction pass generalizing prior after with
  | limit => omega
  | @empty n a valid none =>
    change unpack (pack (Event.evt a.queue).1) = _ at none
    obtain ⟨first,rest,head⟩ : ∃ first rest, a.queue.fifo = first :: rest := by
      cases prior <;> simp at queue <;> exact ⟨_,_,queue⟩
    have v := valid first (by simp [head])
    simp only [Event.evt,head] at none
    rw [Registers.header _ (Nat.lt_of_lt_of_le v.1 d.channelsOK.2)
      (Nat.lt_trans v.2 (Nat.lt_succ_of_le (d.binsOK _ v.1).2))] at none
    contradiction
  | @pop n r l h u v a b c out rec good gap rest ih =>
    obtain ⟨xs,head,_⟩ := rec.head good
    rw [head] at queue
    cases prior with
    | nil =>
      simp at queue
      obtain ⟨rfl,_⟩ := queue
      exact ⟨by simp,⟨a,l,h,u,.first _,rec,good⟩,out,by simp [selected]⟩
    | cons x more =>
      simp at queue room
      obtain ⟨rfl,rfl⟩ := queue
      obtain ⟨later,next⟩ := remaining rec gap (rest.clean clean) head
      obtain ⟨lt,⟨p,lo,hi,st,before,read,valid⟩,ys,eq⟩ := ih clean more (after ++ later)
        (by rw [next]; simp) room
      exact ⟨by simp [lt],⟨p,lo,hi,st,.next rec gap before,read,valid⟩,
        ys,by rw [eq]; split <;> simp_all⟩

/-- Include Linux entry and return around this actual drain. -/
theorem service {period : Nat} {phc : PHC} {b : Boundary}
    (history : Session d period phc b) (live : Lifetime.admitted b.life .irq)
    (path : During d b.hw s) (run : irqResult d b.ram.cfg b.ram.bad s t count out b.ram.bad) :
    Session d period phc {b with hw := t} := by
  let a := {b with hw := s}
  have atIRQ : Session d period phc a := history.outside (.gap path)
  let busy := Lifetime.use a.life .irq (a.life.users .irq + 1)
  have entered : Session d period phc (a.clock busy) := by
    apply atIRQ.linux (.enter .irq live) rfl
    exact ⟨atIRQ.invariant.sleeping,by intro eq; change _ ≤ a.life.stage.level; rw [eq]; exact Nat.le_refl _⟩
  have active : 0 < busy.users .irq := by simp [busy,Lifetime.use]
  have serviced : Session d period phc {(a.clock busy) with hw := t} :=
    entered.callback active (.drain run)
  have left : Lifetime.Event busy a.life := by
    have eq : Lifetime.use busy .irq (busy.users .irq - 1) = a.life := by
      have users : (Lifetime.use busy .irq (busy.users .irq - 1)).users = a.life.users := by
        funext i
        cases i <;> simp [busy,Lifetime.use]
      exact congrArg (fun us => {a.life with users := us}) users
    exact eq ▸ Lifetime.Event.leave .irq active
  have done := serviced.linux left rfl
    ⟨atIRQ.invariant.sleeping,by intro eq; change a.life.stage = _ at eq; rw [eq]; exact Nat.le_refl _⟩
  change Session _ _ _ {b with hw := t, ram := {b.ram with ready := Lifetime.ready b.life}} at done
  rw [← history.invariant.gate] at done
  exact done

open Micro.Array

variable {a z : Front d} {x : Beat d} {k : Fin d.channels}

/-- The mask synchronizers reflect the current enable generation. -/
def Settled (a : Front d) (k : Fin d.channels) :=
  (a.lanes k).rising.last = (view a.dev).enable.getLsbD k ∧
  (a.lanes k).falling.last = (d.falling && (view a.dev).falling.getLsbD k)

theorem selected (agree : Agree d (view a.dev) m.cfg) (good : m.bad = false)
    (settled : Settled a k) (hit : accepted a x.sample x.edges k)
    (fresh : (m.cfg.since k).toNat ≤ (x.sample.value k).tick.toNat) :
    report d m.cfg m.bad (x.sample.value k).record := by
  have matchBit := (Bool.and_eq_true_iff.mp
    (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp hit).1).2).1
  change Micro.Capture.matching _ _ = true at matchBit
  have dir := (Bool.and_eq_true_iff.mp matchBit).2
  change (bif (x.sample.value k).fall then (a.lanes k).falling.last else
    (a.lanes k).rising.last) = true at dir
  rw [settled.1, settled.2,(agree k).1] at dir
  simp [report,good,Payload.record,Accounting.deliver,Accounting.selected,Config.selection,fresh]
  change (if (x.sample.value k).fall then m.cfg.fall.getLsbD k else m.cfg.rise.getLsbD k) = true
  by_cases pol : (x.sample.value k).fall = true
  · rw [ite_eq_left pol]
    simp [pol] at dir
    exact ((agree k).2 dir.1).symm.trans dir.2
  · rw [ite_eq_right pol]
    simpa [Bool.eq_false_iff.mpr pol] using dir

def notice (b : Boundary) (frac : Bool) (e : Event.Event) : Notification :=
  let q := Timestamp.time b.phc.clock (centers b.ram) e (b.ram.skew e.header.channel)
  ⟨e.header.channel,Timestamp.whole q,if frac then Timestamp.fraction q else 0⟩

def InRange (b : Boundary) (e : Event.Event) :=
  let q := Timestamp.time b.phc.clock (centers b.ram) e (b.ram.skew e.header.channel)
  0 ≤ q ∧ Timestamp.whole q ≤ 2^63 - 1

theorem converted {b : Boundary} {e : Event.Event} (frac : Bool) (ok : InRange b e) :
    convert b.ram b.phc.clock frac e = some (notice b frac e) := by
  unfold convert notify
  dsimp only
  split
  · rename_i reject
    simp at reject
    obtain ⟨lo,hi⟩ := ok
    exact (reject.elim (Int.not_lt.mpr lo) (Int.not_lt.mpr hi)).elim
  · rfl

/-- Drive the register block's IRQ inputs from the array. Pending
output, other pins and a coincident fast edge are unrestricted. -/
def InterruptHigh (s : Bus.State) :=
  ∀ (r : Micro.Fabric.State) (i : Micro.Fabric.Input) (fast : Bool),
    r.irqEnable = s.irq → i.resetN → i.empty = s.queue.fifo.isEmpty →
    (Micro.Fabric.step r ⟨fast,true⟩ i).irq = true

theorem interruptHigh {e : Event.Event} (queued : Queued z e) (on : (view z.dev).irq) :
    InterruptHigh (view z.dev) := by
  obtain ⟨prior,after,eq,_⟩ := queued
  intro r i fast enable run empty
  have nonempty : i.empty = false := by
    rw [empty]
    change z.dev.fifo.queue.fifo.isEmpty = false
    rw [eq]; cases prior <;> rfl
  change (i.resetN && r.irqEnable && (!i.empty || i.pend)) = true
  simp [enable,on,run,nonempty]

/-- Position in both streams. The same older FIFO entries go through
the driver's selection and time conversion before this notification. -/
def Reported (d : Device) (b : Boundary) (frac : Bool) (s : Bus.State)
    (count : Nat) (out : List Event.Event) (e : Event.Event) :=
  let send := convert b.ram b.phc.clock frac
  ∃ prior later tail, s.queue.fifo = prior ++ e :: later ∧ prior.length < count ∧
    report d b.ram.cfg b.ram.bad e ∧ send e = some (notice b frac e) ∧
    (∃ start, During d (read d s STATUS).2 start ∧ Popped d start prior e) ∧
    out.filterMap send = ((prior.filter (report d b.ram.cfg b.ram.bad)).filterMap send) ++
      notice b frac e :: tail

/-- The same FIFO position in the public read sequence and the stream
of notifications. Selection and conversion use only the decoded data. -/
def PublicReport (d : Device) (b : Boundary) (frac : Bool) (s : State)
    (count : Nat) (out : List Event.Event) (e : Event.Event) :=
  let send := convert b.ram b.phc.clock frac
  let period := periodQ32 d.freq
  ∃ prior later tail start p l h u edge, ∃ center : Nat,
    s.queue.fifo = prior ++ e :: later ∧ prior.length < count ∧
    During d (read d s STATUS).2 start ∧ Before d start prior p ∧ Record d p l h u e ∧
    (CalPort.pop d p b.ram.port).2.queue.latch = e.tick ∧
    observed d b.ram p l h = some edge ∧
    edge = CalPort.event b.ram.port period e ∧
    centers b.ram e.header.channel e.header.bin = center ∧ center < period ∧
    edge.phase = BitVec.ofNat 16 (Timestamp.encode period center) ∧
    report d b.ram.cfg b.ram.bad ⟨⟨edge.channel,edge.falling,edge.phase.toNat⟩,edge.tick⟩ ∧
    notifyEvent b.ram.skew b.phc.clock frac edge = some (notice b frac e) ∧
    out.filterMap send = ((prior.filter (report d b.ram.cfg b.ram.bad)).filterMap send) ++
      notice b frac e :: tail

theorem Reported.public_event {b : Boundary} {frac : Bool} {e : Event.Event}
    (sent : Reported d b frac s count out e) (history : Calibrated d b) :
    PublicReport d b frac s count out e := by
  obtain ⟨prior,later,tail,queue,lt,selected,converted,
    ⟨start,gap,p,l,h,u,before,rec,valid⟩,reports⟩ := sent
  obtain ⟨_,latch,word⟩ := rec.observed valid b.ram
  have sent := (rec.convert valid history frac).trans converted
  rw [word,Option.bind_some] at sent
  obtain ⟨_,_,session⟩ := history
  obtain ⟨xs,head,_⟩ := rec.head valid
  obtain ⟨pos,fits⟩ := period_bounds d
  obtain ⟨ch,center,idx,phase,bound,lookup,_⟩ :=
    (session.tables pos).read e (valid e (by simp [head])) fits
  rw [idx] at lookup
  exact ⟨prior,later,tail,start,p,l,h,u,_,center,queue,lt,gap,before,rec,latch,word,rfl,
    lookup,bound,phase,selected,sent,reports⟩

/-- From a fast-clock capture to the PTP notification, including the
calibration load, IRQ entry, MMIO drain, and return. Linux must schedule
the service pass. Neither a grant nor a successful report is assumed. -/
theorem capture_to_notification {period n : Nat} {phc : PHC} {b : Boundary}
    (history : Session d period phc b) (pos : 0 < period) (fits : period ≤ 2^64)
    (initial : b.hw = view a.dev) (live : Lifetime.admitted b.life .irq)
    (good : b.ram.bad = false) (on : b.hw.irq)
    (ord : ordered a) (legal : x.Legal a) (hit : accepted a x.sample x.edges k)
    (settled : Settled a k)
    (fresh : (b.ram.cfg.since k).toNat ≤ (x.sample.value k).tick.toNat)
    (window : Window d k (x.next a) z n) (enough : d.channels + 2 ≤ n)
    (size : d.depth ≤ 128) (entry : readStatus d (view z.dev))
    (gap : During d (read d (view z.dev) STATUS).2 s)
    (pass : Pass d b.ram (drainLimit d.depth) s t count out) (clean : t.resetSeen = false)
    (frac : Bool) (range : InRange b (x.sample.value k).record) :
    InterruptHigh (view z.dev) ∧ Session d period phc {b with hw := t} ∧
    count ≤ 128 ∧ Reported d b frac (view z.dev) count out (x.sample.value k).record ∧
    ∃ ch : Fin 32, ∃ center : Nat, ch.val = k.val ∧
      (CalPort.event b.ram.port period (x.sample.value k).record).phase =
        BitVec.ofNat 16 (Timestamp.encode period center) ∧
      center < period ∧ centers b.ram ch.val (x.sample.value k).bin = center ∧
      (BitVec.ofNat 64 center).toNat = center := by
  obtain ⟨path,queued⟩ := deliver legal ord hit window enough
  have atIRQ := (During.healthy (d := d) (.stop _) entry).1
  have enabled : (view z.dev).irq := by rw [(path.quiet atIRQ).1,← initial]; exact on
  have ok : b.hw.resetSeen = false := by rw [initial]; exact (path.healthy entry).1
  have agree := ((history.safe pos).1 ok).1
  rw [initial] at agree
  have reportable := selected agree good settled hit fresh
  have run : irqResult d b.ram.cfg b.ram.bad (view z.dev) t count out b.ram.bad :=
    ⟨s,gap,by simpa [entry] using pass.drain⟩
  refine ⟨interruptHigh queued enabled,service history live (initial.symm ▸ path) run,
    (irq_bound ⟨_,run⟩).2,?_,(history.tables pos).read (x.sample.value k).record
      ⟨k.isLt,(x.sample.value k).bin.isLt⟩ fits⟩
  obtain ⟨prior,later,eq,lt⟩ := queued
  obtain ⟨more,append⟩ := arrivals gap (pass.clean clean)
  change s.queue.fifo = z.dev.fifo.queue.fifo ++ more at append
  rw [eq,List.append_assoc,List.cons_append] at append
  obtain ⟨popped,reads,tail,reports⟩ := pass.prefix clean prior _ _ append
    (by unfold drainLimit; omega) reportable
  refine ⟨prior,later,tail.filterMap (convert b.ram b.phc.clock frac),eq,popped,
    reportable,converted frac range,⟨s,gap,reads⟩,?_⟩
  simp only [reports,List.filterMap_append,List.filterMap_cons,converted frac range]

/-- A service witness for every valid queue, including empty and over
budget queues. Here the device is quiet between reads. -/
theorem Pass.quiet (d : Device) (m : Shared) (fuel : Nat) (s : Bus.State)
    (valid : ∀ e ∈ s.queue.fifo, d.valid e) (ok : readStatus d s) :
    ∃ t count out, Pass d m fuel s t count out ∧ t.resetSeen = false := by
  have clean := (During.healthy (d := d) (.stop s) ok).1
  induction fuel generalizing s with
  | zero => exact ⟨s,0,[],.limit,clean⟩
  | succ n ih =>
    cases queue : s.queue.fifo with
    | nil =>
      refine ⟨_,_,_,.empty valid ?_,clean⟩
      change unpack (pack (Event.evt s.queue).1) = none
      simp [Event.evt,queue,unpack,pack]
    | cons e xs =>
      let u := (read d s EVT).2
      have v := valid e (by simp [queue])
      have rest : u.queue.fifo = xs := by
        change (Event.evt s.queue).2.fifo = xs
        simp [Event.evt,queue]
      have good : readStatus d u := by
        change Protocol.healthy u.status = true
        change Protocol.healthy s.status = true at ok
        rw [Protocol.status_ok] at ok ⊢
        exact ok
      have reads : Record d s u u u e := by
        refine ⟨?_,.stop _,.stop _,.stop _,good,?_⟩
        · change unpack (pack (Event.evt s.queue).1) = _
          simp only [Event.evt,queue]
          exact Registers.header _ (Nat.lt_of_lt_of_le v.1 d.channelsOK.2)
            (Nat.lt_trans v.2 (Nat.lt_succ_of_le (d.binsOK _ v.1).2))
        · have latch : u.queue.latch = e.tick := by
            change (Event.evt s.queue).2.latch = _
            simp [Event.evt,queue]
          change e.tick = u.queue.latch.extractLsb' 32 32 ++ u.queue.latch.extractLsb' 0 32
          rw [latch]; bv_decide
      have tail : ∀ r ∈ u.queue.fifo, d.valid r := by
        rw [rest]
        intro r mem
        exact valid r (by simp [queue,mem])
      obtain ⟨t,j,ys,pass,endOK⟩ := ih u tail good clean
      exact ⟨t,j+1,_,.pop reads valid (.stop _) pass,endOK⟩

/-- Each autonomous append is checked against this device's dimensions. -/
theorem fifo_valid (g : During d s t) (clean : t.resetSeen = false)
    (valid : ∀ e ∈ s.queue.fifo, d.valid e) :
    ∀ e ∈ t.queue.fifo, d.valid e := by
  induction g with
  | stop => exact valid
  | reset sticky rest _ => have err := rest.frame.1 sticky; grind
  | next x src ok rest ih =>
    apply ih clean
    intro e mem
    simp [Background.advance,Event.insert] at mem
    exact mem.elim (valid e) (fun eq => (ok.arrival e eq).2.2.1)

/-- On a device with up to 128 FIFO slots, a healthy queue admits a complete service
execution without further arrivals. Its existence needs no assumed
driver trace, FIFO head, grant, or interrupt output. -/
theorem board_delivery {board : Device} (depth : board.depth ≤ 128)
    {a z : Front board} {x : Beat board} {k : Fin board.channels}
    {period n : Nat} {phc : PHC} {b : Boundary}
    (history : Session board period phc b) (pos : 0 < period) (fits : period ≤ 2^64)
    (initial : b.hw = view a.dev) (live : Lifetime.admitted b.life .irq)
    (valid : ∀ e ∈ b.hw.queue.fifo, board.valid e) (on : b.hw.irq) (good : b.ram.bad = false)
    (ord : ordered a) (legal : x.Legal a) (hit : accepted a x.sample x.edges k)
    (settled : Settled a k)
    (fresh : (b.ram.cfg.since k).toNat ≤ (x.sample.value k).tick.toNat)
    (window : Window board k (x.next a) z n) (enough : board.channels + 2 ≤ n)
    (entry : readStatus board (view z.dev)) (frac : Bool)
    (range : InRange b (x.sample.value k).record) :
    InterruptHigh (view z.dev) ∧ ∃ t count out,
      Pass board b.ram (drainLimit board.depth) (view z.dev) t count out ∧
      Session board period phc {b with hw := t} ∧ 0 < count ∧ count ≤ 128 ∧
      Reported board b frac (view z.dev) count out (x.sample.value k).record := by
  have path := (deliver legal ord hit window enough).1
  rw [← initial] at path
  have clean := (During.healthy (d := board) (.stop _) entry).1
  have wellFormed := fifo_valid path clean valid
  obtain ⟨t,j,ys,pass,endOK⟩ := Pass.quiet board b.ram (drainLimit board.depth) _ wellFormed entry
  obtain ⟨line,next,limit,reported,_⟩ := capture_to_notification history pos fits
    initial live good on ord legal hit settled fresh window enough
    depth entry (.stop _) pass endOK frac range
  refine ⟨line,t,j,ys,pass,next,?_,limit,reported⟩
  obtain ⟨_,_,_,_,lt,_⟩ := reported
  omega

end TsSpec.Driver.Delivery
