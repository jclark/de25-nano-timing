import TsSpec.Micro.Axi
import TsSpec.Micro.Progress

/-! Compose the adapter with the full-word ts model. The host uses
aligned addresses and all four write lanes. -/
namespace TsSpec.Micro.Axi
open Integrated Registers

def access (s : State) : System.Access :=
  ⟨((address s).extractLsb' 2 6).toFin, write s, s.data⟩

theorem aligned (s : State) (h : address s &&& 3 = 0) :
    (access s).address = address s := by
  change BitVec.ofNat 8 (4 * ((address s).extractLsb' 2 6).toNat) = address s
  exact (show ∀ a : BitVec 8, a &&& 3 = 0 →
    BitVec.ofNat 8 (4 * (a.extractLsb' 2 6).toNat) = a by decide) _ h

def words (s : State) :=
  (s.aw → s.wa &&& 3 = 0) ∧ (s.ar → s.ra &&& 3 = 0) ∧ (s.w → s.lanes = 15)

/-- Constrain only handshakes. Bus inputs in other cycles are arbitrary. -/
def full (s : State) (i : Host) :=
  ((i.aw && awready s i) → i.wa &&& 3 = 0) ∧
  ((i.ar && arready s i) → i.ra &&& 3 = 0) ∧
  ((i.w && wready s i) → i.lanes = 15)

theorem word_reset (s : State) (i : Input) (low : i.resetN = false) :
    words (step s sys i) := by
  simp [step, sys, words, low]

theorem word_step (s : State) (i : Input) (e : Edges)
    (ok : words s) (host : full s i.toHost) : words (step s e i) := by
  simp only [words, full, step] at *
  bv_decide

def drive (s : State) (p : System.Pins) (i : Host) : Integrated.Input :=
  ⟨p, access s, i.resetN, i.resetN && (read s || write s)⟩

def feedback (s : State) (u : Integrated.State) (i : Host) : Input :=
  ⟨i, i.resetN && read s && Snapshot.stall u.snap (System.snapIn u (access s)),
    u.reg.valid, u.reg.result⟩

def linked (s : State) (u : Integrated.State) :=
  legal s ∧ s.reading = u.reg.valid ∧
  (u.snap.busy → read s ∧ (access s).read NOW_LO)

theorem start (s : State) (u : Integrated.State) (p : System.Pins) (i : Host)
    (f : Bool) (low : i.resetN = false) :
    linked (step s sys (feedback s u i)) (Integrated.step u ⟨f,true⟩ (drive s p i)) := by
  refine ⟨(reset _ _ low).2, ?_, ?_⟩ <;>
    simp [step, feedback, sys, Integrated.step, drive, System.step, Snapshot.step,
      Fabric.step, low]

theorem follows (s : State) (u : Integrated.State) (p : System.Pins) (i : Host)
    (link : linked s u) (run : i.resetN)
    (ack : u.reg.received.last ≠ u.reg.done → u.reg.received.last = u.reg.request) :
    System.follows (shared u) (command (drive s p i)) := by
  refine ⟨ack, fun busy => ?_⟩
  have now := link.2.2 busy
  simpa [command,drive,run,now.1] using now.2

private theorem next_read (s : State) (u : Integrated.State) (p : System.Pins)
    (i : Host) (f : Bool) (link : linked s u) (run : i.resetN) :
    let t := Integrated.step u ⟨f,true⟩ (drive s p i)
    t.reg.valid = (read s && !(feedback s u i).stall) ∧
    (t.snap.busy → (feedback s u i).stall ∧ (access s).read NOW_LO) := by
  have busy := link.2.2
  cases r : read s <;> cases w : write s
  all_goals
    first
    | have no : u.snap.busy = false := by grind
      simp [Integrated.step, System.step, drive, command, noop, run, r, w,
        Fabric.step, System.wires, System.snapIn, Snapshot.step, Snapshot.stall, feedback,
        shared, no, access, System.Access.read]
    | skip
  all_goals
    simp only [Integrated.step, System.step, drive, command, run, r, w,
      Fabric.step, System.wires, System.snapIn, Snapshot.step, Snapshot.stall, feedback,
      shared, Bool.true_or, Bool.true_and, ite_true]
    simp only [access, System.Access.read, w] at busy ⊢
    unfold read at r
    bv_decide

theorem maintain (s : State) (u : Integrated.State) (p : System.Pins) (i : Host)
    (e : Edges) (link : linked s u) :
    linked (step s e (feedback s u i)) (Integrated.step u e (drive s p i)) := by
  obtain ⟨f,_|_⟩ := e
  · exact link
  cases run : i.resetN
  · exact start s u p i f run
  obtain ⟨v,b⟩ := next_read s u p i f link run
  refine ⟨preserves _ _ link.1, ?_, fun busy => ?_⟩
  · rw [v]
    simp [step,feedback,link.2.1,run]
  · obtain ⟨stall, now⟩ := b busy
    have rd : read s := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp stall).1).2
    obtain ⟨rd',eq⟩ := (held s (feedback s u i) run stall).1 rd
    refine ⟨rd', ?_⟩
    change (access (step s sys (feedback s u i))).read NOW_LO
    have nw := (Bool.and_eq_true_iff.mp rd').2
    simp at nw
    simp [System.Access.read, System.Access.sel, System.Access.offset, access, eq,
      nw] at now ⊢
    exact now.2

theorem invariant (s : State) (u : Integrated.State) (src : Sources) (h : System.History)
    (p : System.Pins) (i : Host) (e : Edges) (link : linked s u) (inv : Invariant u src)
    (ack : u.reg.received.last ≠ u.reg.done → u.reg.received.last = u.reg.request) :
    let d := drive s p i
    Invariant (Integrated.step u e d) (advance u src h d e) ∧
    linked (step s e (feedback s u i)) (Integrated.step u e d) :=
  ⟨preserves_on_reset _ _ _ _ _ inv ack (fun run => (follows s u p i link run ack).2),
    maintain s u p i e link⟩

/-- At each live edge the register transfer occurs exactly on acceptance.
Idle cycles and stalls take the autonomous hardware step in Cycle. -/
theorem cycle (s : State) (u : Integrated.State) (src : Sources) (h : System.History)
    (p : System.Pins) (i : Host) (f : Bool) (inv : Invariant u src) (run : i.resetN)
    (ok : words s) :
    let d := drive s p i
    Cycle u src h d f ∧
    (d.active → d.a.address = address s ∧ (d.a.wr → s.lanes = 15)) ∧
    (d.active && !Snapshot.stall (shared u).snap (System.snapIn (shared u) d.a)) =
      ((read s || write s) && !(feedback s u i).stall) := by
  refine ⟨Integrated.cycle _ _ _ _ _ inv run, ?_, ?_⟩
  · intro active
    have sel : read s || write s := (Bool.and_eq_true_iff.mp active).2
    refine ⟨aligned s ?_, ?_⟩
    · simp only [words, address, read, write] at *
      bv_decide
    · change write s → _
      simp only [write, words] at *
      bv_decide
  simp only [drive, shared, feedback, System.snapIn, Snapshot.stall, access, System.Access.read, run]
  bv_decide

/-- The only way a captured AR can lose arbitration is to a complete
write. MCTC never stalls a write, so that read owns the following edge. -/
theorem priority (s : State) (u : Integrated.State) (i : Host) (run : i.resetN)
    (pending : s.ar) (lost : read s = false) :
    write s ∧ !(feedback s u i).stall ∧ read (step s sys (feedback s u i)) := by
  simp only [step, sys, read, write, feedback, awready, arready, wready] at *
  bv_decide

/-- For a readback, the upstream bridge must already have supplied
both halves of a still-pending store by the AR handshake. Either the
store is accepted on this edge, or it owns the next register cycle.
With a partial pair alone the read may proceed. -/
theorem readback (s : State) (i : Input)
    (ar : i.ar && arready s i.toHost)
    (aw : s.aw || (i.aw && awready s i.toHost))
    (w : s.w || (i.w && wready s i.toHost)) :
    let t := step s sys i
    t.ar ∧ ((write s && !i.stall) || (write t && !read t)) := by
  simp only [step, sys, awready, wready, arready, read, write] at *
  bv_decide

theorem reply (s : State) (u : Integrated.State) (i : Host) (run : i.resetN)
    (link : linked s u) (valid : u.reg.valid) :
    let t := step s sys (feedback s u i)
    t.r ∧ t.result = u.reg.result := by
  simp [step, sys, feedback, link.2.1, valid, run]

/-- Remaining system edges to RVALID. Arbitration costs at most one
edge. A stall advances the timer even if no fast edge ever arrives. -/
def remaining (s : State) (u : Integrated.State) : Nat :=
  if s.r then 0 else if s.reading then 1 else if read s then
    2 + (256 - u.snap.elapsed.toNat) else 259

private theorem countdown (s : State) (u : Integrated.State) (p : System.Pins)
    (i : Host) (f : Bool) (link : linked s u) (run : i.resetN)
    (pending : s.ar || s.reading) :
    let t := step s sys (feedback s u i)
    let v := Integrated.step u ⟨f,true⟩ (drive s p i)
    (t.ar || t.reading || t.r) ∧ remaining t v < remaining s u := by
  have no : s.r = false := by
    have := link.1
    unfold legal at this
    bv_decide
  cases rd : s.reading
  · have ar : s.ar := by simpa [rd] using pending
    cases sel : read s
    · obtain ⟨_,_,win⟩ := priority s u i run ar sel
      have next := (Bool.and_eq_true_iff.mp win).1
      refine ⟨by simp [next], ?_⟩
      simp [remaining, no, rd, sel, win]
      repeat' first | omega | split
    cases wait : (feedback s u i).stall
    · have accepted : (step s sys (feedback s u i)).reading := by
        simp [step, sys, rd, sel, wait, show (feedback s u i).resetN = true from run]
      refine ⟨by simp [accepted], ?_⟩
      simp [remaining, no, rd, sel, accepted]
      repeat' first | omega | split
    · have still := ((held s (feedback s u i) run wait).1 sel).1
      have next := (Bool.and_eq_true_iff.mp still).1
      have stall : Snapshot.stall u.snap (System.snapIn u (access s)) := by
        simpa [feedback,run,sel] using wait
      have lim : u.snap.elapsed.toNat < 256 := by
        have : u.snap.elapsed < 256#9 := by simp [Snapshot.stall, Snapshot.expired] at stall; exact stall.2
        exact this
      have inc : (Integrated.step u ⟨f,true⟩ (drive s p i)).snap.elapsed = u.snap.elapsed + 1 := by
        simp [Integrated.step, System.step, shared, command, drive, sel, run, Snapshot.step,
          System.snapIn, Snapshot.stall] at stall ⊢
        grind
      refine ⟨by simp [next], ?_⟩
      simp [remaining, no, rd, sel, still, inc, BitVec.toNat_add]
      repeat' first | omega | split
  · have ready := (reply s u i run link (link.2.1 ▸ rd)).1
    simp [remaining, ready, no, rd]

/-- A prefix starting after AR, up to and including the edge that
first raises RVALID. The host need never assert RREADY. -/
def unanswered (s : State) (u : Integrated.State) :
    List (Edges × System.Pins × Host) → Prop
  | [] => True
  | (e,p,i) :: xs => i.resetN = true ∧ s.r = false ∧
      unanswered (step s e (feedback s u i)) (Integrated.step u e (drive s p i)) xs

private theorem bound (s : State) (u : Integrated.State) (link : linked s u)
    (pending : s.ar || s.reading || s.r) (xs : List (Edges × System.Pins × Host))
    (wait : unanswered s u xs) :
    (xs.filter fun x => x.1.sys).length ≤ remaining s u := by
  induction xs generalizing s u with
  | nil => simp
  | cons x xs ih =>
    obtain ⟨⟨f,_|_⟩,p,i⟩ := x
    · have h := ih _ _ (maintain s u p i ⟨f,false⟩ link) pending wait.2.2
      simpa [remaining,step,shared,Integrated.step,System.step,Snapshot.step,List.filter] using h
    · obtain ⟨run,no,more⟩ := wait
      obtain ⟨next,lt⟩ := countdown s u p i f link run (by simpa [no] using pending)
      have h := ih _ _ (maintain s u p i ⟨f,true⟩ link) next more
      simp [List.filter]
      exact Nat.lt_of_le_of_lt h lt

/-- Including the address handshake, every uninterrupted read reaches
RVALID within 260 system clocks, regardless of host or fast clock. -/
theorem deadline (c : Progress.Clocks) (s : State) (u : Integrated.State)
    (p : System.Pins) (i : Host) (f : Bool) (link : linked s u)
    (ar : i.ar && arready s i) (xs : List (Edges × System.Pins × Host))
    (wait : unanswered (step s sys (feedback s u i))
      (Integrated.step u ⟨f,true⟩ (drive s p i)) xs) :
    (xs.filter fun x => x.1.sys).length + 1 ≤ 260 ∧
    ((xs.filter fun x => x.1.sys).length + 1) * c.sys ≤ Bus.Job.snapshot.limit := by
  have captured : (step s ⟨f,true⟩ (feedback s u i)).ar := by
    simp only [step, feedback, arready] at ar ⊢
    bv_decide
  have h := bound _ _ (maintain s u p i ⟨f,true⟩ link)
    (by simp [captured]) xs wait
  have n : (xs.filter fun x => x.1.sys).length + 1 ≤ 260 := by
    unfold remaining at h
    repeat' first | omega | split at h
  exact ⟨n, Nat.le_trans (Nat.mul_le_mul n c.system) (by decide)⟩

end TsSpec.Micro.Axi
