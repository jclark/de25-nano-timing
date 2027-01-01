import TsSpec.Event

/-!
# MCTC 0.3 layout (interface.md)

Byte offsets and access modes. The raw FIFO uses a bin. The public
EVT port substitutes its calibrated fraction at pop.
-/

namespace TsSpec.Registers

inductive Access where
  | ro | wo | rw
  deriving DecidableEq

structure Register where
  name : String
  offset : Nat
  access : Access

@[match_pattern] def ID : Nat := 0x00
@[match_pattern] def INFO : Nat := 0x04
@[match_pattern] def FREQ : Nat := 0x08
@[match_pattern] def STATUS : Nat := 0x0c
@[match_pattern] def CTRL : Nat := 0x10
@[match_pattern] def CLEAR : Nat := 0x14
@[match_pattern] def ENABLE : Nat := 0x18
@[match_pattern] def INTERNAL : Nat := 0x1c
@[match_pattern] def NOW_LO : Nat := 0x20
@[match_pattern] def NOW_HI : Nat := 0x24
@[match_pattern] def EVT : Nat := 0x28
@[match_pattern] def EVT_LO : Nat := 0x2c
@[match_pattern] def EVT_HI : Nat := 0x30
@[match_pattern] def CLKSEL : Nat := 0x34
@[match_pattern] def REFOK : Nat := 0x38
@[match_pattern] def FALLING : Nat := 0x3c
@[match_pattern] def MISSED : Nat := 0x40
@[match_pattern] def REFINFO : Nat := 0x60
@[match_pattern] def REFFREQ : Nat := 0x64
@[match_pattern] def DIVMASK : Nat := 0x68
@[match_pattern] def PEROUT : Nat := 0x6c
@[match_pattern] def TARGET_LO : Nat := 0x70
@[match_pattern] def TARGET_HI : Nat := 0x74
@[match_pattern] def WIDTH_LO : Nat := 0x78
@[match_pattern] def WIDTH_HI : Nat := 0x7c
@[match_pattern] def VERSION : Nat := 0x80
@[match_pattern] def IDLE : Nat := 0x84
@[match_pattern] def UNCERTAIN : Nat := 0x88
@[match_pattern] def CHSEL : Nat := 0x8c
@[match_pattern] def CHINFO : Nat := 0x90
@[match_pattern] def DIV : Nat := 0x94
@[match_pattern] def CAL : Nat := 0x98
@[match_pattern] def CALBIN : Nat := 0x9c
@[match_pattern] def CAL_COUNT : Nat := 0xa0

@[match_pattern] def CAL_LO : Nat := 0xa4
@[match_pattern] def CAL_HI : Nat := 0xa8
@[match_pattern] def CAL_NAME0 : Nat := 0xac
@[match_pattern] def CAL_NAME1 : Nat := 0xb0
@[match_pattern] def CAL_NAME2 : Nat := 0xb4
@[match_pattern] def CAL_NAME3 : Nat := 0xb8

@[match_pattern] def SKEW : Nat := 0xbc

def rawLayout : List Register :=
  [⟨"ID", ID, .ro⟩,
   ⟨"INFO", INFO, .ro⟩,
   ⟨"FREQ", FREQ, .ro⟩,
   ⟨"STATUS", STATUS, .ro⟩,
   ⟨"CTRL", CTRL, .rw⟩,
   ⟨"CLEAR", CLEAR, .wo⟩,
   ⟨"ENABLE", ENABLE, .rw⟩,
   ⟨"INTERNAL", INTERNAL, .ro⟩,
   ⟨"NOW_LO", NOW_LO, .ro⟩,
   ⟨"NOW_HI", NOW_HI, .ro⟩,
   ⟨"EVT", EVT, .ro⟩,
   ⟨"EVT_LO", EVT_LO, .ro⟩,
   ⟨"EVT_HI", EVT_HI, .ro⟩,
   ⟨"CLKSEL", CLKSEL, .rw⟩,
   ⟨"REFOK", REFOK, .ro⟩,
   ⟨"FALLING", FALLING, .rw⟩] ++
  (List.range 8).map (fun i => ⟨"MISSED" ++ toString i, MISSED + 4*i, .ro⟩) ++
  [⟨"REFINFO", REFINFO, .ro⟩,
   ⟨"REFFREQ", REFFREQ, .ro⟩,
   ⟨"DIVMASK", DIVMASK, .ro⟩,
   ⟨"PEROUT", PEROUT, .rw⟩,
   ⟨"TARGET_LO", TARGET_LO, .rw⟩,
   ⟨"TARGET_HI", TARGET_HI, .rw⟩,
   ⟨"WIDTH_LO", WIDTH_LO, .rw⟩,
   ⟨"WIDTH_HI", WIDTH_HI, .rw⟩,
   ⟨"VERSION", VERSION, .ro⟩,
   ⟨"IDLE", IDLE, .ro⟩,
   ⟨"UNCERTAIN", UNCERTAIN, .ro⟩,
   ⟨"CHSEL", CHSEL, .rw⟩,
   ⟨"CHINFO", CHINFO, .ro⟩,
   ⟨"DIV", DIV, .rw⟩,
   ⟨"CAL", CAL, .rw⟩,
   ⟨"CALBIN", CALBIN, .rw⟩,
   ⟨"CAL_COUNT", CAL_COUNT, .ro⟩]

def layout := rawLayout ++
  [
   ⟨"CAL_LO", CAL_LO, .rw⟩,
   ⟨"CAL_HI", CAL_HI, .rw⟩,
   ⟨"CAL_NAME0", CAL_NAME0, .ro⟩,
   ⟨"CAL_NAME1", CAL_NAME1, .ro⟩,
   ⟨"CAL_NAME2", CAL_NAME2, .ro⟩,
   ⟨"CAL_NAME3", CAL_NAME3, .ro⟩,
   ⟨"SKEW", SKEW, .rw⟩]

/-- Every register occupies one distinct aligned word in the 256-byte block. -/
theorem offsets : layout.map Register.offset = (List.range 48).map (4 * ·) := by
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

theorem header (h : Header) (ch : h.channel < 32) (bin : h.bin < 65536) :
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
