import TsSpec.Service

namespace TsSpec.Driver.Output
open Bus Registers Memory

variable {d : Device} {s t a b : State} {o : Nat} {w : Word}

def dataPort (o : Nat) := o = TARGET_LO ∨ o = TARGET_HI ∨ o = WIDTH_LO ∨ o = WIDTH_HI

/-- Only the idle phase and the four data words matter to a subsequent
programming access. PEND, count and output level may move independently. -/
structure Image (s t : State) : Prop where
  idle : s.pulse.phase = .idle
  target : s.pulse.target = t.pulse.target
  width : s.pulse.width = t.pulse.width

theorem Image.wait (h : Image s t) (g : During d s a) (clean : a.resetSeen = false) :
    Image a t := by
  obtain ⟨_,quiet,target,width⟩ := gap g clean
  exact ⟨(quiet h.idle).1,target.trans h.target,width.trans h.width⟩

theorem dataReset (port : dataPort o) :
    (write d s o w).2.resetSeen = s.resetSeen := by
  rcases port with rfl|rfl|rfl|rfl <;>
    simp [write,controls,update,program,TARGET_LO,TARGET_HI,WIDTH_LO,WIDTH_HI,PEROUT,
      CTRL,CLEAR,ENABLE,CLKSEL,FALLING,CHSEL,DIV,CAL,CALBIN] <;>
    repeat' first | rfl | split

theorem Image.store (h : Image s t) (idle : t.pulse.phase = .idle) (port : dataPort o)
    (cap : d.perout) (post : Store d s o w STATUS a) (clean : a.resetSeen = false) :
    s.resetSeen = false ∧ Image a (write d t o w).2 := by
  obtain ⟨b,x,y⟩ := post.split (by decide) (by decide)
  have reset : b.resetSeen = false := by
    have r := (y.keeps clean).1
    rwa [dataReset port] at r
  have img := h.wait x reset
  refine ⟨(x.keeps reset).1,Image.wait ?_ y clean⟩
  rcases port with rfl|rfl|rfl|rfl <;> constructor <;>
    simp [write,controls,update,program,cap,img.idle,idle,img.target,img.width,
      TARGET_LO,TARGET_HI,WIDTH_LO,WIDTH_HI,PEROUT,CTRL,CLEAR,ENABLE,CLKSEL,
      FALLING,CHSEL,DIV,CAL,CALBIN]

/-- Target and width are little-endian pairs. The last readback is
PEROUT, so the observed status belongs to this arm or a later state. -/
structure Program (d : Device) (s t : State) (target width : Ticks) where
  lo : State
  hi : State
  short : State
  full : State
  targetLo : Store d s TARGET_LO (target.extractLsb' 0 32) STATUS lo
  targetHi : Store d lo TARGET_HI (target.extractLsb' 32 32) STATUS hi
  widthLo : Store d hi WIDTH_LO (width.extractLsb' 0 32) STATUS short
  widthHi : Store d short WIDTH_HI (width.extractLsb' 32 32) STATUS full
  arm : Store d full PEROUT 0x23 PEROUT t

theorem beforeStore (port : dataPort o) (post : Store d s o w STATUS a)
    (clean : a.resetSeen = false) : s.resetSeen = false := by
  obtain ⟨b,x,y⟩ := post.split (by decide) (by decide)
  apply (x.keeps _).1
  have r := (y.keeps clean).1
  rwa [dataReset port] at r

theorem Program.data {target width} (p : Program d s t target width) (cap : d.perout)
    (idle : s.pulse.phase = .idle) (clean : p.full.resetSeen = false) :
    p.full.pulse.phase = .idle ∧ p.full.pulse.target = target ∧ p.full.pulse.width = width := by
  have c := beforeStore (by simp [dataPort]) p.widthHi clean
  have h := beforeStore (by simp [dataPort]) p.widthLo c
  have l := beforeStore (by simp [dataPort]) p.targetHi h
  have first := ((show Image s s from ⟨idle,rfl,rfl⟩).store idle
    (by simp [dataPort]) cap p.targetLo l).2
  have second := (first.store (by
    simp [write,controls,update,program,cap,idle,TARGET_LO,PEROUT,CTRL,CLEAR,ENABLE,
      CLKSEL,FALLING,CHSEL,DIV,CAL,CALBIN]) (by simp [dataPort]) cap p.targetHi h).2
  have third := (second.store (by
    simp [write,controls,update,program,cap,idle,TARGET_LO,TARGET_HI,PEROUT,CTRL,CLEAR,ENABLE,
      CLKSEL,FALLING,CHSEL,DIV,CAL,CALBIN]) (by simp [dataPort]) cap p.widthLo c).2
  have fourth := (third.store (by
    simp [write,controls,update,program,cap,idle,TARGET_LO,TARGET_HI,WIDTH_LO,PEROUT,
      CTRL,CLEAR,ENABLE,CLKSEL,FALLING,CHSEL,DIV,CAL,CALBIN]) (by simp [dataPort]) cap p.widthHi clean).2
  change Image p.full (load d s target width) at fourth
  exact ⟨fourth.idle,fourth.target.trans (by rw [loaded cap idle]),
    fourth.width.trans (by rw [loaded cap idle])⟩

theorem Program.landed {target width} (p : Program d s t target width) (cap : d.perout)
    (idle : s.pulse.phase = .idle) (clean : t.resetSeen = false) :
    ∃ b, During d p.full b ∧ During d (write d b PEROUT 0x23).2 t ∧
    b.pulse.phase = .idle ∧ t.pulse.target = target ∧ t.pulse.width = width := by
  obtain ⟨b,g,h⟩ := p.arm.split (by decide) (by decide)
  have e := (h.keeps clean).1
  rw [command _ _ cap] at e
  obtain ⟨i,x,y⟩ := p.data cap idle (g.keeps e).1
  obtain ⟨_,quiet,bx,by'⟩ := gap g e
  obtain ⟨_,_,tx,ty⟩ := gap h clean
  rw [command _ _ cap] at tx ty
  refine ⟨b,g,h,(quiet i).1,tx.trans ?_,ty.trans ?_⟩ <;>
    simp [Bus.Output.command,(quiet i).1,bx,by',x,y] <;> split <;> simp_all

theorem dataFrame (port : dataPort o) (post : Store d s o w STATUS t) : Frame d s t := by
  obtain ⟨b,x,y⟩ := post.split (by decide) (by decide)
  refine (.trans (.gap x) (.trans ?_ (.gap y)))
  rcases port with rfl|rfl|rfl|rfl <;>
    simp [write,controls,update,program,TARGET_LO,TARGET_HI,WIDTH_LO,WIDTH_HI,PEROUT,
      CTRL,CLEAR,ENABLE,CLKSEL,FALLING,CHSEL,DIV,CAL,CALBIN] <;>
    repeat' first | exact .access rfl rfl rfl rfl rfl | split

theorem Program.frame {target width} (p : Program d s t target width) : Frame d s t := by
  obtain ⟨b,x,y⟩ := p.arm.split (by decide) (by decide)
  have h := (dataFrame (by simp [dataPort]) p.targetLo).trans
    ((dataFrame (by simp [dataPort]) p.targetHi).trans
      ((dataFrame (by simp [dataPort]) p.widthLo).trans (dataFrame (by simp [dataPort]) p.widthHi)))
  refine h.trans (.trans (.gap x) (.trans ?_ (.gap y)))
  cases cap : d.perout
  · simp [write,controls,update,cap]
    exact .gap (.stop _)
  · rw [command _ _ cap]
    exact .access rfl rfl rfl rfl rfl

end TsSpec.Driver.Output
