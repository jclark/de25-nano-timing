import TsSpec.Event

/-!
# Proposed MCTC 1.0 layout (interface.md)

Byte offsets and access modes. The driver must still check the channel
and bin against the device description before using an event.
-/

namespace TsSpec.Registers

inductive Access where
  | ro | wo | rw
  deriving DecidableEq

structure Register where
  name : String
  offset : Nat
  access : Access

def layout : List Register :=
  [⟨"ID", 0x00, .ro⟩, ⟨"INFO", 0x04, .ro⟩,
   ⟨"FREQ", 0x08, .ro⟩, ⟨"STATUS", 0x0c, .ro⟩,
   ⟨"CTRL", 0x10, .rw⟩, ⟨"CLEAR", 0x14, .wo⟩,
   ⟨"ENABLE", 0x18, .rw⟩, ⟨"INTERNAL", 0x1c, .ro⟩,
   ⟨"NOW_LO", 0x20, .ro⟩, ⟨"NOW_HI", 0x24, .ro⟩,
   ⟨"EVT", 0x28, .ro⟩, ⟨"EVT_LO", 0x2c, .ro⟩,
   ⟨"EVT_HI", 0x30, .ro⟩, ⟨"CLKSEL", 0x34, .rw⟩,
   ⟨"REFOK", 0x38, .ro⟩, ⟨"FALLING", 0x3c, .rw⟩] ++
  (List.range 8).map (fun i => ⟨"MISSED" ++ toString i, 0x40 + 4*i, .ro⟩) ++
  [⟨"REFINFO", 0x60, .ro⟩, ⟨"REFFREQ", 0x64, .ro⟩,
   ⟨"DIVMASK", 0x68, .ro⟩, ⟨"PEROUT", 0x6c, .rw⟩,
   ⟨"TARGET_LO", 0x70, .rw⟩, ⟨"TARGET_HI", 0x74, .rw⟩,
   ⟨"WIDTH_LO", 0x78, .rw⟩, ⟨"WIDTH_HI", 0x7c, .rw⟩,
   ⟨"VERSION", 0x80, .ro⟩, ⟨"IDLE", 0x84, .ro⟩,
   ⟨"UNCERTAIN", 0x88, .ro⟩, ⟨"CHSEL", 0x8c, .rw⟩,
   ⟨"CHINFO", 0x90, .ro⟩, ⟨"DIV", 0x94, .rw⟩,
   ⟨"CAL", 0x98, .rw⟩, ⟨"CALBIN", 0x9c, .rw⟩,
   ⟨"CAL_COUNT", 0xa0, .ro⟩]

/-- Every register occupies one distinct aligned word in the 256-byte block. -/
theorem offsets : layout.map Register.offset = (List.range 41).map (4 * ·) := by
  decide

theorem fits : ∀ r ∈ layout, r.offset % 4 = 0 ∧ r.offset + 4 ≤ 256 := by
  decide

theorem distinct : (layout.map Register.offset).Nodup := by
  rw [offsets]
  decide

open TsSpec.Event

/-- Hardware packs the result of evt. Bits 29 through 24 are reserved. -/
def pack : Option Header → BitVec 32
  | none => 0
  | some h =>
    1#1 ++ BitVec.ofBool h.falling ++ 0#6 ++
      BitVec.ofNat 8 h.channel ++ BitVec.ofNat 16 h.bin

/-- Software tests valid, then extracts the fields independently. -/
def unpack (w : BitVec 32) : Option Header :=
  if w.getLsbD 31 then
    some ⟨(w.extractLsb' 16 8).toNat, w.getLsbD 30, (w.extractLsb' 0 16).toNat⟩
  else none

theorem empty : unpack (pack none) = none := by decide

private theorem fields (c : BitVec 8) (f : Bool) (b : BitVec 16) :
    let w := 1#1 ++ BitVec.ofBool f ++ 0#6 ++ c ++ b
    w.getLsbD 31 = true ∧ w.extractLsb' 16 8 = c ∧
      w.getLsbD 30 = f ∧ w.extractLsb' 0 16 = b := by
  bv_decide

theorem header (h : Header) (ch : h.channel < 32) (bin : h.bin < 65535) :
    unpack (pack (some h)) = some h := by
  cases h with
  | mk c f b =>
    simp only at ch bin
    have hc : c < 2 ^ 8 := by omega
    have hb : b < 2 ^ 16 := by omega
    have ⟨valid, chan, edge, idx⟩ := fields (BitVec.ofNat 8 c) f (BitVec.ofNat 16 b)
    simp only [pack, unpack, valid, chan, edge, idx, ite_true, BitVec.toNat_ofNat,
      Nat.mod_eq_of_lt hc, Nat.mod_eq_of_lt hb]

end TsSpec.Registers
