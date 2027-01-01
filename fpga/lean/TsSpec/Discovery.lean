import TsSpec.Service

namespace TsSpec.Driver.Probe
open Bus Registers Memory

/-- Discovery proceeds in two stages. The header is checked before the
first control write. Per-channel data requires the CHSEL register. -/
structure Header where
  size : Nat
  id : Word
  version : Word
  info : Word
  internal : Word
  freq : Word

def header (d : Device) (s : State) (size : Nat) : Header :=
  ⟨size,(read d s ID).1,(read d s VERSION).1,(read d s INFO).1,
    (read d s INTERNAL).1,(read d s FREQ).1⟩

def Header.channels (x : Header) := (x.info.extractLsb' 0 8).toNat
def Header.depthBits (x : Header) := (x.info.extractLsb' 8 8).toNat
def Header.refs (x : Header) := (x.info.extractLsb' 16 4).toNat

def check (x : Header) : Bool := decide (
  256 ≤ x.size ∧ x.id = 0x4d435431 ∧ (x.version = 2 ∨ x.version = 3) ∧
  (x.info.getLsbD 23 → x.version = 3 ∧ x.internal.getLsbD (x.channels - 1)) ∧
  0 < x.channels ∧ x.channels ≤ 32 ∧ 0 < x.depthBits ∧ x.depthBits ≤ 12 ∧
  x.refs ≤ 4 ∧ x.internal &&& ~~~(BitVec.ofNat 32 (2^x.channels-1)) = 0 ∧
  1000000 ≤ x.freq.toNat ∧ x.freq.toNat ≤ 1000000000)

theorem skew_supported {x : Header} (ok : check x) (cap : x.info.getLsbD 23) :
    x.version = 3 ∧ x.internal.getLsbD (x.channels - 1) := by
  simp only [check,decide_eq_true_eq] at ok
  exact ok.2.2.2.1 cap

/-- Generic Linux discovery. Name words are read in little-endian byte order.
Every byte after the name must be zero.
A channel with no array still gets its software skew control. -/
def validName (words : Nat → Word) :=
  let bytes := (List.range 16).map fun k =>
    ((words (k / 4)).extractLsb' (8 * (k % 4)) 8).toNat
  let name := bytes.takeWhile (· != 0)
  !name.isEmpty && name.length < 16 && name != [115,107,101,119] &&
    (name.all fun b => 0x21 ≤ b && b ≤ 0x7e && b != 0x2e && b != 0x2f) &&
    (bytes.drop name.length).all (· == 0)

def channelOK (info : Word) (name : Nat → Word) :=
  let length := (info.extractLsb' 0 16).toNat
  if length = 0 then !info.getLsbD 16 else length ≤ 128 && validName name

def discover (x : Header) (ch : Nat → Word) (names : Nat → Nat → Word) :=
  check x && (x.info.getLsbD 22 == (List.range x.channels).any fun i => (ch i).getLsbD 16) &&
    (List.range x.channels).all fun i => channelOK (ch i) (names i)

theorem channels {x ch names} (ok : discover x ch names) {i : Nat} (h : i < x.channels) :
    channelOK (ch i) (names i) := by
  exact List.all_eq_true.mp (Bool.and_eq_true_iff.mp ok).2 i (List.mem_range.mpr h)

theorem names :
    channelOK 0 (fun _ => 0) ∧ !channelOK 0x10000 (fun _ => 0) ∧
    channelOK 3 (fun i => if i = 0 then 0x007e4121 else 0) ∧
    !channelOK 1 (fun i => if i = 0 then 0x77656b73 else 0) ∧
    !channelOK 1 (fun _ => 0x612e62) ∧ !channelOK 1 (fun _ => 0x2f) ∧
    !channelOK 1 (fun _ => 0xe0) ∧
    channelOK 1 (fun i => if i = 0 then 0x61 else 0) ∧
    !channelOK 1 (fun i => if i = 0 then 0x620061 else 0) ∧
    !channelOK 1 (fun i => if i = 0 then 0x61 else if i = 3 then 0x01000000 else 0) := by decide

/-- Specialisation for the raw ordered-bin sampler. There is one
histogram counter per bin, including on a single-bin channel. -/
def describeBins (x : Header) (ch : Nat → Word) : Option Device :=
  let bins := fun i => ((ch i).extractLsb' 0 16).toNat
  if h : check x ∧ x.info.getLsbD 22 = ((List.range x.channels).any fun i => (ch i).getLsbD 16) ∧
      ∀ i : Fin x.channels, 0 < bins i ∧ bins i ≤ 128 then
    some {
      channels := x.channels, logDepth := x.depthBits, freq := x.freq
      refs := x.refs, falling := x.info.getLsbD 20, perout := x.info.getLsbD 21
      version := x.version, skewSource := x.info.getLsbD 23
      internal := x.internal, bins
      calibrates := fun i => (ch i).getLsbD 16
      channelsOK := by have := h.1; simp only [check,decide_eq_true_eq] at this; omega
      depthOK := by have := h.1; simp only [check,decide_eq_true_eq] at this; omega
      refsOK := by have := h.1; simp only [check,decide_eq_true_eq] at this; omega
      freqOK := by
        have := h.1; simp only [check,decide_eq_true_eq] at this
        intro e; rw [e] at this; simp at this
      binsOK := by intro i b; have := h.2.2 ⟨i,b⟩; simp only at this; omega }
  else none

theorem accepted {x ch d} (ok : describeBins x ch = some d) :
    check x ∧ d.channels = x.channels ∧ d.depth = 2^x.depthBits ∧
    d.falling = x.info.getLsbD 20 ∧ d.perout = x.info.getLsbD 21 ∧
    (∀ i, i < d.channels → d.bins i ≤ 128 ∧ d.bins i = ((ch i).extractLsb' 0 16).toNat) := by
  unfold describeBins at ok
  dsimp only at ok
  split at ok
  · rename_i h
    cases ok
    exact ⟨h.1,rfl,rfl,rfl,rfl,fun i b => ⟨(h.2.2 ⟨i,b⟩).2,rfl⟩⟩
  · contradiction

theorem dimensions {d : Device} {s : State} {size x}
    (ok : describeBins (header d s size) (fun i => (read d (select d s i) CHINFO).1) = some x) :
    x.channels = d.channels ∧ x.depth = d.depth ∧
    (∀ i, i < x.channels → x.bins i = d.bins i ∧ x.bins i ≤ 128) := by
  obtain ⟨_,n,depth,_,_,b⟩ := accepted ok
  have eq := n.trans d.sizes.1
  exact ⟨eq,depth.trans d.sizes.2,fun i h =>
    ⟨(b i h).2.trans (channel_info d s i (eq ▸ h)).2,(b i h).1⟩⟩

def initial (tables : Nat → List Nat) : Shared :=
  {cfg := ⟨0,0,fun _ => 0,fun _ => 0⟩, tables}

/-- At CLEAR the divider and clock setup have left both masks off.
The readback must be healthy, so there is no reset between acceptance
and publication. The hardware CAL channel is a five-bit field. -/
structure Clear (d : Device) (s t : State) where
  accept : State
  before : During d s accept
  off : accept.enable = 0 ∧ accept.falling = 0
  field : accept.cal.channel < 32
  after : During d (write d accept CLEAR 1).2 t
  ok : readStatus d t

theorem start {d : Device} {s t : State} (clear : Clear d s t)
    (tables : Nat → List Nat) (period : Nat) :
    Store d s CLEAR 1 STATUS t ∧ t.resetSeen = false ∧
    History d period t (initial tables) none := by
  obtain ⟨a,g,masks,field,f,ok⟩ := clear
  have steps : Steps d (issue ⟨s,[]⟩ CLEAR 1) ⟨t,[]⟩ :=
    .wait g (.accept (.wait f (.stop _)))
  have boot := History.init (d := d) (period := period) a field (initial tables) rfl rfl rfl rfl
  have same : disable d a = a := by
    rw [disable_masks]
    cases a; simp only [State.mk.injEq] at *; grind
  rw [same] at boot
  exact ⟨Load.reply steps,(During.healthy (d := d) (.stop t) ok).1,.next boot (.hardware f)⟩

theorem possible (d : Device) (s : State) (field : s.cal.channel < 32)
    (good : readStatus d (write d (disable d s) CLEAR 1).2) :
    Nonempty (Clear d (disable d s) (write d (disable d s) CLEAR 1).2) :=
  ⟨⟨_,.stop _,by rw [disable_masks]; exact ⟨rfl,rfl⟩,
     by rw [disable_masks]; exact field,.stop _,good⟩⟩

end TsSpec.Driver.Probe
