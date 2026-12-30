/-!
# Edge detection in a stream of resolved samples

With n samples per tick, transitions n samples apart leave at most one
change in a window. Count samples at the old level before the final
sample, which is always at the new level on a hit.
-/

namespace TsSpec.Edge

/-- The samples: `s k` is the input as sampled at instant `k`. -/
abbrev Samples := Nat → Bool

/-- The sample before instant `e` (before instant 0: 0, as `last_f` is from configuration). -/
def prev (s : Samples) (e : Nat) : Bool := if e = 0 then false else s (e - 1)

/-- A transition just before instant `a`. -/
def trans (s : Samples) (a : Nat) : Prop := prev s a ≠ s a

/-- A rising transition just before instant `e`: `e` is the first 1 sample. -/
def rising (s : Samples) (e : Nat) : Prop := s e = true ∧ prev s e = false

/-- Any two transitions at least `m` instants apart. -/
def apart (s : Samples) (m : Nat) : Prop :=
  ∀ a b, a < b → b < a + m → trans s a → ¬ trans s b

theorem prev_succ (s : Samples) (k : Nat) : prev s (k + 1) = s k := by
  simp [prev]

def countOld (old : Bool) (x : Samples) : Nat → Nat
  | 0 => 0
  | k+1 => countOld old x k + (x k == old).toNat

theorem bound (old : Bool) (x : Samples) (k : Nat) : countOld old x k ≤ k := by
  induction k with
  | zero => exact Nat.le_refl _
  | succ k ih => rw [countOld]; cases x k == old <;> simp <;> omega

def edge (n : Nat) (s : Samples) (p : Nat) : Prop :=
  s (n*p+n-1) = true ∧ prev s (n*p) = false

def index (n : Nat) (s : Samples) (p : Nat) :=
  countOld false (fun j => s (n*p+j)) (n-1)

def stamp (n : Nat) (s : Samples) (p : Nat) := n*p + index n s p

private theorem stable (s : Samples) (a b : Nat) (le : a ≤ b)
    (h : ∀ k, a ≤ k → k < b → ¬ trans s k) : prev s a = prev s b := by
  induction le with
  | refl => rfl
  | @step b le ih =>
    rw [ih (fun k l r => h k l (by omega)), prev_succ]
    exact Classical.byContradiction (h b le (by omega))

/-- Both polarities, including a transition at either end of the window. -/
theorem window {n : Nat} (s : Samples) (h : apart s n) (a e : Nat)
    (lo : a ≤ e) (hi : e < a+n) (t : trans s e) :
    prev s a = prev s e ∧ s (a+n-1) = s e ∧
    countOld (prev s a) (fun j => s (a+j)) (n-1) = e-a := by
  have before (k : Nat) (l : a ≤ k) (r : k ≤ e) :=
    stable s k e r (fun j jl jr tj => h j e jr (by omega) tj t)
  have after (k : Nat) (l : e ≤ k) (r : k < a+n) : s e = s k := by
    simpa only [prev_succ] using stable s (e+1) (k+1) (by omega)
      (fun j jl jr => h e j (by omega) (by omega) t)
  rw [before a (by omega) lo]
  refine ⟨rfl, (after _ (by omega) (by omega)).symm, ?_⟩
  suffices ∀ m, m < n → countOld (prev s e) (fun j => s (a+j)) m = min m (e-a) by
    rw [this _ (by omega)]; omega
  intro m
  induction m with
  | zero => simp [countOld]
  | succ m ih =>
    intro hm
    rw [countOld, ih (by omega)]
    by_cases l : a+m < e
    · have eq := before (a+m+1) (by omega) (by omega)
      rw [prev_succ] at eq
      simp [eq]; omega
    · have ne : s (a+m) ≠ prev s e := by rw [← after _ (by omega) (by omega)]; exact Ne.symm t
      rw [show (s (a+m) == prev s e) = false from beq_eq_false_iff_ne.mpr ne]; simp; omega

variable {n : Nat}

theorem rising_gives_edge (hn : 0 < n) (s : Samples) (h : apart s n) (e : Nat) (he : rising s e) :
    edge n s (e / n) ∧ stamp n s (e / n) = e := by
  have := Nat.div_add_mod e n
  have := Nat.mod_lt e hn
  have t : trans s e := by simp [trans, he.1, he.2]
  obtain ⟨l,r,c⟩ := window s h (n*(e/n)) e (by omega) (by omega) t
  rw [l, he.2] at c
  exact ⟨⟨r.trans he.1, l.trans he.2⟩, by unfold stamp index; rw [c]; omega⟩

theorem edge_from_rising (hn : 0 < n) (s : Samples) (h : apart s n) (p : Nat) (hp : edge n s p) :
    ∃ e, rising s e ∧ e / n = p := by
  have ex : ∃ e, n*p ≤ e ∧ e < n*p+n ∧ trans s e := by
    apply Classical.byContradiction
    intro no
    have eq := stable s (n*p) (n*p+n) (by omega) (fun j l r t => no ⟨j,l,r,t⟩)
    rw [hp.2, prev] at eq
    split at eq
    · omega
    · rw [hp.1] at eq; contradiction
  obtain ⟨e,l,r,t⟩ := ex
  obtain ⟨a,b,_⟩ := window s h _ _ l r t
  exact ⟨e, ⟨b.symm.trans hp.1, a.symm.trans hp.2⟩,
    Nat.div_eq_of_lt_le (by rw [Nat.mul_comm]; exact l)
      (by rw [Nat.add_mul, Nat.one_mul, Nat.mul_comm]; exact r)⟩

theorem one_rising_per_period (hn : 0 < n) (s : Samples) (h : apart s n) (e f : Nat)
    (he : rising s e) (hf : rising s f) (hef : e / n = f / n) : e = f := by
  have a := (rising_gives_edge hn s h e he).2
  rw [hef] at a
  exact a.symm.trans (rising_gives_edge hn s h f hf).2

/-! ## A sample that resolved the wrong way

`t` is the input as it was, `s` as it was sampled. A sample is wrong only next to a
transition of `t` (the sampler whose instant was closest to the edge), never two in a row,
and `t`'s transitions are n + 2 instants apart, after two instants of 0. -/

structure Glitched (n : Nat) (t s : Samples) : Prop where
  width : 2 ≤ n
  spacing : apart t (n + 2)
  start  : ∀ c, trans t c → 2 ≤ c
  near   : ∀ k, s k ≠ t k → trans t k ∨ trans t (k + 1)
  single : ∀ k, s k ≠ t k → s (k + 1) = t (k + 1)

/-- Four samples around a transition of `t` (between the second and third), with at most
    one of the middle two wrong: `s` changes once, in one of the three gaps, the same way. -/
theorem local4 (t0 t1 t2 t3 s0 s1 s2 s3 : Bool)
    (h01 : t0 = t1) (h12 : t1 ≠ t2) (h23 : t2 = t3) (e0 : s0 = t0) (e3 : s3 = t3)
    (one : ¬ (s1 ≠ t1 ∧ s2 ≠ t2)) :
    ((s0 ≠ s1) ∨ (s1 ≠ s2) ∨ (s2 ≠ s3)) ∧ ¬((s0 ≠ s1) ∧ (s1 ≠ s2)) ∧
    ¬((s0 ≠ s1) ∧ (s2 ≠ s3)) ∧ ¬((s1 ≠ s2) ∧ (s2 ≠ s3)) ∧
    ((s0 ≠ s1) → s1 = t2) ∧ ((s1 ≠ s2) → s2 = t2) ∧ ((s2 ≠ s3) → s3 = t2) := by
  revert h01 h12 h23 e0 e3 one
  cases t0 <;> cases t1 <;> cases t2 <;> cases t3 <;>
    cases s0 <;> cases s1 <;> cases s2 <;> cases s3 <;> decide

variable {t s : Samples}

theorem no_trans_near (g : Glitched n t s) (c : Nat) (hc : trans t c) (a : Nat)
    (hne : a ≠ c) (h1 : c < a + n + 2) (h2 : a < c + n + 2) : ¬ trans t a := by
  intro ha
  rcases Nat.lt_or_gt_of_ne hne with h | h
  · exact g.spacing a c h (by omega) ha hc
  · exact g.spacing c a h (by omega) hc ha

/-- Around a transition `c = d + 2` of `t`: the facts `local4` needs, from the stream. -/
theorem around (g : Glitched n t s) (d : Nat) (hc : trans t (d + 2)) :
    let x := s d ≠ s (d + 1); let y := s (d + 1) ≠ s (d + 2); let z := s (d + 2) ≠ s (d + 3)
    (x ∨ y ∨ z) ∧ ¬(x ∧ y) ∧ ¬(x ∧ z) ∧ ¬(y ∧ z) ∧
    (x → s (d + 1) = t (d + 2)) ∧ (y → s (d + 2) = t (d + 2)) ∧ (z → s (d + 3) = t (d + 2)) := by
  have := g.width
  have n1 := no_trans_near g _ hc (d + 1) (by omega) (by omega) (by omega)
  have n3 := no_trans_near g _ hc (d + 3) (by omega) (by omega) (by omega)
  have n0 := no_trans_near g _ hc d (by omega) (by omega) (by omega)
  have n4 := no_trans_near g _ hc (d + 4) (by omega) (by omega) (by omega)
  simp only [trans, prev_succ, ne_eq, Decidable.not_not] at n1 n3 hc n4
  have e0 : s d = t d := by
    by_cases hw : s d = t d
    · exact hw
    exfalso
    rcases g.near d hw with h | h
    · exact n0 h
    · simp only [trans, prev_succ] at h; exact h n1
  have e3 : s (d + 3) = t (d + 3) := by
    by_cases hw : s (d + 3) = t (d + 3)
    · exact hw
    exfalso
    rcases g.near (d + 3) hw with h | h
    · simp only [trans, prev_succ] at h; exact h n3
    · simp only [trans, prev_succ] at h; exact h n4
  have one : ¬ (s (d + 1) ≠ t (d + 1) ∧ s (d + 2) ≠ t (d + 2)) :=
    fun ⟨w, w'⟩ => w' (g.single (d + 1) w)
  exact local4 _ _ _ _ _ _ _ _ n1 hc n3 e0 e3 one

/-- Every transition of `s` is within one instant of one of `t`. -/
theorem s_trans_near (g : Glitched n t s) (a : Nat) (ha : trans s a) :
    ∃ c, trans t c ∧ c ≤ a + 1 ∧ a ≤ c + 1 := by
  cases a with
  | zero =>
    simp [trans, prev] at ha
    by_cases w : s 0 = t 0
    · exact ⟨0, by simp [trans, prev]; rw [← w]; exact ha, by omega, by omega⟩
    · rcases g.near 0 w with h | h
      · exact ⟨0, h, by omega, by omega⟩
      · exact ⟨1, h, by omega, by omega⟩
  | succ k =>
    simp only [trans, prev_succ] at ha
    by_cases w0 : s k = t k
    · by_cases w1 : s (k + 1) = t (k + 1)
      · exact ⟨k + 1, by simp only [trans, prev_succ]; rw [← w0, ← w1]; exact ha, by omega, by omega⟩
      · rcases g.near (k + 1) w1 with h | h
        · exact ⟨k + 1, h, by omega, by omega⟩
        · exact ⟨k + 2, h, by omega, by omega⟩
    · rcases g.near k w0 with h | h
      · exact ⟨k, h, by omega, by omega⟩
      · exact ⟨k + 1, h, by omega, by omega⟩

/-- The samples' transitions are n instants apart, so `rising_gives_edge` and
    `edge_from_rising` hold for them. -/
theorem glitch_apart (g : Glitched n t s) : apart s n := by
  intro a b hab hb ta tb
  obtain ⟨c, tc, c1, c2⟩ := s_trans_near g a ta
  obtain ⟨c', tc', c1', c2'⟩ := s_trans_near g b tb
  by_cases hcc : c = c'
  · subst hcc
    have h2 := g.start c tc
    obtain ⟨d, rfl⟩ : ∃ d, c = d + 2 := ⟨c - 2, by omega⟩
    have l := around g d tc
    have gap : ∀ y, trans s (y + 1) → s y ≠ s (y + 1) := by
      intro y hy; simpa [trans, prev_succ] using hy
    rcases (show a = d + 1 ∨ a = d + 2 by omega) with ra | ra <;>
      rcases (show b = d + 2 ∨ b = d + 3 by omega) with rb | rb <;> subst ra <;> subst rb
    · exact l.2.1 ⟨gap _ ta, gap _ tb⟩
    · exact l.2.2.1 ⟨gap _ ta, gap _ tb⟩
    · omega
    · exact l.2.2.2.1 ⟨gap _ ta, gap _ tb⟩
  · exact no_trans_near g c tc c' (Ne.symm hcc) (by omega) (by omega) tc'

/-- Each rising transition of `t` is sampled as one rising transition, at most one instant
    away. -/
theorem glitch_rising (g : Glitched n t s) (e : Nat) (he : rising t e) :
    ∃ e', rising s e' ∧ e' ≤ e + 1 ∧ e ≤ e' + 1 := by
  have te : trans t e := by simp only [trans, he.1, he.2]; decide
  have h2 := g.start e te
  obtain ⟨d, rfl⟩ : ∃ d, e = d + 2 := ⟨e - 2, by omega⟩
  obtain ⟨xyz, -, -, -, hx, hy, hz⟩ := around g d te
  have v := he.1
  rcases xyz with x | y | z
  · refine ⟨d + 1, ⟨by rw [hx x, v], ?_⟩, by omega, by omega⟩
    simp only [prev_succ]; have := hx x; revert x this; cases s d <;> cases s (d + 1) <;> simp_all
  · refine ⟨d + 2, ⟨by rw [hy y, v], ?_⟩, by omega, by omega⟩
    simp only [prev_succ]; have := hy y; revert y this; cases s (d + 1) <;> cases s (d + 2) <;> simp_all
  · refine ⟨d + 3, ⟨by rw [hz z, v], ?_⟩, by omega, by omega⟩
    simp only [prev_succ]; have := hz z; revert z this; cases s (d + 2) <;> cases s (d + 3) <;> simp_all

/-- Each rising transition of the samples comes from one of `t`, at most one instant away. -/
theorem glitch_rising' (g : Glitched n t s) (e' : Nat) (he' : rising s e') :
    ∃ e, rising t e ∧ e ≤ e' + 1 ∧ e' ≤ e + 1 := by
  have te' : trans s e' := by simp only [trans, he'.1, he'.2]; decide
  obtain ⟨c, tc, c1, c2⟩ := s_trans_near g e' te'
  have h2 := g.start c tc
  obtain ⟨d, rfl⟩ : ∃ d, c = d + 2 := ⟨c - 2, by omega⟩
  obtain ⟨-, -, -, -, hx, hy, hz⟩ := around g d tc
  have up : t (d + 2) = true := by
    obtain ⟨y, rfl⟩ : ∃ y, e' = y + 1 := ⟨e' - 1, by omega⟩
    have g' : s y ≠ s (y + 1) := by simpa [trans, prev_succ] using te'
    have v := he'.1
    rcases (show y = d ∨ y = d + 1 ∨ y = d + 2 by omega) with r | r | r <;> subst r
    · rw [← hx g', v]
    · rw [← hy g', v]
    · rw [← hz g', v]
  refine ⟨d + 2, ⟨up, ?_⟩, by omega, by omega⟩
  have : prev t (d + 2) ≠ t (d + 2) := tc
  rw [up] at this; simpa using this

/-- What a wrong sample does to the timestamps: each rising transition of the input gives
    one edge, stamped within one sample of its instant, and every edge is one of these. -/
theorem glitch (g : Glitched n t s) :
    (∀ e, rising t e → ∃ p, edge n s p ∧ stamp n s p ≤ e + 1 ∧ e ≤ stamp n s p + 1) ∧
    (∀ p, edge n s p → ∃ e, rising t e ∧ stamp n s p ≤ e + 1 ∧ e ≤ stamp n s p + 1) := by
  have hn := g.width
  have spaced := glitch_apart g
  refine ⟨fun e he => ?_, fun p hp => ?_⟩
  · obtain ⟨e', he', h1, h2⟩ := glitch_rising g e he
    obtain ⟨ed, st⟩ := rising_gives_edge (by omega) s spaced e' he'
    exact ⟨e' / n, ed, by omega, by omega⟩
  · obtain ⟨e', he', hp'⟩ := edge_from_rising (by omega) s spaced p hp
    obtain ⟨e, he, h1, h2⟩ := glitch_rising' g e' he'
    have st := (rising_gives_edge (by omega) s spaced e' he').2
    rw [hp'] at st
    exact ⟨e, he, by omega, by omega⟩

end TsSpec.Edge
