/-!
# Eight samples per counter clock (`src/ts.sv`)

The edge detector compares the last samples of consecutive periods. It
counts ones in two groups of four. For a rise the position is the negated
sum modulo eight, for a fall it is the sum modulo eight.

With transitions at least eight instants apart, each transition gives one
edge at the first sample of the new level. A single wrong sample beside a
transition can move it by one instant if transitions are ten instants apart.
These are statements about the sampled stream, independent of bin widths.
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

def ones (s : Samples) (a : Nat) : Nat → Nat
  | 0 => 0
  | n + 1 => ones s a n + (s (a + n)).toNat

def position (s : Samples) (a : Nat) : Nat :=
  let n := ones s a 4 + ones s (a + 4) 4
  (if prev s a then n else 8 - n) % 8

def edge (s : Samples) (p : Nat) : Prop := s (8 * p + 7) = true ∧ prev s (8 * p) = false

def stamp (s : Samples) (p : Nat) : Nat := 8 * p + position s (8 * p)

theorem stamp_delay (s : Samples) (p D : Nat) :
    8 * (p + D) + position s (8 * p) = stamp s p + 8 * D := by
  unfold stamp; omega

/-- The histogram and the driver both select the interval before the detected sample. -/
def step (s : Samples) (a : Nat) : Nat := (position s a + 7) % 8

/-- For an isolated edge, if sample 6 comes after sample 7, both see
    the new level. If sample 0 comes before the previous sample 7, it
    still sees the old level. These cases exclude steps 6 and 7
    respectively, for either polarity and arbitrary interior samples. -/
theorem crossed_samples (s : Samples) (a : Nat) (h : s (a + 7) ≠ prev s a) :
    (s (a + 6) = s (a + 7) → step s a ≠ 6) ∧
    (s a = prev s a → step s a ≠ 7) := by
  have bound (i : Nat) : (s (a + i)).toNat ≤ 1 := by cases s (a + i) <;> decide
  have b0 : (s a).toNat ≤ 1 := bound 0
  have b1 := bound 1
  have b2 := bound 2
  have b3 := bound 3
  have b4 := bound 4
  have b5 := bound 5
  have b6 := bound 6
  unfold step position
  cases hp : prev s a <;> cases hl : s (a + 7) <;> simp [hp, hl] at h
  all_goals
    constructor <;> intro he <;> simp [ones, Nat.add_assoc, he, hl] <;> omega

/-- No change at instants in [a,b) means the levels before a and b agree. -/
theorem stable (s : Samples) (a b : Nat) (hab : a ≤ b)
    (h : ∀ i, a ≤ i → i < b → ¬ trans s i) : prev s a = prev s b := by
  induction b with
  | zero => have : a = 0 := by omega
            rw [this]
  | succ b ih =>
    by_cases he : a = b + 1
    · rw [he]
    have ab : a ≤ b := by omega
    rw [ih ab (fun i hi hi' => h i hi (by omega)), prev_succ]
    exact Decidable.byContradiction (h b ab (by omega))

/-- An isolated transition splits the window into the old and new levels. -/
theorem window (s : Samples) (h : apart s 8) (a e : Nat)
    (ha : a ≤ e) (hb : e < a + 8) (he : trans s e) :
    prev s a = prev s e ∧ s (a + 7) = s e ∧ position s a = e - a := by
  have left := stable s a e ha (fun i hi hi' hi'' => h i e hi' (by omega) hi'' he)
  have right : ∀ i, e ≤ i → i < a + 8 → s i = s e := by
    intro i hi hi'
    have heq := stable s (e + 1) (i + 1) (by omega)
      (fun j hj hj' => h e j (by omega) (by omega) he)
    rw [prev_succ, prev_succ] at heq
    exact heq.symm
  refine ⟨left, right _ (by omega) (by omega), ?_⟩
  have sample : ∀ i, a ≤ i → i < a + 8 → s i = if i < e then prev s e else s e := by
    intro i hi hi'
    split
    · have heq := stable s (i + 1) e (by omega)
        (fun j hj hj' hj'' => h j e hj' (by omega) hj'' he)
      rwa [prev_succ] at heq
    · exact right i (by omega) hi'
  have pattern : ∀ j, j < 8 →
      s (a + j) = if j < e - a then prev s e else s e := by
    intro j hj
    rw [sample _ (by omega) (by omega)]
    split <;> split <;> first | rfl | omega
  unfold position
  rw [left]
  have eq : ones s a 4 + ones s (a + 4) 4 =
      (e - a) * (prev s e).toNat + (8 - (e - a)) * (s e).toNat := by
    have h0 := pattern 0 (by decide)
    have h1 := pattern 1 (by decide)
    have h2 := pattern 2 (by decide)
    have h3 := pattern 3 (by decide)
    have h4 := pattern 4 (by decide)
    have h5 := pattern 5 (by decide)
    have h6 := pattern 6 (by decide)
    have h7 := pattern 7 (by decide)
    simp only [ones, Nat.add_assoc, h0, h1, h2, h3, h4, h5, h6, h7]
    have : e - a < 8 := by omega
    generalize e - a = k at *
    rcases (show k = 0 ∨ k = 1 ∨ k = 2 ∨ k = 3 ∨ k = 4 ∨ k = 5 ∨ k = 6 ∨ k = 7 by omega)
      with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;> simp <;> omega
  rw [eq]
  unfold trans at he
  cases h₀ : prev s e <;> cases h₁ : s e <;> simp [h₀, h₁] at he ⊢ <;> omega

theorem rising_gives_edge (s : Samples) (h : apart s 8) (e : Nat) (he : rising s e) :
    edge s (e / 8) ∧ stamp s (e / 8) = e := by
  have ht : trans s e := by simp [trans, he.1, he.2]
  obtain ⟨l, r, v⟩ := window s h (8 * (e / 8)) e (by omega) (by omega) ht
  exact ⟨⟨r.trans he.1, l.trans he.2⟩, by unfold stamp; rw [v]; omega⟩

theorem window_fall (s : Samples) (h : apart s 8) (e : Nat)
    (he : s e = false ∧ prev s e = true) :
    s (8 * (e / 8) + 7) = false ∧ prev s (8 * (e / 8)) = true ∧ stamp s (e / 8) = e := by
  have ht : trans s e := by simp [trans, he.1, he.2]
  obtain ⟨l, r, v⟩ := window s h (8 * (e / 8)) e (by omega) (by omega) ht
  exact ⟨r.trans he.1, l.trans he.2, by unfold stamp; rw [v]; omega⟩

theorem transition_of_change (s : Samples) (p : Nat) (hp : prev s (8*p) ≠ s (8*p + 7)) :
    ∃ e, trans s e ∧ e / 8 = p := by
  apply Classical.byContradiction
  intro no
  have h := stable s (8*p) (8*p + 7 + 1) (by omega)
    (fun i hi hi' ht => no ⟨i, ht, by omega⟩)
  rw [prev_succ] at h
  exact hp h

theorem edge_from_rising (s : Samples) (h : apart s 8) (p : Nat) (hp : edge s p) :
    ∃ e, rising s e ∧ e / 8 = p := by
  obtain ⟨e, ht, he⟩ := transition_of_change s p (by simp [hp.1, hp.2])
  obtain ⟨l, r, _⟩ := window s h (8*p) e (by omega) (by omega) ht
  exact ⟨e, ⟨r.symm.trans hp.1, l.symm.trans hp.2⟩, he⟩

/-- No two rising transitions in one period, so edges and rising transitions correspond one
    to one. -/
theorem one_rising_per_period (s : Samples) (h : apart s 8) (e f : Nat)
    (he : rising s e) (hf : rising s f) (hef : e / 8 = f / 8) : e = f := by
  have a := rising_gives_edge s h e he
  have b := rising_gives_edge s h f hf
  rw [hef] at a; omega

/-! ## A sample that resolved the wrong way

`t` is the input as it was, `s` as it was sampled. A sample is wrong only next to a
transition of `t` (the sampler whose instant was closest to the edge), never two in a row,
and `t`'s transitions are ten instants apart (3.125 ns nominal), after two instants of 0. -/

structure Glitched (t s : Samples) : Prop where
  apart10 : apart t 10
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

theorem no_trans_near (g : Glitched t s) (c : Nat) (hc : trans t c) (a : Nat)
    (hne : a ≠ c) (h1 : c < a + 10) (h2 : a < c + 10) : ¬ trans t a := by
  intro ha
  rcases Nat.lt_or_gt_of_ne hne with h | h
  · exact g.apart10 a c h (by omega) ha hc
  · exact g.apart10 c a h (by omega) hc ha

/-- Around a transition `c = d + 2` of `t`: the facts `local4` needs, from the stream. -/
theorem around (g : Glitched t s) (d : Nat) (hc : trans t (d + 2)) :
    let x := s d ≠ s (d + 1); let y := s (d + 1) ≠ s (d + 2); let z := s (d + 2) ≠ s (d + 3)
    (x ∨ y ∨ z) ∧ ¬(x ∧ y) ∧ ¬(x ∧ z) ∧ ¬(y ∧ z) ∧
    (x → s (d + 1) = t (d + 2)) ∧ (y → s (d + 2) = t (d + 2)) ∧ (z → s (d + 3) = t (d + 2)) := by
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
theorem s_trans_near (g : Glitched t s) (a : Nat) (ha : trans s a) :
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

/-- The samples' transitions are eight instants apart, so `rising_gives_edge` and
    `edge_from_rising` hold for them. -/
theorem glitch_apart (g : Glitched t s) : apart s 8 := by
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
theorem glitch_rising (g : Glitched t s) (e : Nat) (he : rising t e) :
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
theorem glitch_rising' (g : Glitched t s) (e' : Nat) (he' : rising s e') :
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
    one edge, stamped within one instant of its instant, and every edge is one of these. -/
theorem glitch (g : Glitched t s) :
    (∀ e, rising t e → ∃ p, edge s p ∧ stamp s p ≤ e + 1 ∧ e ≤ stamp s p + 1) ∧
    (∀ p, edge s p → ∃ e, rising t e ∧ stamp s p ≤ e + 1 ∧ e ≤ stamp s p + 1) := by
  have a8 := glitch_apart g
  refine ⟨fun e he => ?_, fun p hp => ?_⟩
  · obtain ⟨e', he', h1, h2⟩ := glitch_rising g e he
    obtain ⟨ed, st⟩ := rising_gives_edge s a8 e' he'
    exact ⟨e' / 8, ed, by omega, by omega⟩
  · obtain ⟨e', he', hp'⟩ := edge_from_rising s a8 p hp
    obtain ⟨e, he, h1, h2⟩ := glitch_rising' g e' he'
    have st := (rising_gives_edge s a8 e' he').2
    rw [hp'] at st
    exact ⟨e, he, by omega, by omega⟩

end TsSpec.Edge
