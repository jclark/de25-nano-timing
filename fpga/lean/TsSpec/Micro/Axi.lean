import TsSpec.Micro.Clock

/-! One slot per AXI4-Lite channel. A register read takes one cycle
after acceptance. The register side can stall either kind of request. -/
namespace TsSpec.Micro.Axi

structure Host where
  resetN : Bool
  aw : Bool
  wa : BitVec 8
  w : Bool
  data : BitVec 32
  lanes : BitVec 4
  ar : Bool
  ra : BitVec 8
  bready : Bool
  rready : Bool

structure Input extends Host where
  stall : Bool
  valid : Bool
  result : BitVec 32

structure State where
  aw : Bool
  wa : BitVec 8
  w : Bool
  data : BitVec 32
  lanes : BitVec 4
  ar : Bool
  ra : BitVec 8
  held : Bool
  reading : Bool
  b : Bool
  r : Bool
  result : BitVec 32

-- The first synchronous reset discards even arbitrary power-up state.
def initial (_ : State) := True

def awready (s : State) (i : Host) := i.resetN && !s.aw && !s.b
def wready (s : State) (i : Host) := i.resetN && !s.w && !s.b
def arready (s : State) (i : Host) := i.resetN && !s.ar && !s.reading && !s.r
def write (s : State) := s.aw && s.w && !s.held
def read (s : State) := s.ar && !write s
def address (s : State) := bif write s then s.wa else s.ra

def step (s : State) (e : Edges) (i : Input) : State :=
  let aw := i.aw && awready s i.toHost
  let w := i.w && wready s i.toHost
  let ar := i.ar && arready s i.toHost
  let store := write s && !i.stall
  let load := read s && !i.stall
  let reply := s.reading && i.valid
  if !e.sys then s else
  { aw := i.resetN && (aw || (s.aw && !store))
    wa := bif aw then i.wa else s.wa
    w := i.resetN && (w || (s.w && !store))
    data := bif w then i.data else s.data
    lanes := bif w then i.lanes else s.lanes
    ar := i.resetN && (ar || (s.ar && !load))
    ra := bif ar then i.ra else s.ra
    held := i.resetN && read s && i.stall
    reading := i.resetN && (load || (s.reading && !i.valid))
    b := i.resetN && (store || (s.b && !i.bready))
    r := i.resetN && (reply || (s.r && !i.rready))
    result := bif reply then i.result else s.result }

def legal (s : State) :=
  (s.b → !s.aw && !s.w) ∧ (s.held → s.ar) ∧
  (s.r → !s.ar && !s.reading) ∧ (s.reading → !s.ar)

def empty (s : State) :=
  !s.aw && !s.w && !s.ar && !s.held && !s.reading && !s.b && !s.r

theorem reset (s : State) (i : Input) (low : i.resetN = false) :
    empty (step s sys i) ∧ legal (step s sys i) := by
  simp [empty, legal, step, sys, low]

theorem preserves (s : State) (i : Input) (ok : legal s) : legal (step s sys i) := by
  simp only [legal, step, sys, awready, arready, wready, read, write] at *
  bv_decide

theorem held (s : State) (i : Input) (run : i.resetN) (wait : i.stall) :
    let t := step s sys i
    (read s → read t ∧ address t = address s) ∧
    (write s → write t ∧ address t = address s ∧ t.data = s.data ∧ t.lanes = s.lanes) := by
  simp only [step, sys, address, read, write, awready, arready, wready]
  bv_decide

/-- A slot consumes at most its previous contents. Expressing the
balance in lists preserves both order and payload under concatenation. -/
def token (present : Bool) (x : α) := if present then [x] else []

private theorem slot (a b c : Bool) (x y : α) (free : b → !a) (due : c → a) :
    token a x ++ token b y =
    token c x ++ token (b || (a && !c)) (bif b then y else x) := by
  cases a <;> cases b <;> cases c <;> simp_all [token]

/-- Each accepted operation removes exactly the corresponding payloads.
A B token denotes a completed write. R tokens carry the register reply.
No host readiness or register progress assumption is needed. -/
theorem balance (s : State) (i : Input) (ok : legal s) (run : i.resetN) :
    let t := step s sys i
    let store := write s && !i.stall
    let load := read s && !i.stall
    let reply := s.reading && i.valid
    (token s.aw s.wa ++ token (i.aw && awready s i.toHost) i.wa =
      token store (address s) ++ token t.aw t.wa) ∧
    (token s.w (s.data,s.lanes) ++ token (i.w && wready s i.toHost) (i.data,i.lanes) =
      token store (s.data,s.lanes) ++ token t.w (t.data,t.lanes)) ∧
    (token s.ar s.ra ++ token (i.ar && arready s i.toHost) i.ra =
      token load (address s) ++ token t.ar t.ra) ∧
    (token s.b () ++ token store () = token (s.b && i.bready) () ++ token t.b ()) ∧
    (token s.reading () ++ token load () = token reply () ++ token t.reading ()) ∧
    (token s.r s.result ++ token reply i.result =
      token (s.r && i.rready) s.result ++ token t.r t.result) := by
  have wa : token (write s && !i.stall) (address s) =
      token (write s && !i.stall) s.wa := by cases h : write s <;> simp [address,h,token]
  have ra : token (read s && !i.stall) (address s) =
      token (read s && !i.stall) s.ra := by cases h : write s <;> simp [address,read,h,token]
  have pair (b : Bool) : ((bif b then i.data else s.data), (bif b then i.lanes else s.lanes)) =
      (bif b then (i.data,i.lanes) else (s.data,s.lanes)) := by cases b <;> rfl
  have same (b : Bool) : (bif b then () else ()) = () := by cases b <;> rfl
  have remove (a b : Bool) : (a && !b) = (a && !(a && b)) := by bv_decide
  simp only [step, sys, Bool.not_true, Bool.false_eq_true, ite_false, run, Bool.true_and,
    wa, ra, pair]
  refine ⟨slot _ _ _ _ _ ?_ ?_, slot _ _ _ _ _ ?_ ?_, slot _ _ _ _ _ ?_ ?_, ?_, ?_, ?_⟩
  · simp [awready]; grind
  · simp [write]; grind
  · simp [wready]; grind
  · simp [write]; grind
  · simp [arready]; grind
  · simp [read]; grind
  · rw [remove s.b i.bready]
    simpa only [same] using slot s.b (write s && !i.stall) (s.b && i.bready) () ()
      (by unfold legal at ok; unfold write; bv_decide) (by bv_decide)
  · rw [remove s.reading i.valid]
    simpa only [same] using slot s.reading (read s && !i.stall) (s.reading && i.valid) () ()
      (by unfold legal at ok; unfold read; bv_decide) (by bv_decide)
  · rw [remove s.r i.rready]
    apply slot
    · unfold legal at ok; bv_decide
    · bv_decide

/-- The streams between resets include the still outstanding suffix.
Reading the trace at a prefix also rules out delivery ahead of issue. -/
def stream (observe : State → Input → List α) (s : State) : List Input → List α
  | [] => []
  | i :: rest => observe s i ++ stream observe (step s sys i) rest

def finish (s : State) : List Input → State
  | [] => s
  | i :: rest => finish (step s sys i) rest

def Ordered (pending : State → List α) (arrive depart : State → Input → List α) :=
  ∀ (s : State) (xs : List Input), legal s → (∀ i ∈ xs, i.resetN = true) →
    pending s ++ stream arrive s xs = stream depart s xs ++ pending (finish s xs)

private theorem ordered (pending : State → List α) (arrive depart : State → Input → List α)
    (edge : ∀ s i, legal s → i.resetN = true →
      pending s ++ arrive s i = depart s i ++ pending (step s sys i)) :
    Ordered pending arrive depart := by
  intro s xs ok live
  induction xs generalizing s with
  | nil => simp [stream, finish]
  | cons i xs ih =>
    simp only [List.forall_mem_cons] at live
    rw [stream, stream, finish, ← List.append_assoc, edge s i ok live.1,
        List.append_assoc, ih _ (preserves _ _ ok) live.2, List.append_assoc]

/-- AW and W use the same store edge, so their nth handshakes are
paired. Every read acceptance supplies one reply slot. The payload
of each register reply is delivered unchanged and in order. Reset
starts another interval from empty slots (reset). -/
theorem sequences :
    Ordered (fun s => token s.aw s.wa)
      (fun s i => token (i.aw && awready s i.toHost) i.wa)
      (fun s i => token (write s && !i.stall) (address s)) ∧
    Ordered (fun s => token s.w (s.data,s.lanes))
      (fun s i => token (i.w && wready s i.toHost) (i.data,i.lanes))
      (fun s i => token (write s && !i.stall) (s.data,s.lanes)) ∧
    Ordered (fun s => token s.ar s.ra)
      (fun s i => token (i.ar && arready s i.toHost) i.ra)
      (fun s i => token (read s && !i.stall) (address s)) ∧
    Ordered (fun s => token s.b ())
      (fun s i => token (write s && !i.stall) ())
      (fun s i => token (s.b && i.bready) ()) ∧
    Ordered (fun s => token s.reading ())
      (fun s i => token (read s && !i.stall) ())
      (fun s i => token (s.reading && i.valid) ()) ∧
    Ordered (fun s => token s.r s.result)
      (fun s i => token (s.reading && i.valid) i.result)
      (fun s i => token (s.r && i.rready) s.result) := by
  refine ⟨?_,?_,?_,?_,?_,?_⟩
  all_goals
    apply ordered
    intro s i ok live
    obtain ⟨a,b,c,d,e,f⟩ := balance s i ok live
    assumption

end TsSpec.Micro.Axi
