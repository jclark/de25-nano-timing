import TsSpec.Micro.Clock
import TsSpec.CalPort

/-! Two channels and four bins. All entries in the inactive bank are
private to the sequencer. The ROM and RAM use the same read address. -/
namespace TsSpec.Micro.Centers

structure State where
  lo : Nat → BitVec 32
  hi : Nat → BitVec 32
  haveLo : BitVec 4
  haveHi : BitVec 4
  total : BitVec 26
  cumulative : BitVec 19
  midpoint : BitVec 20
  manual : BitVec 64
  center : BitVec 34
  k : BitVec 2
  ram : Nat → BitVec 50
  stored : BitVec 50
  nominal : BitVec 7
  useRam : Bool
  inRange : Bool

structure Input where
  resetN : Bool
  idle : Bool
  ready : Bool
  command : BitVec 3
  requested : BitVec 5
  counting : Bool
  measured : Bool
  counts : BitVec 76
  selectCh : Bool
  wrLo : Bool
  wrHi : Bool
  data : BitVec 32
  ch : BitVec 5
  index : BitVec 16
  pop : Bool
  eventCh : BitVec 5
  eventBin : BitVec 2
  phase : BitVec 4
  auto : Bool
  busy : Bool
  done : Bool
  accept : Bool
  publish : Bool
  restore : Bool
  channel : BitVec 5
  active : BitVec 2
  custom : BitVec 2
  quotient : BitVec 64
  dividing : Bool

def initial (_ : State) := True
def period := 10737418240#64
def complete (s : State) (i : Input) := s.haveLo == 15 && s.haveHi == 15 && i.ch == i.requested
def enough (s : State) := (4096#26).ule s.total && s.total.ult 524288
def candidate (s : State) (i : Input) :=
  bif i.auto then (bif i.quotient.ult period then i.quotient else period - 1) else s.manual
def valid (s : State) (i : Input) :=
  (candidate s i).ult period && (s.k == 0 || (s.center.zeroExtend 64).ule (candidate s i))
def numerator (s : State) (i : Input) :=
  bif i.phase == 4 then s.midpoint.zeroExtend 64 * period + s.total.zeroExtend 64
  else (s.center.zeroExtend 64 <<< 16) + 5368709120#64
def denominator (s : State) (i : Input) :=
  bif i.phase == 4 then (s.total.zeroExtend 42 <<< 1) else period.setWidth 42

def pick {n : Nat} (a : Nat → BitVec n) (k : BitVec 2) :=
  bif k == 0 then a 0 else bif k == 1 then a 1 else bif k == 2 then a 2 else a 3
def lane (a : BitVec 2) (ch : Bool) := bif ch then a.getLsbD 1 else a.getLsbD 0
def reader (i : Input) := bif i.pop then i.eventCh.getLsbD 0 else i.ch.getLsbD 0
def index (i : Input) := bif i.pop then i.eventBin else i.index.setWidth 2
def lookup (s : State) (i : Input) :=
  let row := fun j => pick (fun k => s.ram (4*j+k)) (index i)
  bif reader i then (bif i.active.getLsbD 1 then row 3 else row 2) else
    (bif i.active.getLsbD 0 then row 1 else row 0)

def slot (s : State) (i : Input) :=
  let ch := i.channel.getLsbD 0
  BitVec.ofBool ch ++ BitVec.ofBool (!lane i.active ch) ++ s.k

def entry (s : State) (i : Input) :=
  s.center ++ (bif i.quotient.getLsbD 16 then 65535#16 else i.quotient.setWidth 16)

/-- Constant bits of the four equal positions and fractions are wires. -/
def rom (k : BitVec 2) := (k.zeroExtend 5 * 5 + 2) ++ k
def nominal (bits : BitVec 7) :=
  bits.extractLsb' 2 5 ++ 1#1 ++ 0#28 ++ bits.extractLsb' 0 2 ++ 1#1 ++ 0#13

theorem defaults : ∀ k : BitVec 2,
    let x := ((2*k.toNat+1)*10737418240 + 4) / 8
    nominal (rom k) = BitVec.ofNat 34 x ++ BitVec.ofNat 16 (Timestamp.encode 10737418240 x) := by
  decide

def read (s : State) := bif s.useRam then s.stored else nominal s.nominal
def value (s : State) := bif s.inRange then ((read s).extractLsb' 16 34).zeroExtend 64 else 0
def fraction (s : State) := (read s).setWidth 16

def step (s : State) (e : Edges) (i : Input) : State :=
  let clear := !i.resetN || i.selectCh || i.accept
  let wr := !clear && !i.busy && i.index.ult 4
  let mask := 1#4 <<< i.index
  let seen := fun (v : BitVec 4) en => bif clear then 0 else bif wr && en then v ||| mask else v
  let write := fun (v : Nat → BitVec 32) en j =>
    bif wr && en && i.index == BitVec.ofNat 16 j then i.data else v j
  let n := pick (fun j => i.counts.extractLsb' (19*(3-j)) 19) s.k
  if e.sys then
    {lo := write s.lo i.wrLo
     hi := write s.hi i.wrHi
     haveLo := seen s.haveLo i.wrLo
     haveHi := seen s.haveHi i.wrHi
     total := bif i.phase == 2 then s.total + n.zeroExtend 26 else bif i.accept then 0 else s.total
     k := bif i.phase == 9 then s.k + 1 else bif i.phase == 2 then s.k + 1 else
       bif i.accept then 0 else s.k
     cumulative := bif i.phase == 3 then s.cumulative + n else bif i.accept then 0 else s.cumulative
     midpoint := bif i.phase == 3 then (s.cumulative ++ 0#1) + n.zeroExtend 20 else s.midpoint
     manual := bif i.phase == 3 then pick s.hi s.k ++ pick s.lo s.k else s.manual
     center := bif i.phase == 6 then (candidate s i).setWidth 34 else s.center
     ram := fun j => bif i.phase == 9 && slot s i == BitVec.ofNat 4 j then entry s i else s.ram j
     stored := lookup s i
     nominal := rom (index i)
     useRam := lane i.custom (reader i)
     inRange := i.ch.ult 2 && i.index.ult 4}
  else s

theorem private_write (s : State) (i : Input) :
    let j := slot s i
    j.getLsbD 2 ≠ lane i.active (j.getLsbD 3) := by
  simp only [slot,lane]; bv_decide

end TsSpec.Micro.Centers
