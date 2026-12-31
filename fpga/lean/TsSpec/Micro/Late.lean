import TsSpec.Late
import TsSpec.Micro.Interface

/-! The two-channel public port. Relate both sides of the publication
edge to the driver view, starting with agreement at START acceptance. -/
namespace TsSpec.Micro.Public
open Driver Engine Registers

/-- The transaction's histogram is an observation of four 19-bit
counters. Reassembling the public CAL_COUNT words loses no bits. -/
private theorem histogram_eq (t : State) (c : Bus.Calibration)
    (same : ∀ j : K, c.counts j.toNat =
      BitVec.ofNat 32 (((source t).hist[j.toNat]?).getD 0)) :
    Driver.histogram c 4 = (source t).hist := by
  have eq (j : K) : (c.counts j.toNat).toNat = ((source t).count j).toNat := by
    have atBin : ((source t).hist[j.toNat]?).getD 0 = ((source t).count j).toNat := by
      rcases four j with rfl|rfl|rfl|rfl <;> rfl
    rw [same,atBin,BitVec.toNat_ofNat,Nat.mod_eq_of_lt (by have := ((source t).count j).isLt; omega)]
  change [(c.counts (0#2).toNat).toNat,(c.counts (1#2).toNat).toNat,
    (c.counts (2#2).toNat).toNat,(c.counts (3#2).toNat).toNat] = _
  rw [eq,eq,eq,eq]
  rfl

def Rows (m : Shared) (s : State) := ∀ j, j < 2 → m.tables j = (config s).active j

/-- An accepted EVT at this state, possibly on the last busy edge. -/
def Reads (m : Shared) (s : State) :=
  ∀ (src : Integrated.Sources) (h : System.History) (i : Input) (f : Bool),
    Invariant s src → i.resetN → i.a.wr = false → i.active →
    System.accepted (Integrated.shared s.raw) i.a → i.a.sel EVT →
    ∀ r, result (step s ⟨f,true⟩ i) r = (CalPort.pop System.device (bus s h) m.port).1

theorem Rows.read {m s} (rows : Rows m s) : Reads m s := by
  intro src h i f inv reset rd active ready evt r
  rw [Public.read s src h i f inv reset rd active ready r,reply,ite_eq_left evt]
  exact eventWord_rows s h m.port rows

private theorem During.join {s p t : State} (before : During s p) (after : During p t) :
    During s t := by
  induction after with
  | refl => exact before
  | edge u e j _ r busy ih => exact .edge u e j ih r busy

/-- The clocked trace runs to the first idle edge, with the driver's
timeout at a busy state before that edge. Only CAL is synchronized
between projections. Public counts are relevant only on DONE. -/
theorem late (s : State) (i : Input) (f : Bool) (h : System.History)
    (v : Valid s) (run : i.resetN) (accepted : go s.eng (table s i))
    {k : Nat} (cmd : i.a.value = startWord k) {b : Boundary}
    (owner : Late.Returned System.device (bus s h) k b)
    (initial : Rows b.ram s)
    {p t : State} (first : (step s ⟨f,true⟩ i).eng.c.phase ≠ 0)
    (before : During (step s ⟨f,true⟩ i) p)
    (after : During p t) (a : Input) (g : Bool) (reset : a.resetN)
    (last : (step t ⟨g,true⟩ a).eng.c.phase = 0)
    {u : Bus.State} (gap : Driver.During System.device b.hw u) (clean : u.resetSeen = false)
    (busy : u.cal.busy = CalControl.busy (step t ⟨g,true⟩ a).eng.c)
    (done : u.cal.done = (step t ⟨g,true⟩ a).eng.c.done)
    (words : u.cal.done → ∀ j : K, u.cal.counts j.toNat = count (step t ⟨g,true⟩ a) j.toNat) :
    let z := step t ⟨g,true⟩ a
    let live := (table t a).ready
    let next := Late.settled System.device (bus s h) k b u (observation t) live
    Late.Completion System.device (bus s h) k b u (observation t) live ∧
    Calibrated System.device next ∧ Rows b.ram p ∧ Rows b.ram t ∧ Rows next.ram z ∧
    CalControl.busy p.eng.c = b.hw.cal.busy ∧ p.eng.c.channel.toNat = b.hw.cal.channel ∧
    Reads b.ram t ∧ Reads next.ram z := by
  have start := (begin_command v run accepted f).resolve_right (fun x => first x.1.1)
  obtain ⟨vp,pp⟩ := before.carry (valid_next v run f) start
  obtain ⟨_,pt⟩ := after.carry vp pp
  have whole := before.join after
  have trace := Completion.last t a g first whole reset last
  obtain ⟨_,_,flag,_,_,rows⟩ := transaction s i f h v run accepted trace
  rw [cmd] at flag rows
  obtain ⟨_,_,flag₁,rows₁,_⟩ := Late.command owner.accepted (config s) (observation t) (table t a).ready
  obtain ⟨_,_,flag₂,rows₂,_⟩ := Late.command owner.accepted b.ram.port (observation t) (table t a).ready
  have small : k < 2 := by
    have cap := owner.accepted
    simp only [Bus.State.canStart,Bus.Device.canCal,Bool.and_eq_true,decide_eq_true_eq] at cap
    exact cap.1.2.1
  have closed : Late.Completion System.device (bus s h) k b u (observation t) (table t a).ready := by
    refine ⟨owner,gap,clean,by simp [busy,CalControl.busy,last],
      done.trans (flag.trans (flag₁.trans flag₂.symm)),?_⟩
    intro yes
    have picked := (done.trans (flag.trans flag₁)).symm.trans yes
    have obs : observation t = some (source t).hist := by
      unfold observation at picked ⊢
      split
      · rfl
      · rename_i no
        rw [ite_eq_right no] at picked
        simp [Late.choice] at picked
    rw [obs]
    apply congrArg some
    symm
    apply histogram_eq
    intro j
    have readout := counts s i f h v run accepted trace j
    dsimp only at readout
    rw [cmd,← flag,← done,ite_eq_left yes] at readout
    rw [words yes j,readout]
    have ok := accepted
    rw [acceptance s i h,cmd] at ok
    have law := (Bool.and_eq_true_iff.mp ok).2
    unfold legal at law
    simp only [CalPort.execute,law,ite_true]
    simp only [(Late.bits (k := k) (by omega)).1,obs,Option.getD_some]
    rfl
  have prior : Rows b.ram p := fun j lt => (initial j lt).trans (congrFun pp.rows j).symm
  have old : Rows b.ram t := fun j lt => (initial j lt).trans (congrFun pt.rows j).symm
  have new : Rows (Late.settled System.device (bus s h) k b u (observation t)
      (table t a).ready).ram (step t ⟨g,true⟩ a) := by
    intro j lt
    simp only [Late.settled,rows₂,rows j lt,rows₁]
    rw [show b.ram.port.active k = _ from initial k small,
      show b.ram.port.active j = _ from initial j lt]
  refine ⟨closed,closed.result.1,prior,old,new,?_,?_,old.read,new.read⟩
  · rw [owner.busy]
    exact bne_iff_ne.mpr pp.busy
  · rw [owner.channel,pp.ch,cmd]
    exact (Late.bits (k := k) (by omega)).2.2

end TsSpec.Micro.Public
