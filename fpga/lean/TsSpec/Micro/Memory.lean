import TsSpec.Micro.Calculation

namespace TsSpec.Micro.Engine
open Centers

def selected (s : Engine.State) := s.c.channel.getLsbD 0
def addr (ch bank : Bool) (k : K) := BitVec.ofBool ch ++ BitVec.ofBool bank ++ k
def cell (s : Engine.State) (ch bank : Bool) (k : K) := s.d.ram (addr ch bank k).toNat
def hidden (s : Engine.State) := cell s (selected s) (!lane s.b.active (selected s))
def visible (s : Engine.State) (ch : Bool) (k : K) :=
  bif lane s.b.custom ch then cell s ch (lane s.b.active ch) k else nominal (rom k)
def writeWord (s : Engine.State) :=
  s.d.center ++ (bif s.v.bits.getLsbD 16 then 65535#16 else s.v.bits.setWidth 16)

theorem sample (s : Engine.State) (i : Engine.Input) :
    read (Engine.step s i).d = visible s (reader (data s i)) (index (data s i)) := by
  change (bif lane s.b.custom (reader (data s i)) then lookup s.d (data s i)
    else nominal (rom (index (data s i)))) = _
  generalize h : data s i = a
  have ha : a.active = s.b.active := by rw [← h]; rfl
  unfold visible lookup cell
  rw [ha]
  cases reader a <;> simp only [lane,pick_eq,Bool.cond_true,Bool.cond_false] <;>
    cases s.b.active.getLsbD 0 <;> cases s.b.active.getLsbD 1 <;>
    rcases four (index a) with h|h|h|h <;> rw [h] <;> rfl

theorem write_cell (s : Engine.State) (i : Engine.Input) (ch b : Bool) (k : K) :
    cell (Engine.step s i) ch b k =
      if s.c.phase = 9 ∧ selected s = ch ∧ (!lane s.b.active ch) = b ∧ s.d.k = k
      then writeWord s else cell s ch b k := by
  have eq : addr (selected s) (!lane s.b.active (selected s)) s.d.k = addr ch b k ↔
      selected s = ch ∧ (!lane s.b.active ch) = b ∧ s.d.k = k := by
    unfold addr lane; bv_decide
  change (bif s.c.phase == 9 && addr (selected s) (!lane s.b.active (selected s)) s.d.k ==
    BitVec.ofNat 4 (addr ch b k).toNat then writeWord s else cell s ch b k) = _
  simp [BitVec.ofNat_toNat,Bool.cond_eq_ite,eq]

def pub (s : Engine.State) (i : Engine.Input) := CalControl.publish s.c (control s i)
def romSel (s : Engine.State) (i : Engine.Input) := CalControl.restore s.c (control s i)

theorem pointers (s : Engine.State) (i : Engine.Input) (ch : Bool) (rst : i.resetN)
    (lim : s.c.channel < 2) :
    lane (Engine.step s i).b.active ch =
      (if pub s i ∧ selected s = ch then !lane s.b.active ch else lane s.b.active ch) ∧
    lane (Engine.step s i).b.custom ch =
      (if romSel s i ∧ selected s = ch then false else
       if pub s i ∧ selected s = ch then true else lane s.b.custom ch) := by
  simp only [Engine.step,wires,Banks.step,Banks.mask,lane,sys,ite_true,pub,romSel,selected]
  bv_decide

theorem publication (s : Engine.State) (i : Engine.Input) (ch : Bool) (k : K)
    (rst : i.resetN) (lim : s.c.channel < 2) :
    visible (Engine.step s i) ch k =
      if romSel s i ∧ selected s = ch then nominal (rom k)
      else if pub s i ∧ selected s = ch then
        (if s.d.k = k then writeWord s else hidden s k)
      else visible s ch k := by
  obtain ⟨a,b⟩ := pointers s i ch rst lim
  unfold visible
  rw [a,b,write_cell]
  split
  · rfl
  · split
    · rename_i h
      have p : s.c.phase = 9 := by simpa [pub,CalControl.publish] using (Bool.and_eq_true _ _ |>.mp (Bool.and_eq_true _ _ |>.mp h.1).1).2
      simp [hidden,h.2,p]
    · simp

theorem private_step (s : Engine.State) (i : Engine.Input) (rst : i.resetN)
    (lim : s.c.channel < 2) (same : (Engine.step s i).c.channel = s.c.channel)
    (no : pub s i = false) (k : K) :
    hidden (Engine.step s i) k =
      if s.c.phase = 9 ∧ s.d.k = k then writeWord s else hidden s k := by
  have e : selected (Engine.step s i) = selected s := by simp [selected,same]
  unfold hidden
  rw [e,(pointers s i _ rst lim).1,write_cell]
  simp [no]

end TsSpec.Micro.Engine
