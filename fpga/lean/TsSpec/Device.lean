import TsSpec.Registers

/-! Immutable device capabilities. The bounds are checked once at discovery.
The event path uses the decoded sizes of this same device throughout. -/
namespace TsSpec.Bus
open TsSpec.Event

abbrev Word := BitVec 32

structure Device where
  channels : Nat
  logDepth : Nat
  freq : Word
  bins : Nat → Nat
  refs : Nat := 0
  falling : Bool := true
  perout : Bool := true
  version : Word := 2
  skewSource : Bool := false
  calibrates : Nat → Bool := fun _ => true
  divMask : Word := 0
  internal : Word := 0
  channelsOK : 1 ≤ channels ∧ channels ≤ 32
  depthOK : 1 ≤ logDepth ∧ logDepth ≤ 12
  freqOK : freq ≠ 0
  refsOK : refs ≤ 4 := by decide
  binsOK : ∀ i, i < channels → 1 ≤ bins i ∧ bins i ≤ 65535

namespace Device

def depth (d : Device) := 2 ^ d.logDepth

def mask (d : Device) : Word := BitVec.ofNat 32 (2^d.channels - 1)

def canCal (d : Device) (i : Nat) := decide (i < d.channels) && d.calibrates i

def info (d : Device) : Word :=
  0#8 ++ BitVec.ofBool d.skewSource ++ BitVec.ofBool ((List.range d.channels).any d.calibrates) ++
    BitVec.ofBool d.perout ++ BitVec.ofBool d.falling ++ BitVec.ofNat 4 d.refs ++
    BitVec.ofNat 8 d.logDepth ++ BitVec.ofNat 8 d.channels

def chinfo (d : Device) (i : Nat) : Word :=
  if i < d.channels then
    0#15 ++ BitVec.ofBool (d.calibrates i) ++ BitVec.ofNat 16 (d.bins i)
  else 0

def valid (d : Device) (e : Event) : Prop :=
  e.header.channel < d.channels ∧ e.header.bin < d.bins e.header.channel

private theorem fields (a : BitVec 16) (b c : BitVec 8) :
    (a ++ b ++ c).extractLsb' 0 8 = c ∧ (a ++ b ++ c).extractLsb' 8 8 = b := by
  bv_decide

theorem sizes (d : Device) :
    (d.info.extractLsb' 0 8).toNat = d.channels ∧
    2 ^ (d.info.extractLsb' 8 8).toNat = d.depth := by
  have ch := d.channelsOK
  have aw := d.depthOK
  unfold info depth
  rw [(fields _ _ _).1, (fields _ _ _).2]
  simp only [BitVec.toNat_ofNat, Nat.mod_eq_of_lt (show d.channels < 2^8 by omega),
    Nat.mod_eq_of_lt (show d.logDepth < 2^8 by omega), and_self]

theorem binCount (d : Device) (i : Nat) (h : i < d.channels) :
    ((d.chinfo i).extractLsb' 0 16).toNat = d.bins i := by
  have bounds := d.binsOK i h
  have low (a b : BitVec 16) : (a ++ b).extractLsb' 0 16 = b := by bv_decide
  simp only [chinfo, ite_eq_left h, low, BitVec.toNat_ofNat,
    Nat.mod_eq_of_lt (show d.bins i < 2^16 by omega)]

end Device
end TsSpec.Bus
