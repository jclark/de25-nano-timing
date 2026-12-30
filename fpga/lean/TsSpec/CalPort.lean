import TsSpec.Setup
import TsSpec.Timestamp

namespace TsSpec.Driver
open Bus
def equalBins (period bins : Nat) :=
  (List.range bins).map fun k => ((2*k+1)*period + bins) / (2*bins)

def periodQ32 (freq : Word) := (1000000000 * 2^32 + freq.toNat / 2) / freq.toNat

end TsSpec.Driver

/-! Public calibration port around the raw capture and histogram engine.
One owner serializes CHSEL, CALBIN and the two data words. A CAL command
freezes the staging area until completion. -/
namespace TsSpec.CalPort
open Bus Registers Driver

abbrev Value := BitVec 64
abbrev Bank := Nat → List Nat

structure State where
  active : Bank
  skew : Nat → Int
  lo : Nat → Option Word := fun _ => none
  hi : Nat → Option Word := fun _ => none

def reset (d : Device) : State :=
  ⟨fun i => equalBins (periodQ32 d.freq) (d.bins i), fun _ => 0,
    fun _ => none, fun _ => none⟩

def read (s : State) (d : Device) (ch k offset : Nat) : Word :=
  let x := BitVec.ofNat 64 ((s.active ch)[k]?.getD 0)
  if ch ≥ d.channels then 0 else
  match offset with
  | CHINFO => d.chinfo ch
  | CAL_LO => x.extractLsb' 0 32
  | CAL_HI => x.extractLsb' 32 32
  | CAL_NAME0 => 0x5f6e6962 -- bin_
  | CAL_NAME1 => 0x746e6563 -- cent
  | CAL_NAME2 => 0x00737265 -- ers
  | _ => 0

def stage (s : State) (k offset : Nat) (w : Word) :=
  match offset with
  | CHSEL => {s with lo := fun _ => none, hi := fun _ => none}
  | CAL_LO => {s with lo := fun j => if j = k then some w else s.lo j}
  | CAL_HI => {s with hi := fun j => if j = k then some w else s.hi j}
  | _ => s

def entry (s : State) (k : Nat) : Option Nat := do
  let l ← s.lo k
  let h ← s.hi k
  return (h ++ l).toNat

def candidate (d : Device) (s : State) (ch : Nat) (cmd : Word)
    (hist : Option (List Nat)) : Option (List Nat) :=
  let period := periodQ32 d.freq
  if cmd.getLsbD 8 then hist.bind fun h =>
    if h.sum < 524288 then Setup.binCenters period h else none
  else if cmd.getLsbD 11 then some ((reset d).active ch)
  else if cmd.getLsbD 12 then (List.range (d.bins ch)).mapM (entry s)
  else none

def valid (n period : Nat) (xs : List Nat) : Bool :=
  xs.length == n && decide (xs.Pairwise (· ≤ ·)) && xs.all (· < period)

def finish (s : State) (ch n period : Nat) (ok : Bool) (result : Option (List Nat)) :=
  let clean := stage s 0 CHSEL 0
  match result with
  | some xs => if ok && valid n period xs then
      {clean with active := fun i => if i = ch then xs else s.active i}
    else clean
  | none => clean

variable (s : State) (d : Device) (ch k n p : Nat) (ok : Bool) (r : Option (List Nat))

/-- The driver formats magnitude and sign separately. The rounded
fraction fits ten digits, including when all 32 fractional bits are set.
Dropping trailing zeroes leaves the represented decimal unchanged. -/
def decimal (x : Nat) := (x * 10^10 + 2^31) / 2^32
def parse (x : Nat) := (x * 2^32 + 5 * 10^9) / 10^10

theorem decimal_exact (v : Int) :
    let whole := v.natAbs / 2^32
    let digits := decimal (v.natAbs % 2^32)
    let magnitude : Nat := whole * 2^32 + parse digits
    digits < 10^10 ∧ (if v < 0 then -(magnitude : Int) else (magnitude : Int)) = v := by
  simp only [decimal,parse]
  constructor
  · omega
  · split <;> omega

theorem stage_isolated (o : Nat) (w : Word) : (stage s k o w).active = s.active := by
  unfold stage; split <;> rfl

theorem exact_readback (h : ch < d.channels) :
    let l := read s d ch k CAL_LO
    let u := read s d ch k CAL_HI
    entry (stage (stage s k CAL_LO l) k CAL_HI u) k =
      some ((s.active ch)[k]?.getD 0 % 2^64) := by
  have join (x : Value) : x.extractLsb' 32 32 ++ x.extractLsb' 0 32 = x := by bv_decide
  simp only [entry,stage,read,CAL_LO,CAL_HI,Nat.not_le.mpr h,ite_false,ite_true]
  let x := BitVec.ofNat 64 ((s.active ch)[k]?.getD 0)
  change some (x.extractLsb' 32 32 ++ x.extractLsb' 0 32).toNat = _
  rw [join]; rfl

theorem atomic (xs : List Nat) (good : valid n p xs) :
    (finish s ch n p true (some xs)).active = fun i => if i = ch then xs else s.active i := by
  simp only [finish,good,Bool.and_self,ite_true]

theorem failed (bad : !ok ∨ r = none ∨ ∀ xs, r = some xs → valid n p xs = false) :
    (finish s ch n p ok r).active = s.active := by
  cases r with
  | none => rfl
  | some xs =>
    rcases bad with b|b|b
    · simp [finish,show ok = false by simpa using b,stage,CHSEL]
    · contradiction
    · simp [finish,b xs rfl,stage,CHSEL]

theorem independent (i : Nat) (other : i ≠ ch) :
    (finish s ch n p ok r).skew = s.skew ∧
    (finish s ch n p ok r).active i = s.active i := by
  unfold finish; split <;> (try split) <;> simp [stage,CHSEL,other]

def event (s : State) (period : Nat) (e : Event.Event) :=
  Timestamp.pop period (fun i b => (s.active i)[b]?.getD 0) e

/-- No table pointer travels with the held or queued bin. A pop concurrent
with publication reads the pre-edge bank. -/
theorem pending (e : Event.Event) (xs : List Nat) (good : valid n p xs)
    (same : e.header.channel = ch) :
    (event (finish s ch n p true (some xs)) p e).phase =
      BitVec.ofNat 16 (Timestamp.encode p (xs[e.header.bin]?.getD 0)) := by
  simp [event,Timestamp.pop,atomic s ch n p xs good,same]

/-- A complete CAL transaction, with the intervening BUSY cycles abstracted.
Only REPLACE takes its values from the currently selected channel. -/
def execute (d : Device) (b : Bus.State) (s : State) (cmd : Word)
    (hist : Option (List Nat)) (live : Bool) : Bus.State × State :=
  let i := (cmd.extractLsb' 0 5).toNat
  let op := cmd &&& 0x1900
  let legal := (op == 0x100 && d.canCal i) || op == 0x800 || op == 0x1000
  if legal && b.ready && !b.cal.busy && (b.idle d).getLsbD i then
    let result := candidate d s i cmd hist
    let ok := live && (op != 0x1000 || b.ch == i)
    let n := d.bins i
    let period := periodQ32 d.freq
    let done := ok && result.any (valid n period)
    let counts := fun j => if op == 0x100 then
      BitVec.ofNat 32 (((hist.getD [])[j]?).getD 0) else 0
    ({b with cal := {channel := i, done, counts}}, finish s i n period ok result)
  else (b,s)

theorem installed (b : Bus.State) (cmd : Word) (hist : Option (List Nat))
    (cmdOK : let op := cmd &&& 0x1900
             (op == 0x100 && d.canCal ch) || op == 0x800 || op == 0x1000)
    (which : (cmd.extractLsb' 0 5).toNat = ch)
    (ready : b.ready) (free : b.cal.busy = false) (idle : (b.idle d).getLsbD ch)
    (done : (execute d b s cmd hist true).1.cal.done) :
    let t := (execute d b s cmd hist true).2
    valid (d.bins ch) (periodQ32 d.freq) (t.active ch) ∧
      t.active = (fun j => if j = ch then t.active ch else s.active j) ∧ t.skew = s.skew := by
  dsimp only at cmdOK
  simp only [execute,which,cmdOK,ready,free,idle,Bool.not_false,Bool.and_self,
    ite_true,Bool.true_and] at done ⊢
  cases r : candidate d s ch cmd hist with
  | none => simp [r] at done
  | some xs =>
    simp only [r, Option.any_some, Bool.and_eq_true] at done
    simp only [finish, done.1, done.2, Bool.and_self, ite_true, stage, CHSEL, true_and]

theorem rejected (b : Bus.State) (cmd : Word) (hist : Option (List Nat)) (live : Bool)
    (bad : (execute d b s cmd hist live).1.cal.done = false) :
    (execute d b s cmd hist live).2.active = s.active := by
  simp only [execute] at *
  split <;> rename_i h
  · simp only [h, ite_true] at bad
    apply failed
    by_cases off : live && (cmd &&& 0x1900 != 4096 || b.ch == (cmd.extractLsb' 0 5).toNat)
    · right; right
      intro xs hx
      simpa only [hx, off, Bool.true_and, Option.any_some] using bad
    · left; rw [Bool.eq_false_iff.mpr off]; rfl
  · rfl

/-- The error a sysfs write returns, from the last CAL reply and the health
check after it. Only a refused REPLACE on a healthy device blames the values. -/
def errno (cmd st : Word) (i : Nat) (healthy : Bool) : Int :=
  if !healthy || st.extractLsb' 0 5 != BitVec.ofNat 5 i then -5
  else if st.getLsbD 10 then 0
  else if cmd &&& 0x1900 == 0x1000 then -22 else -5

theorem refused_values (b : Bus.State) (cmd : Word) (op : cmd &&& 0x1900 = 0x1000)
    (which : (cmd.extractLsb' 0 5).toNat = ch)
    (ready : b.ready) (free : b.cal.busy = false) (idle : (b.idle d).getLsbD ch)
    (bad : (execute d b s cmd none true).1.cal.done = false) :
    let r := execute d b s cmd none true
    let st := (Bus.read d r.1 CAL).1
    r.2.active = s.active ∧ errno cmd st ch true = -22 ∧ errno cmd st ch false = -5 := by
  have channel : (execute d b s cmd none true).1.cal.channel = ch := by
    simp only [execute,op,which,ready,free,idle]
    simp
  refine ⟨rejected s d b cmd none true bad,?_,by simp [errno]⟩
  simp only [errno,(cal_flags ..).2.1,(cal_flags ..).2.2,channel,bad,op]
  simp

theorem automatic (hist : List Nat) (len : hist.length = d.bins ch)
    (pos : 0 < periodQ32 d.freq) (enough : 4096 ≤ hist.sum) (fits : hist.sum < 524288) :
    ∃ xs, candidate d s ch 0x100 (some hist) = some xs ∧
      (finish s ch (d.bins ch) (periodQ32 d.freq) true (some xs)).active ch = xs := by
  obtain ⟨xs, result, size, order, bounds⟩ := Setup.calibrated_table _ hist pos enough
  have good : valid (d.bins ch) (periodQ32 d.freq) xs := by
    simp [valid, size, len, order, List.all_eq_true]
    exact bounds
  refine ⟨xs, ?_, by rw [atomic _ _ _ _ _ good]; simp⟩
  simpa [candidate, fits] using result

def pop (d : Device) (b : Bus.State) (s : State) : Word × Bus.State :=
  match b.queue.fifo with
  | [] => Bus.read d b EVT
  | e :: _ => ((event s (periodQ32 d.freq) e).word, (Bus.read d b EVT).2)

theorem public_event (b : Bus.State) (e : Event.Event) (rest : List Event.Event)
    (head : b.queue.fifo = e :: rest) (small : e.header.channel < 32) :
    let edge := event s (periodQ32 d.freq) e
    unpack (pop d b s).1 = some ⟨e.header.channel,e.header.falling,edge.phase.toNat⟩ ∧
      (pop d b s).2.queue.latch = e.tick := by
  simp only [pop, head]
  refine ⟨Timestamp.read_edge _ small, ?_⟩
  simp [Bus.read, Event.evt, head]

end TsSpec.CalPort
