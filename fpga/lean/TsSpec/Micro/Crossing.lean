import TsSpec.Micro.Progress
import TsSpec.Micro.Epoch

/-! An adversary may make the asynchronous first stage observe its
previous value. The second stage is timed in the receiving domain.
Safety of a toggle doesn't require a bound on the delay. For progress
a stable input must be taken by the second receiving edge. -/
namespace TsSpec.Micro.Crossing

def receive (s : Sync Bool) (edge late input : Bool) : Sync Bool :=
  if edge then s.push (bif late then s.first else input) else s

theorem settle (s : Sync Bool) (x a b c : Bool) (bounded : a → !b) :
    (receive (receive (receive s true a x) true b x) true c x).last = x := by
  simp only [receive, Sync.push, ite_true]
  bv_decide

/-- Separate decisions at different crossing sites, even on coincident edges. -/
structure Delay where
  outward : Bool
  returning : Bool

def capture (c : Capture.State) (e : Edges) (i : Capture.Input) (d : Delay) :=
  {Capture.step c e i with
    wireReq := receive c.wireReq e.sys d.outward c.request
    ack := receive c.ack e.fast d.returning i.ack}

theorem ideal (c : Capture.State) (e : Edges) (i : Capture.Input) :
    capture c e i ⟨false,false⟩ = Capture.step c e i := rfl

def accepted (c : Capture.State) (e : Edges) (i : Capture.Input) :=
  e.fast && Capture.selected c i && Capture.free c

def granted (c : Capture.State) (e : Edges) (i : Capture.Input) (take : Bool) :=
  e.sys && take && (c.wireReq.last != i.ack)

/-- Conservation of the single holding slot with arbitrary delays.
A grant requires a real unconsumed request. No overwrite or double
grant is possible, even when the two clocks coincide. -/
theorem transfer (c : Capture.State) (e : Edges) (i : Capture.Input)
    (d : Delay) (take : Bool) (order : Path.ordered c i.ack) :
    let t := capture c e i d
    let ack := bif e.sys && take then c.wireReq.last else i.ack
    Path.ordered t ack ∧
    (accepted c e i → c.request = i.ack ∧ t.data = i.bin ++ i.tick ∧ t.edge = i.fall) ∧
    (granted c e i take → c.request ≠ i.ack) ∧
    (c.request ≠ i.ack → t.edge = c.edge ∧ t.data = c.data) ∧
    (t.request != ack) = (accepted c e i || ((c.request != i.ack) && !granted c e i take)) := by
  simp only [capture, Capture.step, receive, accepted, granted, Path.ordered, Capture.free,
    Sync.push, apply_ite Sync.first, apply_ite Sync.last] at *
  grind (splits := 18)

def snapshot (s : Snapshot.State) (e : Edges) (i : Snapshot.Input) (d : Delay) :=
  {Snapshot.step s e i with
    toFast := receive s.toFast e.fast d.outward s.request
    toSys := receive s.toSys e.sys d.returning s.ack}

theorem ideal_now (s : Snapshot.State) (e : Edges) (i : Snapshot.Input) :
    snapshot s e i ⟨false,false⟩ = Snapshot.step s e i := rfl

def ordered (s : Snapshot.State) :=
  (s.toFast.last = s.request → s.toFast.first = s.request) ∧
  (s.ack = s.request → s.toFast.last = s.request) ∧
  (s.toSys.first = s.request → s.ack = s.request) ∧
  (s.toSys.last = s.request → s.toSys.first = s.request)

theorem configured (s : Snapshot.State) (init : Snapshot.initial s) : ordered s := by
  unfold Snapshot.initial at init
  unfold ordered
  bv_decide

theorem preserve (s : Snapshot.State) (e : Edges) (i : Snapshot.Input)
    (d : Delay) (order : ordered s) :
    ordered (snapshot s e i d) := by
  simp only [ordered, snapshot, Snapshot.step, receive, Sync.push, apply_ite Sync.first,
    apply_ite Sync.last] at *
  bv_decide

/-- A pending request is either waiting for a new sample, or carries
a sample no earlier than the idle boundary. Late replies from an
expired request cannot satisfy this invariant for a new request. -/
def Fresh (s : Snapshot.State) (boundary : Nat) :=
  ordered s ∧ (s.busy → s.ack = s.request → boundary ≤ s.sample.toNat)

theorem fresh_step (s : Snapshot.State) (e : Edges) (i : Snapshot.Input)
    (d : Delay) (n : Nat) (ok : Fresh s n) (time : e.fast → n ≤ i.tick.toNat) :
    Fresh (snapshot s e i d) n := by
  refine ⟨preserve s e i d ok.1, ?_⟩
  by_cases cap : (e.fast && s.toFast.last != s.ack) = true
  · have f := time (Bool.and_eq_true_iff.mp cap).1
    simp only [snapshot, Snapshot.step, cap, ite_true]
    exact fun _ _ => f
  · have h : (snapshot s e i d).busy → (snapshot s e i d).ack =
        (snapshot s e i d).request → s.busy ∧ s.ack = s.request := by
      have o := ok.1
      simp only [ordered, snapshot, Snapshot.step] at o ⊢
      bv_decide
    intro busy ack
    have old := h busy ack
    simp only [snapshot, Snapshot.step, cap]
    exact ok.2 old.1 old.2

theorem fresh_reply (s : Snapshot.State) (n : Nat) (ok : Fresh s n)
    (done : Snapshot.done s) : n ≤ s.sample.toNat := by
  have a := ok.1
  have same : s.ack = s.request := by
    unfold ordered at a
    unfold Snapshot.done at done
    bv_decide
  exact ok.2 (Bool.and_eq_true_iff.mp done).1 same

def waiting (s : Snapshot.State) : List (Edges × Snapshot.Input × Delay) → Prop
  | [] => True
  | (e,i,d) :: xs => i.resetN ∧ Snapshot.stall s i ∧ waiting (snapshot s e i d) xs

theorem timed (c : Progress.Clocks) (s : Snapshot.State) :
    Bus.Job.snapshot.Progress (waiting s) fun xs =>
      ((xs.filter fun x => x.1.sys).length + 1) * c.sys := by
  have bound (xs : List (Edges × Snapshot.Input × Delay)) (pending : waiting s xs) :
      (xs.filter fun x => x.1.sys).length ≤ 256 - s.elapsed.toNat := by
    induction xs generalizing s with
    | nil => simp
    | cons x xs ih =>
      obtain ⟨e,i,d⟩ := x
      obtain ⟨run, wait, rest⟩ := pending
      have next := ih _ rest
      have lim : s.elapsed.toNat < 256 := by
        have small : s.elapsed < 256#9 := by
          simp [Snapshot.stall, Snapshot.expired] at wait
          exact wait.2
        exact small
      cases edge : e.sys <;>
        simp [List.filter, snapshot, Snapshot.step, edge, run, wait, BitVec.toNat_add] at next ⊢ <;>
        omega
  intro xs pending
  have h := bound xs pending
  exact Nat.le_trans (Nat.mul_le_mul (show _ ≤ 257 by omega) c.system) (by decide)

/-- A freshly launched toggle crosses on fast edge two or three.
The third or fourth edge then captures the tick. No assumption about
tick equality or the earlier value of the sample register is needed. -/
theorem sample_bound (s : Snapshot.State) (a b c f : Snapshot.Input) (w x y z : Delay)
    (held : s.toFast = ⟨s.ack, s.ack⟩) (issued : s.request ≠ s.ack)
    (bounded : w.outward → !x.outward) :
    let u := snapshot (snapshot s fast a w) fast b x
    let v := snapshot (snapshot u fast c y) fast f z
    v.ack = s.request ∧ v.sample = (bif w.outward then f.tick else c.tick) := by
  simp only [snapshot, Snapshot.step, fast, held, receive, Sync.push, ite_true,
    Bool.false_eq_true, ite_false]
  bv_decide

theorem reply_bound (s : Snapshot.State) (i : Snapshot.Input) (a b c : Delay)
    (ack : s.ack = s.request) (busy : s.busy) (behind : s.toSys = ⟨!s.ack,!s.ack⟩)
    (time : s.elapsed < 253#9) (rd : i.read) (live : i.resetN)
    (bounded : a.returning → !b.returning) :
    let u := snapshot (snapshot s sys i a) sys i b
    let v := snapshot u sys i c
    (Snapshot.done u || Snapshot.done v) ∧
      (if Snapshot.done u then Snapshot.low u else Snapshot.low v) =
        s.sample.extractLsb' 0 32 := by
  simp only [snapshot, Snapshot.step, sys, Snapshot.done, Snapshot.stall, Snapshot.expired,
    Snapshot.low, receive, Sync.push, behind, ack, busy, rd, live, ite_true, Bool.false_eq_true,
    ite_false, Bool.false_and]
  bv_decide

/-- An accepted in-time NOW_LO at the composed bus carries exactly this
tick. This discharges the clock premise of Driver.Change.success. -/
theorem clock (s : System.State) (h : System.History) (a : System.Access) (n : Nat)
    (fresh : Fresh s.snap n) (rd : a.read Registers.NOW_LO) (accepted : System.accepted s a)
    (ok : (System.response s h a).elapsed < Bus.Job.snapshot.limit) :
    n ≤ (System.response s h a).tick.toNat := by
  have notLate : Snapshot.expired s.snap = false := by
    cases ex : Snapshot.expired s.snap <;> simp [System.response, ex, Bus.Job.limit] at ok ⊢
  apply fresh_reply _ n fresh
  simp [System.accepted, Snapshot.stall, System.snapIn, rd, notLate] at accepted
  exact accepted

end TsSpec.Micro.Crossing
