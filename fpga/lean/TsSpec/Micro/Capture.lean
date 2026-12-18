import TsSpec.Micro.Clock
import TsSpec.Channels

/-! A divided input channel. With a zero divisor the same machine
selects every matching edge. The disable ping is shared by all channels. -/
namespace TsSpec.Micro.Capture

structure State where
  rising : Sync Bool
  falling : Sync Bool
  ack : Sync Bool
  request : Bool
  wireReq : Sync Bool
  data : BitVec 66
  edge : Bool
  remaining : BitVec 24
  misses : BitVec 4
  encoded : BitVec 4
  counts : Sync (BitVec 4)
  previous : BitVec 4
  ping : Bool
  outward : Sync Bool
  pong : Bool
  inward : Sync Bool
  disabled : Bool
  seen : Bool
  idle : Bool

def initial (s : State) : Prop :=
  s.rising.first = false ∧ s.rising.last = false ∧ s.falling.first = false ∧
  s.falling.last = false ∧ s.ack.first = false ∧ s.ack.last = false ∧
  s.request = false ∧ s.wireReq.first = false ∧ s.wireReq.last = false ∧
  s.edge = false ∧ s.remaining = 0 ∧ s.misses = 0 ∧ s.encoded = 0 ∧
  s.ping = false ∧ s.outward.first = false ∧ s.outward.last = false ∧
  s.pong = false ∧ s.inward.first = false ∧ s.inward.last = false ∧
  s.disabled = false ∧ s.seen = false ∧ s.idle = false

structure Input where
  resetN : Bool
  rising : Bool
  falling : Bool
  ack : Bool
  hit : Bool
  fall : Bool
  tick : BitVec 64
  bin : BitVec 2
  divisor : BitVec 24

def gray (x : BitVec 4) := x ^^^ (x >>> 1)
def binary (x : BitVec 4) := x ^^^ (x >>> 1) ^^^ (x >>> 2) ^^^ (x >>> 3)
def delta (s : State) := binary s.counts.last - s.previous
def off (i : Input) := !i.rising && !i.falling
def idle (s : State) (i : Input) := s.idle && off i
def matching (s : State) (i : Input) :=
  i.hit && (bif i.fall then s.falling.last else s.rising.last)
def selected (s : State) (i : Input) := matching s i && s.remaining == 0
def free (s : State) := s.request == s.ack.last

def step (s : State) (e : Edges) (i : Input) : State :=
  let take := e.fast && selected s i && free s
  let miss := e.fast && selected s i && !free s
  let quiet := !s.rising.last && !s.falling.last
  let reload := bif selected s i then i.divisor else s.remaining - 1
  let phase := bif matching s i then reload else bif quiet then 0 else s.remaining
  let returned := s.inward.last == s.ping
  { rising := if e.fast then s.rising.push i.rising else s.rising
    falling := if e.fast then s.falling.push i.falling else s.falling
    ack := if e.fast then s.ack.push i.ack else s.ack
    request := s.request ^^ take
    wireReq := if e.sys then s.wireReq.push s.request else s.wireReq
    data := bif take then i.bin ++ i.tick else s.data
    edge := bif take then i.fall else s.edge
    remaining := bif e.fast then phase else s.remaining
    misses := bif miss then s.misses + 1 else s.misses
    encoded := bif e.fast then gray s.misses else s.encoded
    counts := if e.sys then s.counts.push s.encoded else s.counts
    previous := bif e.sys then binary s.counts.last else s.previous
    ping := s.ping ^^ (e.sys && returned)
    outward := if e.fast then s.outward.push s.ping else s.outward
    pong := bif e.fast then s.outward.last else s.pong
    inward := if e.sys then s.inward.push s.pong else s.inward
    disabled := bif e.fast && s.outward.last != s.pong then quiet else s.disabled
    seen := bif e.sys then i.resetN && off i && (returned || s.seen) else s.seen
    idle := bif e.sys then i.resetN && off i &&
      (bif returned then s.seen && s.disabled else s.idle) else s.idle }

theorem gray_difference (x n : BitVec 4) :
    binary (gray (x + n)) - binary (gray x) = n := by
  unfold binary gray
  bv_decide

theorem capture (s : State) (i : Input) (hit : selected s i) (room : free s) :
    let a := step s fast i
    a.request = !s.request ∧ a.data = i.bin ++ i.tick ∧ a.edge = i.fall ∧
      a.remaining = i.divisor ∧ a.misses = s.misses := by
  have m : matching s i = true := (Bool.and_eq_true_iff.mp hit).1
  simp [step, fast, hit, room, m]

theorem busy (s : State) (i : Input) (hit : selected s i) (held : free s = false) :
    let a := step s fast i
    a.request = s.request ∧ a.data = s.data ∧ a.edge = s.edge ∧
      a.remaining = i.divisor ∧ a.misses = s.misses + 1 := by
  have m : matching s i = true := (Bool.and_eq_true_iff.mp hit).1
  simp [step, fast, hit, held, m]

theorem held (s : State) (e : Edges) (i : Input) (blocked : free s = false) :
    let a := step s e i
    a.request = s.request ∧ a.data = s.data ∧ a.edge = s.edge := by
  simp [step, blocked]

theorem request_visible (s : State) (i j : Input) :
    (step (step s sys i) sys j).wireReq.last = s.request := rfl

theorem ack_visible (s : State) (i j : Input) :
    (step (step s fast i) fast j).ack.last = i.ack := rfl

/-- The disable acknowledgement samples the divider after the fast side
has seen both enables low, even when the counter had a partial period. -/
theorem phase_reset (s : State) (i : Input) (quiet : off i) :
    let a := step (step (step s fast i) fast i) fast i
    a.remaining = 0 ∧ a.pong = s.ping := by
  simp [off] at quiet
  simp [step, fast, Sync.push, matching, quiet.1, quiet.2]

/-- Four fast edges per system period. The last fast edge can be
coincident with the system edge or follow it. -/
def period (s : State) (i : Input) (aligned : Bool) :=
  let a := step (step (step s fast i) fast i) fast i
  if aligned then step a both i else step (step a sys i) fast i

def periods (i : Input) (aligned : Bool) : Nat → State → State
  | 0, s => s
  | n+1, s => period (periods i aligned n s) i aligned

set_option maxRecDepth 4096 in
set_option maxHeartbeats 1500000 in
theorem disable_bound (s : State) (i : Input) (quiet : off i) (run : i.resetN)
    (aligned : Bool) :
    let a := periods i aligned 7 s
    idle a i = true ∧ a.remaining = 0 := by
  have offBits := quiet
  simp [off] at offBits
  cases aligned <;>
    simp only [periods, period, step, fast, sys, both, idle, Sync.push, matching, offBits.1,
      offBits.2, quiet, run, Bool.false_eq_true, ite_true, ite_false, Bool.cond_true,
      Bool.cond_false] <;> bv_decide

end TsSpec.Micro.Capture
