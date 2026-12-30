import TsSpec.Epoch
import TsSpec.Micro.Contract
import TsSpec.Micro.Sampler

namespace TsSpec.Micro

/-- The multiphase decoder meets the sampler timing obligation after
pipeline fill, within an epoch containing no counter wrap. -/
theorem Sampler.past (s : Sampler.State 12 4) (cnt : BitVec 64) (a x : Edge.Samples) (rest : Nat → Edge.Samples)
    (linear : cnt.toNat + 8 < 2^64) :
    (Sampler.tick (Sampler.pipeline s cnt a x rest)).toNat ≤ (cnt + 8).toNat := by
  have eq := congrArg Event.Event.tick (Sampler.alignment s cnt a x rest 0).2
  simp only [Timestamp.decode] at eq
  have bound : 8#64 ≤ cnt + 8 := by
    change (8#64).toNat ≤ (cnt + 8).toNat
    simp [BitVec.toNat_add, Nat.mod_eq_of_lt linear]
  rw [eq]
  split <;> change (_ : BitVec 64) ≤ cnt + 8 <;> bv_decide

namespace Integrated

theorem fifo (s : System.State) (p : System.Pins) (h : System.History)
    (a : System.Access) (f : Bool) (valid : System.valid s) :
    ∀ r ∈ (Ring.view (System.step s p a ⟨f,true⟩).fifo).fifo,
      r ∈ (Ring.view s.fifo).fifo ∨ System.arriving s = some r := by
  rw [System.queue s p h a f valid]
  simp only [System.expected, Bus.Background.advance, System.effects, System.background,
    System.view]
  intro r mem
  cases clear : a.clear
  · simp [clear, Event.insert] at mem
    rcases mem with old | add
    · left
      split at old
      · generalize Ring.view s.fifo = q at *
        cases q with
        | mk fifo latch => cases fifo <;> simp [Event.evt] at old ⊢ <;> simp [old]
      · exact old
    · exact Or.inr add
  · simp [clear, Event.clear] at mem

theorem history (s : State) (src : Sources) (h h' : System.History)
    (i : Input) (e : Edges) (inv : Invariant s src) (run : i.resetN)
    (past : Bus.History System.device s.reg.counter.toNat (System.view (shared s) h) src)
    (sample : ∀ k r, e.fast → Capture.sample k (System.captureIn (shared s) i.p k) = some r →
        r.tick.toNat ≤ s.reg.counter.toNat)
    (nowrap : s.reg.counter.toNat + e.fast.toNat < 2^64) :
    let t := step s e i
    Bus.History System.device t.reg.counter.toNat (System.view (shared t) h')
      (advance s src h i e) := by
  have count : (step s e i).reg.counter.toNat = s.reg.counter.toNat + e.fast.toNat := by
    cases sys : e.sys <;> cases fast : e.fast <;>
      simp [step, System.step, Fabric.step, shared, sys, fast, BitVec.toNat_add] at nowrap ⊢ <;> omega
  dsimp only
  rw [consistent, count]
  refine .edge past _ (System.background_legal _ _ _ _ _ inv.2.2 inv.2.1)
    ⟨rfl, fun _ _ => ⟨Or.inl rfl, Or.inl rfl⟩⟩
    (System.sources (shared s) i.p h e src inv.2.2) sample ?_
  intro r mem
  cases e with
  | mk f sys =>
    cases sys
    · exact Or.inl mem
    · simp only [step, run] at mem
      exact (fifo (shared s) i.p h (command i) f inv.1 r mem).imp_right (fun a => ⟨rfl,a⟩)

theorem start_history (s : State) (i : Input) (f : Bool) (h : System.History)
    (init : initial s) (low : i.resetN = false) :
    let t := step s ⟨f,true⟩ i
    Bus.History System.device t.reg.counter.toNat (System.view (shared t) h)
      (advance s (fun _ => {}) h i ⟨f,true⟩) := by
  have no (c : Capture.State) (k : Nat) (j : Capture.Input) (cfg : Capture.initial c) :
      Capture.issue k c ⟨f,true⟩ j = none := by
    simp [Capture.issue, Capture.selected, Capture.matching, cfg.2.1, cfg.2.2.2.1]
  apply Bus.History.start
  · simp [System.view, shared, step, System.step, Ring.view, Ring.step, Ring.level, Ring.empty, low]
  · intro k
    obtain ⟨_,_,_,_,_,left,right⟩ := init
    have cfg : Capture.initial (System.lane (shared s) k) := by
      unfold System.lane
      split
      · exact left
      · exact right
    simp [advance, System.advance, Bus.Source.next, no _ _ _ cfg, Option.or]

end Integrated
end TsSpec.Micro
