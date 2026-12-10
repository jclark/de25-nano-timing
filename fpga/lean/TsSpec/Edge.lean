/-!
# Samples to edge and quarter (`src/ts.sv`, each channel on the fast side)

A channel's input is sampled four times a counter period, at instants a quarter period
apart: instant `k` is quarter `k mod 4` of period `k / 4`. The fast side sees the four
samples of period `p` together, with the last sample of the period before (`last_f`, 0 from
configuration), and finds:

* an edge in period `p` when the period's last sample is 1 and the one before the period
  was 0;
* its quarter: the number of 0 samples in the period (`4 - popcount`, in two bits).

The timestamp is `4 × counter + quarter`. The counter runs a fixed number of periods `D`
behind the period sampled (the pipeline), so the timestamp is `4 × (p + D) + quarter`: what
is proved here about `4 × p + quarter` holds for the timestamp with the constant `4 × D`
added (`stamp_delay`).

Proved, for every input:
* `rising_gives_edge`, `edge_from_rising`: when the input's transitions are at least four
  instants apart, there is exactly one edge for each rising transition, in the period of
  the transition, and its stamp is the instant of the first 1 sample: exact, to the quarter;
* `window_fall`: a falling edge, found with the samples inverted (the period's last sample
  0, the one before the period 1; quarter: the number of 1 samples), is likewise one edge
  for one fall within a period's window, at the place of the first 0 sample;
* `glitch`: one sample that resolved the wrong way next to a transition moves that
  transition by one instant (so the stamp by one quarter) and makes no other edge, given
  transitions six instants apart (so that the moved ones are still four apart).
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

/-- The quarter of four samples: `4 - popcount`, in two bits (`ts.sv`'s `quarter`). -/
def quarter (v0 v1 v2 v3 : Bool) : Nat :=
  (4 - (v0.toNat + v1.toNat + v2.toNat + v3.toNat)) % 4

/-- `ts.sv`'s edge in period `p`: the last sample 1, the one before the period 0. -/
def edge (s : Samples) (p : Nat) : Prop := s (4 * p + 3) = true ∧ prev s (4 * p) = false

/-- What `ts.sv` records for period `p`, without the pipeline's delay. -/
def stamp (s : Samples) (p : Nat) : Nat :=
  4 * p + quarter (s (4 * p)) (s (4 * p + 1)) (s (4 * p + 2)) (s (4 * p + 3))

/-- The timestamp with the pipeline's delay of `D` periods: the same constant on every
    channel and for every edge. -/
theorem stamp_delay (s : Samples) (p D : Nat) :
    4 * (p + D) + quarter (s (4 * p)) (s (4 * p + 1)) (s (4 * p + 2)) (s (4 * p + 3))
      = stamp s p + 4 * D := by
  unfold stamp; omega

/-! ## One period: five samples with at most one change among them -/

/-- At most one change in `w0 w1 w2 w3 w4`. -/
def oneChange (w0 w1 w2 w3 w4 : Bool) : Prop :=
  ((w0 ≠ w1) → w1 = w2 ∧ w2 = w3 ∧ w3 = w4) ∧
  ((w1 ≠ w2) → w2 = w3 ∧ w3 = w4) ∧
  ((w2 ≠ w3) → w3 = w4)

instance (w0 w1 w2 w3 w4 : Bool) : Decidable (oneChange w0 w1 w2 w3 w4) := by
  unfold oneChange; infer_instance

/-- With at most one change, the period has an edge exactly when the change is a rise, and
    the quarter is then the place of the first 1. -/
theorem window (w0 w1 w2 w3 w4 : Bool) (h : oneChange w0 w1 w2 w3 w4) :
    ((w4 = true ∧ w0 = false) ↔
      ((w1 = true ∧ w0 = false) ∨ (w2 = true ∧ w1 = false) ∨
       (w3 = true ∧ w2 = false) ∨ (w4 = true ∧ w3 = false))) ∧
    (w1 = true ∧ w0 = false → quarter w1 w2 w3 w4 = 0) ∧
    (w2 = true ∧ w1 = false → quarter w1 w2 w3 w4 = 1) ∧
    (w3 = true ∧ w2 = false → quarter w1 w2 w3 w4 = 2) ∧
    (w4 = true ∧ w3 = false → quarter w1 w2 w3 w4 = 3) := by
  revert h
  cases w0 <;> cases w1 <;> cases w2 <;> cases w3 <;> cases w4 <;> unfold oneChange quarter <;> decide

/-- The same for a falling edge, which `ts.sv` finds with the samples inverted: with at most
    one change, the period's last sample is 0 after a 1 exactly when the change is a fall,
    and the quarter of the inverted samples is then the place of the first 0. -/
theorem window_fall (w0 w1 w2 w3 w4 : Bool) (h : oneChange w0 w1 w2 w3 w4) :
    ((w4 = false ∧ w0 = true) ↔
      ((w1 = false ∧ w0 = true) ∨ (w2 = false ∧ w1 = true) ∨
       (w3 = false ∧ w2 = true) ∨ (w4 = false ∧ w3 = true))) ∧
    (w1 = false ∧ w0 = true → quarter (!w1) (!w2) (!w3) (!w4) = 0) ∧
    (w2 = false ∧ w1 = true → quarter (!w1) (!w2) (!w3) (!w4) = 1) ∧
    (w3 = false ∧ w2 = true → quarter (!w1) (!w2) (!w3) (!w4) = 2) ∧
    (w4 = false ∧ w3 = true → quarter (!w1) (!w2) (!w3) (!w4) = 3) := by
  revert h
  cases w0 <;> cases w1 <;> cases w2 <;> cases w3 <;> cases w4 <;> unfold oneChange quarter <;> decide

/-! ## From the window to the stream -/

theorem prev_succ (s : Samples) (k : Nat) : prev s (k + 1) = s k := by
  simp [prev]

/-- Transitions four apart leave at most one change in a period's window. -/
theorem oneChange_of_apart (s : Samples) (h : apart s 4) (p : Nat) :
    oneChange (prev s (4 * p)) (s (4 * p)) (s (4 * p + 1)) (s (4 * p + 2)) (s (4 * p + 3)) := by
  have t : ∀ j, j < 4 → prev s (4 * p + j) ≠ s (4 * p + j) → ∀ i, j < i → i < 4 →
      prev s (4 * p + i) = s (4 * p + i) := by
    intro j hj hc i hi hi4
    have := h (4 * p + j) (4 * p + i) (by omega) (by omega) hc
    simp only [trans, ne_eq, Decidable.not_not] at this
    exact this
  have p1 : prev s (4 * p + 1) = s (4 * p) := prev_succ s _
  have p2 : prev s (4 * p + 2) = s (4 * p + 1) := prev_succ s _
  have p3 : prev s (4 * p + 3) = s (4 * p + 2) := prev_succ s _
  have t0 := t 0 (by omega); have t1 := t 1 (by omega); have t2 := t 2 (by omega)
  simp only [Nat.add_zero] at t0
  refine ⟨fun hc => ⟨?_, ?_, ?_⟩, fun hc => ⟨?_, ?_⟩, fun hc => ?_⟩
  · have := t0 hc 1 (by omega) (by omega); rw [p1] at this; exact this
  · have := t0 hc 2 (by omega) (by omega); rw [p2] at this; exact this
  · have := t0 hc 3 (by omega) (by omega); rw [p3] at this; exact this
  · have := t1 (by rw [p1]; exact hc) 2 (by omega) (by omega); rw [p2] at this; exact this
  · have := t1 (by rw [p1]; exact hc) 3 (by omega) (by omega); rw [p3] at this; exact this
  · have := t2 (by rw [p2]; exact hc) 3 (by omega) (by omega); rw [p3] at this; exact this

/-- Every rising transition gives an edge in its own period, stamped with its instant. -/
theorem rising_gives_edge (s : Samples) (h : apart s 4) (e : Nat) (he : rising s e) :
    edge s (e / 4) ∧ stamp s (e / 4) = e := by
  have w := window _ _ _ _ _ (oneChange_of_apart s h (e / 4))
  obtain ⟨hiff, q0, q1, q2, q3⟩ := w
  have pe : prev s e = false := he.2
  have se : s e = true := he.1
  have hp := Nat.div_add_mod e 4
  have hm := Nat.mod_lt e (show 4 > 0 by omega)
  have p1 : prev s (4 * (e / 4) + 1) = s (4 * (e / 4)) := prev_succ s _
  have p2 : prev s (4 * (e / 4) + 2) = s (4 * (e / 4) + 1) := prev_succ s _
  have p3 : prev s (4 * (e / 4) + 3) = s (4 * (e / 4) + 2) := prev_succ s _
  unfold edge stamp
  rcases (show e % 4 = 0 ∨ e % 4 = 1 ∨ e % 4 = 2 ∨ e % 4 = 3 by omega) with r | r | r | r
  · have ee : e = 4 * (e / 4) := by omega
    rw [ee] at pe se
    exact ⟨hiff.mpr (Or.inl ⟨se, pe⟩), by rw [q0 ⟨se, pe⟩]; omega⟩
  · have ee : e = 4 * (e / 4) + 1 := by omega
    rw [ee, p1] at pe; rw [ee] at se
    exact ⟨hiff.mpr (Or.inr (Or.inl ⟨se, pe⟩)), by rw [q1 ⟨se, pe⟩]; omega⟩
  · have ee : e = 4 * (e / 4) + 2 := by omega
    rw [ee, p2] at pe; rw [ee] at se
    exact ⟨hiff.mpr (Or.inr (Or.inr (Or.inl ⟨se, pe⟩))), by rw [q2 ⟨se, pe⟩]; omega⟩
  · have ee : e = 4 * (e / 4) + 3 := by omega
    rw [ee, p3] at pe; rw [ee] at se
    exact ⟨hiff.mpr (Or.inr (Or.inr (Or.inr ⟨se, pe⟩))), by rw [q3 ⟨se, pe⟩]; omega⟩

/-- Every edge comes from a rising transition in its period. -/
theorem edge_from_rising (s : Samples) (h : apart s 4) (p : Nat) (hp : edge s p) :
    ∃ e, rising s e ∧ e / 4 = p := by
  have w := window _ _ _ _ _ (oneChange_of_apart s h p)
  have p1 : prev s (4 * p + 1) = s (4 * p) := prev_succ s _
  have p2 : prev s (4 * p + 2) = s (4 * p + 1) := prev_succ s _
  have p3 : prev s (4 * p + 3) = s (4 * p + 2) := prev_succ s _
  rcases w.1.mp ⟨hp.1, hp.2⟩ with r | r | r | r
  · exact ⟨4 * p, ⟨r.1, r.2⟩, by omega⟩
  · exact ⟨4 * p + 1, ⟨r.1, by rw [p1]; exact r.2⟩, by omega⟩
  · exact ⟨4 * p + 2, ⟨r.1, by rw [p2]; exact r.2⟩, by omega⟩
  · exact ⟨4 * p + 3, ⟨r.1, by rw [p3]; exact r.2⟩, by omega⟩

/-- No two rising transitions in one period, so edges and rising transitions correspond one
    to one. -/
theorem one_rising_per_period (s : Samples) (h : apart s 4) (e f : Nat)
    (he : rising s e) (hf : rising s f) (hef : e / 4 = f / 4) : e = f := by
  have a := rising_gives_edge s h e he
  have b := rising_gives_edge s h f hf
  rw [hef] at a; omega

/-! ## A sample that resolved the wrong way

`t` is the input as it was, `s` as it was sampled. A sample is wrong only next to a
transition of `t` (the sampler whose instant was closest to the edge), never two in a row,
and `t`'s transitions are six instants apart (3.75 ns), after two instants of 0. -/

structure Glitched (t s : Samples) : Prop where
  apart6 : apart t 6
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
    (hne : a ≠ c) (h1 : c < a + 6) (h2 : a < c + 6) : ¬ trans t a := by
  intro ha
  rcases Nat.lt_or_gt_of_ne hne with h | h
  · exact g.apart6 a c h (by omega) ha hc
  · exact g.apart6 c a h (by omega) hc ha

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

/-- The samples' transitions are four instants apart, so `rising_gives_edge` and
    `edge_from_rising` hold for them. -/
theorem glitch_apart (g : Glitched t s) : apart s 4 := by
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
    one edge, stamped within a quarter of its instant, and every edge is one of these. -/
theorem glitch (g : Glitched t s) :
    (∀ e, rising t e → ∃ p, edge s p ∧ stamp s p ≤ e + 1 ∧ e ≤ stamp s p + 1) ∧
    (∀ p, edge s p → ∃ e, rising t e ∧ stamp s p ≤ e + 1 ∧ e ≤ stamp s p + 1) := by
  have a4 := glitch_apart g
  refine ⟨fun e he => ?_, fun p hp => ?_⟩
  · obtain ⟨e', he', h1, h2⟩ := glitch_rising g e he
    obtain ⟨ed, st⟩ := rising_gives_edge s a4 e' he'
    exact ⟨e' / 4, ed, by omega, by omega⟩
  · obtain ⟨e', he', hp'⟩ := edge_from_rising s a4 p hp
    obtain ⟨e, he, h1, h2⟩ := glitch_rising' g e' he'
    have st := (rising_gives_edge s a4 e' he').2
    rw [hp'] at st
    exact ⟨e, he, by omega, by omega⟩

end TsSpec.Edge
