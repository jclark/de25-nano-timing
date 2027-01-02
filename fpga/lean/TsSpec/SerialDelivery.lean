import TsSpec.Delivery
import TsSpec.Micro.Serdes

namespace TsSpec.Driver.Delivery
open Bus Registers Micro.Array Micro.Serdes

/-- Connection at the sampler boundary. The data wires are don't-care
unless the decoder reports an edge. -/
def connected {d : Device} (m : Sample d) (k : Fin d.channels) (r : Result) :=
  match r with
  | .edge t i f => m.hit k ∧ (m.value k).tick = t ∧ (m.value k).bin.val = i ∧
                    (m.value k).fall = f
  | _ => !m.hit k

/-- A single change in the window between successive words determines the exact
record reported in a healthy, quiet service pass. The host must service
the interrupt and the holding slot must be free at the capture edge. -/
theorem serial_delivery {d : Device} (depth : d.depth ≤ 128)
    {a z : Front d} {x : Beat d} {k : Fin d.channels}
    {period n : Nat} {phc : PHC} {b : Boundary}
    (word : Micro.Serdes.Word (d.bins k.val)) (first : Bool) (i : Nat)
    (edge : changes word first = [i])
    (wired : connected x.sample k (decode word first))
    (fast : x.edges.fast) (free : Micro.Capture.free (a.lanes k))
    (undivided : (a.lanes k).remaining = 0)
    (enabled : (bif word.bits.getLsbD i then (a.lanes k).falling.last else (a.lanes k).rising.last) = true)
    (history : Session d period phc b) (pos : 0 < period) (fits : period ≤ 2^64)
    (initial : b.hw = view a.dev) (live : Lifetime.admitted b.life .irq)
    (valid : ∀ e ∈ b.hw.queue.fifo, d.valid e) (on : b.hw.irq) (good : b.ram.bad = false)
    (ord : ordered a) (legal : x.Legal a) (settled : Settled a k)
    (fresh : (b.ram.cfg.since k).toNat ≤ word.tick.toNat)
    (window : Window d k (x.next a) z n) (enough : d.channels + 2 ≤ n)
    (entry : readStatus d (view z.dev)) (frac : Bool)
    (range : InRange b ⟨⟨k.val,word.bits.getLsbD i,i⟩,word.tick⟩) :
    InterruptHigh (view z.dev) ∧ ∃ t count out,
      Pass d b.ram (drainLimit d.depth) (view z.dev) t count out ∧
      Session d period phc {b with hw := t} ∧ 0 < count ∧ count ≤ 128 ∧
      Reported d b frac (view z.dev) count out ⟨⟨k.val,word.bits.getLsbD i,i⟩,word.tick⟩ := by
  rw [(exact_hit word first word.tick i (word.bits.getLsbD i)).mpr ⟨edge,rfl,rfl⟩] at wired
  obtain ⟨hit,tick,bin,fall⟩ := wired
  have taken : accepted a x.sample x.edges k := by
    simp only [accepted, Micro.Crossing.accepted, Micro.Capture.selected, Micro.Capture.matching,
      Micro.Array.control, fast, hit, fall, enabled, undivided, free, beq_self_eq_true, Bool.and_self]
  have record : (x.sample.value k).record =
      ⟨⟨k.val,word.bits.getLsbD i,i⟩,word.tick⟩ := by simp [Payload.record, tick, bin, fall]
  rw [← record] at range ⊢
  exact board_delivery depth history pos fits initial live valid on good ord legal taken
    settled (by rw [tick]; exact fresh) window enough entry frac range

end TsSpec.Driver.Delivery
