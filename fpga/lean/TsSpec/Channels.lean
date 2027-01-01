import TsSpec.Accounting

namespace TsSpec.Bus
open TsSpec.Registers

theorem discovery (d : Device) (s : State) :
    (read d s ID).1 = 0x4d435431 ∧ (read d s VERSION).1 = d.version ∧
    (read d s FREQ).1 = d.freq ∧ (read d s INFO).1 = d.info ∧
    ((read d s INFO).1.extractLsb' 0 8).toNat = d.channels ∧
    2 ^ ((read d s INFO).1.extractLsb' 8 8).toNat = d.depth :=
  ⟨rfl, rfl, rfl, rfl, d.sizes⟩

def select (d : Device) (s : State) (i : Nat) :=
  (write d s CHSEL (BitVec.ofNat 32 i)).2

theorem selected (d : Device) (s : State) (i : Nat) (h : i < 32) :
    select d s i = {s with ch := i} := by
  change {s with ch := ((BitVec.ofNat 32 i).extractLsb' 0 5).toNat} = _
  simp [BitVec.toNat_ofNat, Nat.mod_eq_of_lt h,
    Nat.mod_eq_of_lt (show i < 4294967296 by omega)]

theorem channel_info (d : Device) (s : State) (i : Nat) (h : i < d.channels) :
    let w := (read d (select d s i) CHINFO).1
    w = d.chinfo i ∧ (w.extractLsb' 0 16).toNat = d.bins i := by
  rw [selected d s i (Nat.lt_of_lt_of_le h d.channelsOK.2)]
  exact ⟨rfl, d.binCount i h⟩

theorem advertised_event (d : Device) (s : State) (e : Event.Event) :
    d.valid e ↔
      e.header.channel < ((read d s INFO).1.extractLsb' 0 8).toNat ∧
      e.header.bin < ((read d (select d s e.header.channel) CHINFO).1.extractLsb' 0 16).toNat := by
  rw [(discovery d s).2.2.2.2.1]
  constructor
  · intro h
    exact ⟨h.1, by rw [(channel_info _ _ _ h.1).2]; exact h.2⟩
  · rintro ⟨ch, bin⟩
    rw [(channel_info _ _ _ ch).2] at bin
    exact ⟨ch, bin⟩

/-- A disable is acknowledged only after the capture side observes both
masks off. The same transition reloads the initial divider phase. -/
def acknowledge (s : State) : State :=
  let off := ~~~(s.enable ||| s.falling)
  {s with disabled := off, remaining := fun i => if off.getLsbD i then 0 else s.remaining i}

def disable (d : Device) (s : State) :=
  (write d (write d s ENABLE 0).2 FALLING 0).2

theorem enabled (d : Device) (s : State) (i : Nat)
    (on : (read d s ENABLE).1.getLsbD i || (read d s FALLING).1.getLsbD i) :
    (read d s IDLE).1.getLsbD i = false := by
  change (s.enable.getLsbD i || s.falling.getLsbD i) = true at on
  change (s.idle d).getLsbD i = false
  simp [State.idle]
  simp at on
  grind

theorem disable_masks (d : Device) (s : State) :
    disable d s = {s with enable := 0, falling := 0} := by
  change {s with
    enable := 0 &&& s.allowed d,
    falling := if d.falling then 0 &&& s.allowed d else 0,
    disabled := s.disabled &&& ~~~(0 &&& s.allowed d) &&&
      ~~~(if d.falling then 0 &&& s.allowed d else 0)} = _
  have hz (x : Word) : 0 &&& x = 0 := by bv_decide
  have keep (x : Word) : x &&& ~~~0 = x := by bv_decide
  simp only [hz, ite_self, keep]

theorem rapid_disable (d : Device) (s : State) (w : Word) :
    let a := (write d s ENABLE w).2
    (read d (disable d a) IDLE).1 &&& (read d a ENABLE).1 = 0 := by
  dsimp only
  rw [disable_masks]
  change ((s.disabled &&& ~~~(w &&& s.allowed d)) &&& d.mask &&& ~~~(0 ||| 0)) &&&
    (w &&& s.allowed d) = 0
  generalize w &&& s.allowed d = x
  bv_decide

/-- Clearing either mask cannot manufacture an acknowledgement, even
when software updates other channels in the same word. -/
theorem no_early_idle (d : Device) (s : State) (rise fall : Word) (i : Nat)
    (waiting : s.disabled.getLsbD i = false) :
    let a := (write d (write d s ENABLE rise).2 FALLING fall).2
    (read d a IDLE).1.getLsbD i = false ∧ a.disabled.getLsbD i = false := by
  let a := (write d (write d s ENABLE rise).2 FALLING fall).2
  have still : a.disabled.getLsbD i = false := by
    change ((s.disabled &&& ~~~(rise &&& s.allowed d)) &&&
      ~~~(if d.falling then fall &&& s.allowed d else 0)).getLsbD i = false
    simp [waiting]
  refine ⟨?_, still⟩
  change (a.idle d).getLsbD i = false
  simp [State.idle, still]

theorem channel_ack (d : Device) (s : State) (i : Nat)
    (present : d.mask.getLsbD i) (rise : (read d s ENABLE).1.getLsbD i = false)
    (fall : (read d s FALLING).1.getLsbD i = false) :
    (read d (acknowledge s) IDLE).1.getLsbD i = true ∧ (acknowledge s).remaining i = 0 := by
  change s.enable.getLsbD i = false at rise
  change s.falling.getLsbD i = false at fall
  have bound : i < 32 := by
    rw [BitVec.getLsbD_eq_getMsbD] at present
    exact of_decide_eq_true (Bool.and_eq_true_iff.mp present).1
  change ((acknowledge s).idle d).getLsbD i = true ∧ _
  simp [bound] at rise fall
  simp [acknowledge, State.idle, rise, fall, present, bound]

theorem idle_ack (d : Device) (s : State) :
    let a := acknowledge (disable d s)
    (read d a IDLE).1 = d.mask ∧ ∀ i, i < 32 → a.remaining i = 0 := by
  rw [disable_masks]
  change (~~~(0 ||| 0) &&& d.mask &&& ~~~(0 ||| 0)) = d.mask ∧
    ∀ i, i < 32 → (if (~~~(0 ||| 0) : Word).getLsbD i then 0 else s.remaining i) = 0
  constructor
  · bv_decide
  · intro i h
    change (if (BitVec.allOnes 32).getLsbD i then 0 else s.remaining i) = 0
    rw [BitVec.getLsbD_allOnes, ite_eq_left (by simp [h])]

theorem divider_blocked (d : Device) (s : State) (w : Word)
    (off : (read d s IDLE).1.getLsbD s.ch = false ∨ d.divMask.getLsbD s.ch = false) :
    (write d s DIV w).2 = s := by
  change (s.idle d).getLsbD s.ch = false ∨ _ at off
  change (if (s.idle d).getLsbD s.ch && d.divMask.getLsbD s.ch then
    {s with div := fun j => if j = s.ch then w.extractLsb' 0 24 else s.div j} else s) = _
  rcases off with h | h <;> simp [h]

/-- One matching edge of either direction, before checking the holding slot. -/
def matching (s : State) (i : Nat) : Bool × State :=
  let pass := s.remaining i == 0
  let next := if pass then (s.div i).toNat else s.remaining i - 1
  (pass, {s with remaining := fun j => if j = i then next else s.remaining j})

def skips (s : State) (i : Nat) : Nat → Prop
  | 0 => (matching s i).1 = true
  | n+1 => (matching s i).1 = false ∧ skips (matching s i).2 i n

theorem countdown (s : State) (i n : Nat) (h : s.remaining i = n) : skips s i n := by
  induction n generalizing s with
  | zero => simp [skips, matching, h]
  | succ n ih =>
    refine ⟨by simp [matching, h], ih _ ?_⟩
    simp [matching, h]

theorem divider_period (s : State) (i : Nat) (pass : (matching s i).1 = true) :
    skips (matching s i).2 i (s.div i).toNat := by
  apply countdown
  simp [matching] at pass
  simp [matching, pass]

theorem program_divider (d : Device) (s : State) (w : Word)
    (idle : (read d s IDLE).1.getLsbD s.ch)
    (cap : (read d s DIVMASK).1.getLsbD s.ch) (phase : s.remaining s.ch = 0) :
    let a := (write d s DIV w).2
    (read d a DIV).1 = (w.extractLsb' 0 24).zeroExtend 32 ∧
    (matching a s.ch).1 = true ∧ skips (matching a s.ch).2 s.ch (w.extractLsb' 0 24).toNat := by
  change (s.idle d).getLsbD s.ch = true at idle
  change (d.divMask &&& d.mask).getLsbD s.ch = true at cap
  have present : d.divMask.getLsbD s.ch = true := by simp at cap; exact cap.1
  let a := {s with div := fun j => if j = s.ch then w.extractLsb' 0 24 else s.div j}
  have wr : (write d s DIV w).2 = a := by
    change (if (s.idle d).getLsbD s.ch && d.divMask.getLsbD s.ch then a else s) = a
    simp [idle, present]
  rw [wr]
  have pass : (matching a s.ch).1 = true := by simp [matching, a, phase]
  refine ⟨?_, pass, by simpa [a] using divider_period a s.ch pass⟩
  change (if (d.divMask &&& d.mask).getLsbD s.ch then (a.div s.ch).zeroExtend 32 else 0) = _
  simp [cap, a]

/-- Between mask changes use the acknowledged configuration. A matching
edge advances the divider even when the holding slot is already busy. -/
def inputs (d : Device) (s : State) (i : Nat) : Accounting.Selection :=
  {rising := (read d s ENABLE).1.getLsbD i, falling := (read d s FALLING).1.getLsbD i}

def sample (d : Device) (s : State) (e : Event.Event) : Bool × State :=
  if Accounting.selected (inputs d s e.header.channel) e then matching s e.header.channel
  else (false, s)

def machine (d : Device) (s : State) (pending : List Event.Event) : Accounting.Machine :=
  {bus := s.queue, inputs := inputs d s, pending, edges := pending.length + s.queue.fifo.length}

theorem sample_enabled (d : Device) (s : State) (e : Event.Event)
    (pass : (sample d s e).1) : Accounting.selected (inputs d s e.header.channel) e := by
  unfold sample at pass
  split at pass
  · assumption
  · contradiction

theorem first_after_idle (d : Device) (s : State) (rise fall : Word) (e : Event.Event)
    (valid : d.valid e) :
    let a := acknowledge (disable d s)
    let b := (write d (write d a ENABLE rise).2 FALLING fall).2
    (sample d b e).1 = Accounting.selected (inputs d b e.header.channel) e := by
  have h := (idle_ack d s).2 e.header.channel (Nat.lt_of_lt_of_le valid.1 d.channelsOK.2)
  dsimp only
  unfold sample
  split
  · rename_i on
    rw [on]
    change ((acknowledge (disable d s)).remaining e.header.channel == 0) = true
    simp [h]
  · rename_i off
    simp [off]

end TsSpec.Bus
