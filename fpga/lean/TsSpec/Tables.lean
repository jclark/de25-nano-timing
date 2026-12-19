import TsSpec.Results

/-! Events index a table published as one unit. A reader protected
by the same lock never sees a partial update. -/
namespace TsSpec.Driver
open Bus

variable {d : Device} {period : Nat} {b a : Boundary} {m n : Shared}
  {s t : State} {q : Request} {k : Nat} {p : PHC}

theorem Tables.write (v : Tables d period m) (xs : List Nat) (ok : TableOK d k period xs) :
    Tables d period {m with tables := fun j => if j = k then xs else m.tables j} := by
  intro j bound
  by_cases e : j = k
  · subst j; simpa using ok
  · simpa only [ite_eq_right e] using v j bound

theorem Tables.read (v : Tables d period m) (e : Event.Event) (valid : d.valid e)
    (fits : period ≤ 2^64) :
    ∃ ch : Fin 32, ∃ x : Nat, ch.val = e.header.channel ∧
      Lock.Field.load m (.center ch e.header.bin) = some (BitVec.ofNat 64 x) ∧
      x < period ∧ centers m ch.val e.header.bin = x ∧
      (BitVec.ofNat 64 x).toNat = x := by
  obtain ⟨bound,bin⟩ := valid
  obtain ⟨len,_,range⟩ := v _ bound
  have idx := bin
  rw [← len] at idx
  let xs := m.tables e.header.channel
  have small := range xs[e.header.bin] (List.getElem_mem _)
  refine ⟨⟨_,Nat.lt_of_lt_of_le bound d.channelsOK.2⟩,xs[e.header.bin],rfl,?_,small,?_,?_⟩
  · simp [Lock.Field.load,idx,xs]; rfl
  · simp [centers,idx,xs]
  · exact Nat.mod_eq_of_lt (Nat.lt_of_lt_of_le small fits)

theorem Enable.tables {r} (op : Enable d m k q s t n r) : n.tables = m.tables := by
  cases op with
  | success _ _ seq => rw [seq.update]; rfl
  | _ => rfl

theorem Begin.tables {probing r} (op : Begin d m k probing s t n r) : n.tables = m.tables := by
  cases op with
  | start => split <;> rfl
  | _ => rfl

theorem Call.tables {c} (x : Call d period b c a) (prev : History d period b.hw b.ram b.job)
    (pos : 0 < period) (v : Tables d period b.ram) : Tables d period a.ram := by
  cases x with
  | extts _ op =>
    intro j valid
    simp only [op.tables]; exact v j valid
  | beginCal op | reject op _ =>
    intro j valid
    simp only [op.tables]; exact v j valid
  | manual _ ok _ => exact v.write _ ok
  | @finish k t n _ _ _ job op =>
    rw [job] at prev
    intro j valid
    by_cases same : j = k
    · subst j
      by_cases e : n.tables k = b.ram.tables k
      · simp only [e]; exact v _ valid
      · exact (prev.publish pos op e).2.2.2.2
    · rw [(op.valid (prev.safe pos).1).2.2.2.1 j same]; exact v _ valid
  | _ => exact v

theorem Session.tables (h : Session d period p b) (pos : 0 < period) : Tables d period b.ram := by
  induction h with
  | probe _ _ init => exact init
  | callback prev _ op ih => exact op.tables prev.invariant.history pos ih
  | enableIRQ _ _ _ _ ih | linux _ _ _ _ ih | unregister _ _ _ _ _ ih | outside _ _ ih | halt _ _ _ _ ih => exact ih

def equalBins (period bins : Nat) :=
  (List.range bins).map fun k => ((2*k+1)*period + bins) / (2*bins)

theorem equal_valid (bins : Nat) (wide : bins < period) :
    let xs := equalBins period bins
    xs.length = bins ∧ xs.Pairwise (· ≤ ·) ∧ ∀ x ∈ xs, x < period := by
  refine ⟨by simp [equalBins],List.pairwise_map.mpr (List.pairwise_lt_range.imp ?_),?_⟩
  · intro i j lt
    exact Nat.div_le_div_right (Nat.add_le_add_right (Nat.mul_le_mul_right period (by omega)) bins)
  · intro x mem
    obtain ⟨k,b,rfl⟩ := List.mem_map.mp mem
    have lt := List.mem_range.mp b
    apply (Nat.div_lt_iff_lt_mul (by omega : 0 < 2*bins)).mpr
    have h := Nat.mul_le_mul_right period (show 2*k+1+1 ≤ 2*bins by omega)
    rw [Nat.add_mul, Nat.one_mul] at h
    rw [Nat.mul_comm period]
    omega

def periodQ32 (freq : Word) := (1000000000 * 2^32 + freq.toNat / 2) / freq.toNat

theorem initial_tables {x ch} (ok : Probe.describe x ch = some d) :
    let period := periodQ32 x.freq
    128 < period ∧ period < 2^63 ∧
    Tables d period (Probe.initial fun i => equalBins period (d.bins i)) := by
  obtain ⟨check,_,_,_,_,bins⟩ := Probe.accepted ok
  simp only [Probe.check,decide_eq_true_eq] at check
  have low : 128 < periodQ32 x.freq := by
    unfold periodQ32
    apply (Nat.lt_div_iff_mul_lt (by omega : 0 < x.freq.toNat)).mpr
    omega
  refine ⟨low,?_,?_⟩
  · unfold periodQ32
    apply (Nat.div_lt_iff_lt_mul (by omega : 0 < x.freq.toNat)).mpr
    omega
  · intro i b
    exact equal_valid _ (Nat.lt_of_le_of_lt (bins i b).1 low)

end TsSpec.Driver
