import TsSpec.Driver

namespace TsSpec.Driver
open Bus

/-- Poll sites in driver source order. Timeouts in microseconds.
The startup poll can wait for measurement and a previous switch.
NOW uses an in-device timeout and needs no polling loop. -/
def polls : List (List Job × Nat) :=
  [([.disable],200), ([.cancel],200), ([.disable],200), ([.disable],1000), ([.switch],200000),
   ([.measure,.switch],300000), ([.switch],200000), ([.disable],200),
   ([.calibrate],200000), ([.disable],200), ([.disable],200), ([.calibrate],200000)]

def budget (jobs : List Job) := (jobs.map Job.limit).sum

theorem margins : ∀ p ∈ polls, budget p.1 + 100000 ≤ p.2 * 1000 := by decide

theorem poll_safe (jobs : List Job) (us device overhead : Nat)
    (site : (jobs,us) ∈ polls) (onTime : device ≤ budget jobs)
    (allow : overhead < us * 1000 - budget jobs) :
    device + overhead < us * 1000 := by
  have h : budget jobs + 100000 ≤ us * 1000 := margins _ site
  omega

end TsSpec.Driver
