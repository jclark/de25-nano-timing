import TsSpec.Reservation

namespace TsSpec.Driver
open Bus Registers Memory

def TableOK (d : Device) (k period : Nat) (xs : List Nat) :=
  xs.length = d.bins k ∧ xs.Pairwise (· ≤ ·) ∧ ∀ x ∈ xs, x < period

def Phase.OK (d : Device) (k period : Nat) : Phase → Prop
  | .polling => True
  | .selectBin xs | .readBin xs => xs.length < d.bins k
  | .finish result none => result = .io ∨ result = .timeout ∨ result = .invalid
  | .finish result (some xs) => result = .success ∧ TableOK d k period xs

def Owner (d : Device) (period : Nat) (m : Shared) : Option JobState → Prop
  | none => m.reserved = 0
  | some j => m.reserved = 1#32 <<< j.channel ∧ j.channel < d.channels ∧
      j.phase.OK d j.channel period

/-- One four-channel MISSED bank, followed by UNCERTAIN. Disabled
channels retain their baseline. A zero delta gives the same byte. -/
def account (d : Device) (s t : State) (m : Shared) (bank : Nat) : Shared :=
  let next := fun k =>
    if k / 4 = bank ∧ m.enabled.getLsbD k then
      (checkMissed d s t k m.enabled (m.cfg.missed k)).baseline
    else m.cfg.missed k
  {m with cfg := {m.cfg with missed := next}}

theorem baseline (d : Device) (s t : State) (m : Shared) (bank k : Nat)
    (valid : k < d.channels) :
    (account d s t m bank).cfg.missed k =
      if k / 4 = bank ∧ m.enabled.getLsbD k then s.missed k else m.cfg.missed k := by
  simp only [account,(logged d s t k m.enabled (m.cfg.missed k) valid).2.1]

/-- The private continuation belongs to the caller that started the burst.
Other callers may try to start a calibration even while it is live. -/
inductive Step (d : Device) (period : Nat) :
    State → Shared → Option JobState → State → Shared → Option JobState → Prop where
  | hardware {s t m j} (g : During d s t) : Step d period s m j t m j
  | enable {s t m n j k q r} (bound : k < d.channels) (op : Enable d m k q s t n r) :
      Step d period s m j t n j
  | refused {s t m n j k p r} (op : Begin d m k p s t n r) (fail : r ≠ .pending) :
      Step d period s m j t n j
  | beginCal {s t m n j k p} (op : Begin d m k p s t n .pending) :
      Step d period s m j t n (some ⟨k,p,.polling⟩)
  | poll {s m k p} (expired : Bool) :
      Step d period s m (some ⟨k,p,.polling⟩) s m (some ⟨k,p,pollCal s d k expired⟩)
  | selectBin {s t m k p xs} (post : Store d s CALBIN (BitVec.ofNat 32 xs.length) STATUS t) :
      Step d period s m (some ⟨k,p,.selectBin xs⟩) t m (some ⟨k,p,.readBin xs⟩)
  | readBin {s m k p xs} :
      Step d period s m (some ⟨k,p,.readBin xs⟩) s m (some ⟨k,p,collect d s k period xs⟩)
  | finish {s t m n k p r cs ret} (op : EndCal d m k p s r cs t n ret) :
      Step d period s m (some ⟨k,p,.finish r cs⟩) t n none
  | missed {s t m j} (bank : Nat) (g : During d s t) :
      Step d period s m j t (account d s t m bank) j
  | manual {s j k xs} {m : Shared} (valid : k < d.channels) (table : TableOK d k period xs)
      (free : (m.reserved ||| m.enabled).getLsbD k = false) :
      Step d period s m j s {m with tables := fun i => if i = k then xs else m.tables i} j
  | ready {s j} (m : Shared) (live : Bool) : Step d period s m j s {m with ready := live} j
  | unregister {s t m j} (op : Stop d m s t) : Step d period s m j t m.quiet j
  | shutdown {s t m j} (op : Halt d m s t) : Step d period s m j t m.quiet j
  | service {s t : State} {m j} (rise : t.enable = s.enable) (fall : t.falling = s.falling)
      (cal : t.cal = s.cal) (selector : t.calbin = s.calbin) (reset : t.resetSeen = s.resetSeen) :
      Step d period s m j t m j

variable {d : Device} {s t : State} {m n : Shared} {j l : Option JobState} {period k : Nat}

def Safe (d : Device) (period : Nat) (s : State) (m : Shared) (j : Option JobState) :=
  m.Valid d s ∧ Owner d period m j

theorem Owner.same (o : Owner d period m j) (e : n.reserved = m.reserved) :
    Owner d period n j := by cases j <;> simpa only [Owner,e] using o

theorem Owner.free (o : Owner d period m j) (zero : m.reserved = 0) : j = none := by
  cases j with
  | none => rfl
  | some task =>
    obtain ⟨mask,b,_⟩ := o
    have small := Nat.lt_of_lt_of_le b d.channelsOK.2
    have bit := congrArg (fun w : Word => w.getLsbD task.channel) (mask.symm.trans zero)
    simp [small] at bit

theorem Owner.exclusive (o : Owner d period m j) {p r}
    (op : Begin d m k p s t n .pending) (other : j = some r) : False := by
  have eq := o.free (op.owner.1 rfl).1
  simp [other] at eq

theorem collect_ok (pos : 0 < period) (xs : List Nat) (valid : xs.length < d.bins k) :
    (collect d s k period xs).OK d k period := by
  unfold collect
  dsimp only
  split
  · exact ‹_›
  · rename_i last
    let hist := ((read d s CAL_COUNT).1.toNat :: xs).reverse
    have length : hist.length = d.bins k := by
      simp [hist]; simp at last; omega
    by_cases enough : 4096 ≤ hist.sum
    · obtain ⟨ys,ok,len,order,bound⟩ := Setup.calibrated_table period hist pos enough
      rw [ok]
      exact ⟨rfl,len.trans length,order,bound⟩
    · have err : Setup.binCenters period hist = none := by simp [Setup.binCenters, Nat.lt_of_not_ge enough]
      rw [err]
      exact .inr (.inr rfl)

theorem Step.safe (x : Step d period s m j t n l) (v : Safe d period s m j)
    (pos : 0 < period) : Safe d period t n l := by
  obtain ⟨v,o⟩ := v
  cases x with
  | hardware g => exact ⟨v.gap g,o⟩
  | enable b op => exact ⟨op.valid v b, o.same op.reservation⟩
  | refused op fail => exact ⟨op.valid v, o.same (op.owner.2 fail)⟩
  | beginCal op =>
    obtain ⟨_,mask,b,_⟩ := op.owner.1 rfl
    exact ⟨op.valid v,mask,b,trivial⟩
  | @poll _ k _ expired =>
    obtain ⟨mask,b,_⟩ := o
    refine ⟨v,mask,b,?_⟩
    have bins : 0 < d.bins k := (d.binsOK k b).1
    simp only [pollCal]
    split
    · split <;> simp [Phase.OK]
    · split <;> simp [Phase.OK,bins]
  | selectBin post =>
    obtain ⟨a,g,h⟩ := post.split (by decide) (by decide)
    exact ⟨((v.gap g).localStep (t := (write d a CALBIN _).2) rfl rfl rfl rfl).gap h,o⟩
  | readBin =>
    obtain ⟨mask,b,len⟩ := o
    exact ⟨v,mask,b,collect_ok pos _ len⟩
  | finish op => exact ⟨(op.valid v).1,(op.valid v).2.1⟩
  | missed _ g =>
    exact ⟨⟨v.1,fun clean => .baseline ((v.gap g).2 clean) _⟩,o.same rfl⟩
  | manual | ready => exact ⟨v,o.same rfl⟩
  | unregister op => exact ⟨op.valid v,o.same rfl⟩
  | shutdown op => exact ⟨op.valid v,o.same rfl⟩
  | service rise fall cal _ reset =>
    exact ⟨v.localStep rise fall (by simp only [State.allowed,cal]) reset,o⟩

/-- Start after masking and CLEAR. Induction over arbitrary finite
prefixes requires neither a fair scheduler nor a bound on poll length. -/
inductive History (d : Device) (period : Nat) : State → Shared → Option JobState → Prop where
  | init (s : State) (range : s.cal.channel < 32) (m : Shared) (rise : m.cfg.rise = 0) (fall : m.cfg.fall = 0)
      (enabled : m.enabled = 0) (free : m.reserved = 0) :
      History d period (write d (disable d s) CLEAR 1).2 m none
  | next {s t : State} {m n : Shared} {j l : Option JobState} (prev : History d period s m j) (x : Step d period s m j t n l) :
      History d period t n l

theorem History.safe (h : History d period s m j) (pos : 0 < period) : Safe d period s m j := by
  induction h with
  | init s _ m rise fall en free =>
    refine ⟨⟨by simp [Shared.Sane,rise,fall,en], fun _ => ?_⟩,free⟩
    rw [free]
    exact .init _ _ ⟨rise,fall⟩
  | next _ x ih => exact x.safe ih pos

theorem History.boundary (h : History d period s m j) (pos : 0 < period)
    (clean : s.resetSeen = false) :
    Agree d s m.cfg ∧ Owned d s m.cfg m.reserved ∧ (m.reserved = 0 ↔ j = none) := by
  obtain ⟨v,o⟩ := h.safe pos
  exact ⟨(v.agree clean).1,(v.agree clean).2,o.free,fun e => by subst j; exact o⟩

end TsSpec.Driver
