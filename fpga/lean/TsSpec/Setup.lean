import TsSpec.Driver

namespace TsSpec.Driver.Setup
open Bus Registers

/-- After validating REFINFO, automatic selection prefers the first
present oscillator. An unavailable explicit reference falls back to 0. -/
def choose (refs : Nat) (present info : Word) (requested : Int) :=
  let has := fun k => present.getLsbD k
  if requested = -1 then
    (((List.range refs).find? fun k => has k && info.extractLsb' (8*k+6) 2 == 2).map
      Nat.succ).getD 0
  else if requested > 0 && requested.toNat ≤ refs && has (requested.toNat-1)
       then requested.toNat else 0

def switch (d : Device) (s : State) (ref : Word) (result : SwitchResult) :=
  let start := (write d s CLKSEL ref).2
  let t := complete start result
  (t,(read d t STATUS).1)

inductive Choice where
  | use | fallback | fail | poll
  deriving DecidableEq

def check (want : BitVec 3) (st : Word) :=
  if st.getLsbD 1 then Choice.poll
  else if st.getLsbD 2 then (if want != 0 then .fallback else .fail)
  else if st.extractLsb' 4 3 != want then .fail
  else if st.getLsbD 0 then .use else .poll

variable (d : Device) (s : State) (w : Word)

theorem outcome (accepted : s.canSwitch d (w.extractLsb' 0 3)) (r : SwitchResult) :
    let want := w.extractLsb' 0 3
    check want (switch d s w r).2 =
      match r with
      | .success => .use
      | .failure .. => if want != 0 then .fallback else .fail := by
  let a := (write d s CLKSEL w).2
  have h : a = {s with requested := w.extractLsb' 0 3, switching := true} := by
    change (if s.canSwitch d (w.extractLsb' 0 3) then _ else s) = _
    rw [accepted]; rfl
  have busy : a.switching := by rw [h]
  change check _ (read d (complete a r) STATUS).1 = _
  cases r with
  | success =>
    obtain ⟨off,ok,eq,lock⟩ := switch_ok d a busy
    have same : a.requested = w.extractLsb' 0 3 := by rw [h]
    simp only [check,off,ok,eq,lock,same,bne_self_eq_false,ite_true,Bool.false_eq_true,ite_false]
  | failure back locked =>
    obtain ⟨off,fail,_,_⟩ := switch_failure d a busy back locked
    simp only [check,off,fail,ite_true,Bool.false_eq_true,ite_false]

def divisor (hz rate : Nat) : Option Nat :=
  if 0 < rate ∧ rate ≤ 1000 ∧ 0 < hz ∧ hz % rate = 0 ∧ hz / rate - 1 < 2^24
  then some (hz / rate - 1) else none

theorem readback (hz rate n : Nat) (good : divisor hz rate = some n)
    (idle : (read d s IDLE).1.getLsbD s.ch) (cap : (read d s DIVMASK).1.getLsbD s.ch)
    (phase : s.remaining s.ch = 0) :
    let a := (write d s DIV (BitVec.ofNat 32 n)).2
    (read d a DIV).1.toNat = n ∧ (n+1)*rate = hz := by
  unfold divisor at good
  split at good
  · rename_i valid
    obtain ⟨pos,_,nonzero,exactRate,size⟩ := valid
    have eq := Nat.div_add_mod hz rate
    rw [exactRate, Nat.add_zero, Nat.mul_comm] at eq
    have nz : hz / rate ≠ 0 := by intro zero; simp [zero] at eq; omega
    simp at good
    subst n
    dsimp only
    rw [(program_divider d s _ idle cap phase).1]
    constructor
    · simp [BitVec.toNat_ofNat]; omega
    · rw [Nat.sub_add_cancel (Nat.pos_of_ne_zero nz), eq]
  · contradiction


def confirmed (st : Word) (ch : Nat) :=
  (st.getLsbD 9 || st.getLsbD 10) && st.extractLsb' 0 5 == BitVec.ofNat 5 ch

def finished (st : Word) (ch : Nat) :=
  !st.getLsbD 9 && st.getLsbD 10 && st.extractLsb' 0 5 == BitVec.ofNat 5 ch

def reserve (d : Device) (s : State) (ch : Nat) (enabled reserved : Word) :=
  if !readStatus d s || reserved != 0 || enabled.getLsbD ch || (read d s CAL).1.getLsbD 9 ||
      !(read d s IDLE).1.getLsbD ch then none
  else
    let t := (write d s CAL (0x100 ||| BitVec.ofNat 32 ch)).2
    if confirmed (read d t CAL).1 ch then some (t,1#32 <<< ch) else none

theorem exclusive (ch : Nat) (en mask next : Word) (t : State)
    (ok : reserve d s ch en mask = some (t,next)) :
    mask = 0 ∧ !en.getLsbD ch ∧ next = 1#32 <<< ch ∧ (read d s IDLE).1.getLsbD ch := by
  unfold reserve at ok
  split at ok
  · contradiction
  · rename_i guards
    dsimp only at ok
    split at ok
    · simp at guards ok; grind
    · contradiction

def counts (d : Device) (s : State) (ch : Nat) : Option (Fin (d.bins ch) → Word) :=
  if finished (read d s CAL).1 ch then
    some (fun k => (read d (write d s CALBIN (BitVec.ofNat 32 k.val)).2 CAL_COUNT).1)
  else none

theorem read_counts (busy : s.cal.busy) (live : s.ready) (ch : s.cal.channel < d.channels)
    (hist : Nat → Word) :
    counts d (finishCal s (some hist)) s.cal.channel = some (fun k => hist k.val) := by
  unfold counts
  have complete : finished (read d (finishCal s (some hist)) CAL).1 s.cal.channel := by
    unfold finished
    rw [(cal_flags ..).1,(cal_flags ..).2.1,(cal_flags ..).2.2]
    simp [finishCal,busy,live]
  rw [complete]; simp only [ite_true,Option.some.injEq]
  funext k
  have bound := d.binsOK _ ch
  have index : ((BitVec.ofNat 32 k.val).extractLsb' 0 16).toNat = k.val := by
    simp [BitVec.toNat_ofNat]; omega
  rw [(completed_cal d s busy live hist _ (by rw [index]; exact k.isLt)).2.2.2, index]

theorem failed (busy : s.cal.busy) (ch : Nat) : counts d (finishCal s none) ch = none := by
  simp only [counts,finished,(cal_flags ..).2.1]
  simp [finishCal,busy]

/-- The unlocked histogram read is followed by another health check
under the lock. A failed check or invalid table keeps the old centers. -/
def install (old : List Nat) (centers : Option (List Nat)) (probing ready good : Bool) :=
  if (probing || ready) && good then centers.getD old else old

theorem keep (old : List Nat) (cs : Option (List Nat)) (probing ready good : Bool)
    (err : cs = none ∨ !good ∨ (!probing ∧ !ready)) :
    install old cs probing ready good = old := by
  rcases err with h|h|h <;> simp_all [install]

end TsSpec.Driver.Setup
