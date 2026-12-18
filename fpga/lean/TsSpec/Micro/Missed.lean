import TsSpec.Micro.Gray
import TsSpec.Micro.Advance
import TsSpec.Missed

namespace TsSpec.Micro.System

/-- The delta belongs to the two observations now leaving the pipeline.
The source may already have advanced beyond this window. A pending
request discarded on resynchronisation is another miss. -/
theorem transfer (s : State) (p : Pins) (fastEdge : Bool) (k : Nat) (ch : k < 2)
    (base : Gray.Count) (w : Gray.Window) (debt : Bool)
    (limit : w.stable.toNat + w.edge.toNat ≤ 14)
    (prior : (if k = 0 then s.a else s.b).previous = base - Gray.inc debt)
    (seen : (if k = 0 then s.a else s.b).counts.last = Gray.sampled base w) :
    let drop := Fabric.resync s.reg && (Ring.pending s.fifo (offer s)).getLsbD k
    Bus.Transfer (background s p fastEdge) k debt.toNat
      (w.stable.toNat + w.edge.toNat + drop.toNat) (Gray.owed base w).toNat := by
  left
  have eq := Gray.delta_exact base w debt limit
  let c := if k = 0 then s.a else s.b
  have n : (Capture.delta c).toNat + (Gray.owed base w).toNat =
      debt.toNat + w.stable.toNat + w.edge.toNat := by
    unfold Capture.delta c
    rw [prior, seen]; exact eq
  have m : (if k = 0 then Capture.delta s.a else Capture.delta s.b) = Capture.delta c := by
    unfold c; split <;> rfl
  simp only [background, ch, ite_true, m]
  generalize (Fabric.resync s.reg && (Ring.pending s.fifo (offer s)).getLsbD k) = drop
  have lt := (Capture.delta c).isLt
  cases drop <;> simp [BitVec.toNat_add] <;> omega

end TsSpec.Micro.System
