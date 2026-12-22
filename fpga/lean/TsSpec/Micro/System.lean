import TsSpec.Micro.Calibration
import TsSpec.Micro.Capture
import TsSpec.Micro.Fabric
import TsSpec.Micro.Periodic
import TsSpec.Micro.Ring
import TsSpec.Micro.Snapshot

/-! The two-channel ts instance at its sampler and clock-controller ports.
An access is a full, aligned word with reset released. The bus master
holds a stalled access. All children sample the same pre-edge state. -/
namespace TsSpec.Micro.System
open TsSpec.Registers

def device : Bus.Device :=
  { channels := 2, logDepth := 1, freq := 400000000, bins := fun _ => 4
    refs := 4, divMask := 3, channelsOK := by decide, depthOK := by decide
    freqOK := by decide, binsOK := by intros; decide }

structure State where
  reg : Fabric.State
  fifo : Ring.State
  a : Capture.State
  b : Capture.State
  snap : Snapshot.State
  cal : Calibration.State
  pulse : Periodic.State

structure Pins where
  pll : Bool
  done : Bool
  current : BitVec 3
  failure : Bool
  lost : Bool
  present : BitVec 7
  measured : Bool
  pins : BitVec 2
  calIn : Bool
  hit : BitVec 2
  fall : BitVec 2
  ticks : BitVec 128
  bins : BitVec 4

structure Access where
  word : Fin 64
  wr : Bool
  value : Bus.Word

def Access.offset (a : Access) := 4 * a.word.val
def Access.address (a : Access) := BitVec.ofNat 8 a.offset
def Access.sel (a : Access) (o : Nat) := a.offset == o
def Access.write (a : Access) (o : Nat) := a.wr && a.sel o
def Access.read (a : Access) (o : Nat) := !a.wr && a.sel o
def Access.clear (a : Access) := a.write CLEAR && a.value.getLsbD 0

theorem Access.select (a : Access) (o : Nat) (bound : o < 256) :
    a.sel o = ((a.address &&& 0xfc) == BitVec.ofNat 8 o) := by
  have size : a.offset < 256 := by unfold System.Access.offset; omega
  have aligned : a.address &&& 0xfc = a.address := by
    have all : ∀ j : Fin 64, (BitVec.ofNat 8 (4*j.val) &&& 0xfc) = BitVec.ofNat 8 (4*j.val) := by decide
    exact all a.word
  rw [aligned]
  apply Bool.eq_iff_iff.mpr
  simp only [System.Access.sel, beq_iff_eq, System.Access.address, ← BitVec.toNat_inj,
    BitVec.toNat_ofNat, Nat.mod_eq_of_lt size, Nat.mod_eq_of_lt bound]

def pair (lo hi : Bool) := BitVec.ofBool hi ++ BitVec.ofBool lo

def captureIn (s : State) (p : Pins) (k : Nat) : Capture.Input :=
  ⟨true, s.reg.enable.getLsbD k, s.reg.falling.getLsbD k, s.fifo.ack.getLsbD k,
   p.hit.getLsbD k, p.fall.getLsbD k, p.ticks.extractLsb' (64*(1-k)) 64,
   p.bins.extractLsb' (2*(1-k)) 2, s.reg.dividers.extractLsb' (24*(1-k)) 24⟩

def idle (s : State) (p : Pins) :=
  pair (Capture.idle s.a (captureIn s p 0)) (Capture.idle s.b (captureIn s p 1))

def snapIn (s : State) (a : Access) : Snapshot.Input :=
  ⟨true, Fabric.busy s.reg, a.clear, a.read NOW_LO, s.reg.counter⟩

def wires (s : State) (p : Pins) (a : Access) : Fabric.Input :=
  { resetN := true, addr := a.address, rd := !a.wr, wr := a.wr, value := a.value, bytes := 15
    pll := p.pll, done := p.done, current := p.current, failure := p.failure, lost := p.lost
    present := p.present, measured := p.measured, pins := p.pins, calIn := p.calIn
    hit := p.hit, fall := p.fall
    ticks := p.ticks, bins := p.bins, idle := idle s p, edge := pair s.a.edge s.b.edge
    miss := Capture.delta s.a ++ Capture.delta s.b
    req := pair s.a.wireReq.last s.b.wireReq.last, payload := s.a.data ++ s.b.data
    ack := s.fifo.ack, empty := Ring.empty s.fifo, level := Ring.level s.fifo
    evt := Ring.header s.fifo, latch := s.fifo.latch, missed := s.fifo.missed
    stall := Snapshot.stall s.snap (snapIn s a)
    nowBad := s.snap.failed, nowLo := Snapshot.low s.snap, nowHi := s.snap.high
    status := Periodic.status s.pulse, pend := s.pulse.ie && s.pulse.pend
    output := s.pulse.pin, target := s.pulse.target, width := s.pulse.width
    calBusy := s.cal.busy, calDone := s.cal.done, calChannel := s.cal.channel
    counts := s.cal.packed, mask := s.cal.mask, mux := s.cal.mux, calRun := s.cal.run }

def fifoIn (s : State) (p : Pins) (a : Access) : Ring.Input :=
  let i := wires s p a
  ⟨true, a.clear, Fabric.busy s.reg, Fabric.resync s.reg, a.read EVT,
    i.req, i.edge, i.miss, i.payload⟩

def calIn (s : State) (p : Pins) (a : Access) : Calibration.Input :=
  ⟨true, Fabric.busy s.reg, Fabric.lock s.reg, a.write CAL && a.value.getLsbD 8,
    a.value.extractLsb' 0 5, idle s p, p.hit, p.fall, p.bins⟩

def pulseIn (s : State) (p : Pins) (a : Access) : Periodic.Input :=
  ⟨true, p.pll, Fabric.lock s.reg, Fabric.busy s.reg, a.write PEROUT,
    a.write TARGET_LO, a.write TARGET_HI, a.write WIDTH_LO, a.write WIDTH_HI, a.value, 0xffffffff⟩

def step (s : State) (p : Pins) (a : Access) (e : Edges)
    (resetN : Bool := true) : State :=
  ⟨Fabric.step s.reg e {wires s p a with resetN}, Ring.step s.fifo e {fifoIn s p a with resetN},
    Capture.step s.a e {captureIn s p 0 with resetN}, Capture.step s.b e {captureIn s p 1 with resetN},
    Snapshot.step s.snap e {snapIn s a with resetN}, Calibration.step s.cal e {calIn s p a with resetN},
    Periodic.step s.pulse e {pulseIn s p a with resetN}⟩

/-- NOW_LO has already left the device. The history variables retain
that word and count accepted snapshots. Neither drives the hardware. -/
structure History where
  low : Bus.Word
  serial : Nat

def remember (h : History) (a : Access) (word : Bus.Word) : History :=
  if a.read NOW_LO then ⟨word, h.serial+1⟩ else h

def divs (r : Fabric.State) (k : Nat) : BitVec 24 :=
  if k = 0 then r.dividers.extractLsb' 24 24 else
  if k = 1 then r.dividers.extractLsb' 0 24 else 0

def histogram (c : Calibration.State) : Bus.Calibration :=
  ⟨c.channel.toNat, c.busy, c.done, fun k => if c.done then (c.frozen k).zeroExtend 32 else 0⟩

def view (s : State) (h : History) : Bus.State :=
  { missed := fun k => if k < 2 then s.fifo.missed.extractLsb' (8*(1-k)) 8 else 0
    queue := Ring.view s.fifo, irq := s.reg.irqEnable
    enable := s.reg.enable.zeroExtend 32, falling := s.reg.falling.zeroExtend 32
    disabled := (pair s.a.idle s.b.idle).zeroExtend 32, div := divs s.reg
    remaining := fun k => if k = 0 then s.a.remaining.toNat else if k = 1 then s.b.remaining.toNat else 0
    ch := s.reg.ch.toNat, calbin := s.reg.index.toNat, cal := histogram s.cal
    pulse := Periodic.view s.pulse, locked := Fabric.lock s.reg, switching := Fabric.busy s.reg
    requested := s.reg.selection, active := s.reg.active, failed := s.reg.failed
    lost := s.reg.lost || Fabric.lostNow s.reg, measured := s.reg.health.last.getLsbD 1
    resetSeen := s.reg.resetSeen, nowFailed := s.snap.failed
    snapshot := s.snap.high ++ h.low, serial := h.serial }

def response (s : State) (h : History) (a : Access) : Bus.Response :=
  { tag := h.serial, tick := s.snap.sample
    elapsed := if Snapshot.expired s.snap then 10000 else s.snap.elapsed.toNat * 10
    other := bif a.sel REFOK then (s.reg.present.last.extractLsb' 0 4).zeroExtend 32 else
      bif a.sel REFFREQ then 10000000 else 0 }

def transaction (s : State) (h : History) (a : Access) :=
  if a.wr then Bus.write device (view s h) a.offset a.value
  else Bus.read device (view s h) a.offset (response s h a)

end TsSpec.Micro.System
