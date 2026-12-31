import TsSpec.Micro.Transaction

namespace TsSpec.Micro.Public
open Engine Registers

private theorem widen {m n : Nat} (y : BitVec m) : BitVec.ofNat n y.toNat = y.setWidth n := by
  apply BitVec.eq_of_toNat_eq
  simp

theorem phase_at (v : Valid s) (c : Bool) (k : K) :
    (visible s.eng c k).setWidth 16 =
      BitVec.ofNat 16 (Timestamp.encode P (value (visible s.eng c k))) := by
  obtain ⟨x,b,e⟩ := v.engine.table c k
  rw [e,decode x b]
  unfold packed
  bv_decide

theorem get (s : State) (ch : Nat) (k : K) :
    ((config s).active ch)[k.toNat]?.getD 0 = value (visible s.eng (ch == 1) k) := by
  rcases four k with rfl|rfl|rfl|rfl <;> rfl

def center (s : State) : BitVec 64 :=
  if s.raw.reg.ch.toNat ≥ 2 then 0 else
  BitVec.ofNat 64 (((config s).active s.raw.reg.ch.toNat)[s.raw.reg.index.toNat]?.getD 0)

theorem read_center (s : State) (i : Input) (f : Bool) (no : (table s i).pop = false) :
    Centers.value (step s ⟨f,true⟩ i).eng.d = center s := by
  let c := s.raw.reg.ch
  let k := s.raw.reg.index
  have pick : Centers.read (step s ⟨f,true⟩ i).eng.d =
      visible s.eng (c.getLsbD 0) (k.setWidth 2) := by
    change Centers.read (Engine.step s.eng (table s i)).d = _
    rw [sample]
    simp only [Centers.reader,Centers.index,Engine.data,no,Bool.cond_false]; rfl
  have ok : (step s ⟨f,true⟩ i).eng.d.inRange = (c.ult 2 && k.ult 4) := rfl
  unfold Centers.value
  rw [pick,ok]
  change _ = if c.toNat ≥ 2 then 0 else BitVec.ofNat 64 (((config s).active c.toNat)[k.toNat]?.getD 0)
  by_cases hi : c.toNat ≥ 2
  · simp [BitVec.ult,hi,show ¬ c.toNat < 2 by omega]
  by_cases endk : k.toNat < 4
  · have idx : (k.setWidth 2).toNat = k.toNat := by simp [Nat.mod_eq_of_lt endk]
    have eq : c.getLsbD 0 = (c.toNat == 1) := by
      have h : c < 2 := Nat.lt_of_not_ge hi
      rcases (show c = 0 ∨ c = 1 by bv_decide) with h|h <;> simp [h]
    have e := get s c.toNat (k.setWidth 2)
    rw [idx] at e
    rw [eq,ite_eq_right hi,e]
    unfold value
    rw [widen]
    simp [BitVec.ult,show c.toNat < 2 by omega,endk]
  · have out : ((config s).active c.toNat)[k.toNat]? = none :=
      List.getElem?_eq_none (by simp [config,line]; omega)
    simp [BitVec.ult,endk,hi,out]

def eventWord (s : State) :=
  if Ring.empty s.raw.fifo then 0 else
    (CalPort.event (config s) P (Ring.decode (Ring.head s.raw.fifo))).word

theorem pop (s : State) (i : Input) (f : Bool) (v : Valid s) (yes : (table s i).pop) :
    (bif (Ring.header s.raw.fifo).getLsbD 31 then
      (Ring.header s.raw.fifo).extractLsb' 16 16 ++ Centers.fraction (step s ⟨f,true⟩ i).eng.d
      else Ring.header s.raw.fifo) = eventWord s := by
  let x := Ring.head s.raw.fifo
  cases empty : Ring.empty s.raw.fifo
  · have e : Centers.read (step s ⟨f,true⟩ i).eng.d =
        visible s.eng (x.getLsbD 67) (x.extractLsb' 64 2) := by
      change Centers.read (Engine.step s.eng (table s i)).d = _
      rw [sample]
      simp only [Centers.reader,Centers.index,Engine.data,yes,Bool.cond_true]
      congr 1 <;> simp only [table,pins,Ring.header,empty,Bool.cond_false,x] <;> bv_decide
    have lane : (x.getLsbD 67) = ((x.extractLsb' 67 1).toNat == 1) := by
      rw [← show (x.extractLsb' 67 1 == 1) = ((x.extractLsb' 67 1).toNat == 1) by
        exact (show ∀ b : BitVec 1, (b == 1) = (b.toNat == 1) by decide) _]
      bv_decide
    unfold Centers.fraction eventWord
    rw [e,phase_at v,lane]
    simp only [Ring.header,empty,Bool.cond_false,Bool.false_eq_true,ite_false,CalPort.event,
      Timestamp.Edge.word,Timestamp.pop,Ring.decode,Registers.pack,get,Int.toNat_natCast,x]
    simp only [widen]
    bv_decide
  · simp [eventWord,Ring.header,empty]


def reply (s : State) (h : System.History) (a : System.Access) :=
  let b := bus s h
  let raw := (Bus.read System.device (System.view (Integrated.shared s.raw) h)
    a.offset (System.response (Integrated.shared s.raw) h a)).1
  if a.sel EVT then eventWord s else
  if a.sel CAL then b.cal.word else
  if a.sel CAL_COUNT && !(s.port.histogram && s.eng.c.done) then 0 else
  if a.sel CAL_LO then CalPort.read (config s) System.device b.ch b.calbin CAL_LO else
  if a.sel CAL_HI then CalPort.read (config s) System.device b.ch b.calbin CAL_HI else
  if a.sel CAL_NAME0 then CalPort.read (config s) System.device b.ch b.calbin CAL_NAME0 else
  if a.sel CAL_NAME1 then CalPort.read (config s) System.device b.ch b.calbin CAL_NAME1 else
  if a.sel CAL_NAME2 then CalPort.read (config s) System.device b.ch b.calbin CAL_NAME2 else
  if a.sel CAL_NAME3 then CalPort.read (config s) System.device b.ch b.calbin CAL_NAME3 else raw

theorem mux (s : State) (i : Input) (f : Bool) (r : Input) (run : i.resetN)
    (rd : i.a.wr = false) :
    let t := step s ⟨f,true⟩ i
    let raw := t.raw.reg.result
    let x := Centers.value t.eng.d
    let yes := s.raw.reg.ch.ult 2
    let a := i.a
    result t r =
      if a.sel EVT then
        (bif raw.getLsbD 31 then raw.extractLsb' 16 16 ++ Centers.fraction t.eng.d else raw)
      else if a.sel CAL then
        0#21 ++ BitVec.ofBool s.eng.c.done ++ BitVec.ofBool (CalControl.busy s.eng.c) ++ 0#4 ++ s.eng.c.channel
      else if a.sel CAL_COUNT && !(s.port.histogram && s.eng.c.done) then 0
      else if a.sel CAL_LO then x.extractLsb' 0 32
      else if a.sel CAL_HI then x.extractLsb' 32 32
      else if a.sel CAL_NAME0 then (bif yes then 0x5f6e6962 else 0)
      else if a.sel CAL_NAME1 then (bif yes then 0x746e6563 else 0)
      else if a.sel CAL_NAME2 then (bif yes then 0x00737265 else 0)
      else if a.sel CAL_NAME3 then 0 else raw := by
  have no : (portIn s i).accept = false := by
    simp [portIn,go,CalControl.accept,Engine.control,table,Port.command,Port.write,pins,rd]
  have p : (step s ⟨f,true⟩ i).port = Port.step s.port ⟨f,true⟩ (portIn s i) := rfl
  simp only [← Bool.cond_eq_ite]
  simp only [result,Port.result,p,Port.step,no,ite_true,
    System.Access.select _ EVT (by decide),System.Access.select _ CAL (by decide),
    System.Access.select _ CAL_COUNT (by decide),System.Access.select _ CAL_LO (by decide),
    System.Access.select _ CAL_HI (by decide),System.Access.select _ CAL_NAME0 (by decide),
    System.Access.select _ CAL_NAME1 (by decide),System.Access.select _ CAL_NAME2 (by decide),
    System.Access.select _ CAL_NAME3 (by decide)]
  simp only [portIn,pins,run,EVT,CAL,CAL_COUNT,CAL_LO,CAL_HI,CAL_NAME0,CAL_NAME1,CAL_NAME2,CAL_NAME3]
  bv_decide

theorem read (s : State) (src : Integrated.Sources) (h : System.History) (i : Input) (f : Bool)
    (inv : Invariant s src) (run : i.resetN) (rd : i.a.wr = false) (active : i.active)
    (ready : System.accepted (Integrated.shared s.raw) i.a) (r : Input) :
    result (step s ⟨f,true⟩ i) r = reply s h i.a := by
  have rawActive : (rawIn s i).active := by simp [rawIn,active,rd]
  have raw : (step s ⟨f,true⟩ i).raw.reg.result =
      (Bus.read System.device (System.view (Integrated.shared s.raw) h)
        i.a.offset (System.response (Integrated.shared s.raw) h i.a)).1 := by
    have e := (Integrated.implements_bus s.raw (rawIn s i) h f inv.1.1 inv.1.2.1 run rawActive ready).2.1
    have wr : (rawIn s i).a.wr = false := rd
    simp only [wr,Bool.false_eq_true,ite_false] at e
    exact e
  have sel : (table s i).pop = i.a.sel EVT := by
    rw [System.Access.select _ EVT (by decide)]; rfl
  rw [mux s i f r run rd]
  simp only [reply]
  cases evt : i.a.sel EVT
  · rw [read_center s i f (sel.trans evt),raw]
    have word : (bus s h).cal.word =
        0#21 ++ BitVec.ofBool s.eng.c.done ++ BitVec.ofBool (CalControl.busy s.eng.c) ++ 0#4 ++ s.eng.c.channel := by
      simp only [bus,Bus.Calibration.word,BitVec.ofNat_toNat]
      rfl
    rw [word]
    have ch : (bus s h).ch = s.raw.reg.ch.toNat := rfl
    have idx : (bus s h).calbin = s.raw.reg.index.toNat := rfl
    simp only [ch,idx,CalPort.read,CAL_LO,CAL_HI,CAL_NAME0,CAL_NAME1,CAL_NAME2,CAL_NAME3,
      center,show System.device.channels = 2 from rfl]
    by_cases bad : s.raw.reg.ch.toNat ≥ 2
    · simp [BitVec.ult,bad,show ¬s.raw.reg.ch.toNat < 2 by omega]; rfl
    · simp [BitVec.ult,bad,show s.raw.reg.ch.toNat < 2 by omega]; rfl
  · have addr : i.a.offset = EVT := by simpa [System.Access.sel] using evt
    rw [raw,addr]
    simp only [Bus.read,ite_true,← Ring.output,System.view,Integrated.shared]
    exact pop s i f inv.2 (sel.trans evt)

/-- The driver projection can carry its own skew and private staging.
Only the pre-edge active banks affect the word returned by EVT. -/
theorem eventWord_rows (s : State) (h : System.History) (port : CalPort.State)
    (banks : ∀ j, j < 2 → port.active j = (config s).active j) :
    eventWord s = (CalPort.pop System.device (bus s h) port).1 := by
  have queue : (bus s h).queue = Ring.view s.raw.fifo := rfl
  unfold CalPort.pop
  rw [queue]
  cases empty : Ring.empty s.raw.fifo
  · simp only [eventWord,Ring.view,empty,Bool.false_eq_true,ite_false]
    have row : port.active (Ring.decode (Ring.head s.raw.fifo)).header.channel =
        (config s).active (Ring.decode (Ring.head s.raw.fifo)).header.channel :=
      banks _ ((Ring.head s.raw.fifo).extractLsb' 67 1).isLt
    cases Ring.level s.raw.fifo == 1 <;>
      simp only [CalPort.event,Timestamp.pop,ite_true,Bool.false_eq_true,ite_false,row] <;> rfl
  · simp only [eventWord,Ring.view,empty,ite_true]
    change 0 = pack (Event.evt (Ring.view s.raw.fifo)).1
    simp [Ring.view,empty,Event.evt,pack]

theorem eventWord_eq (s : State) (h : System.History) (port : CalPort.State)
    (banks : port.active = (config s).active) :
    eventWord s = (CalPort.pop System.device (bus s h) port).1 :=
  eventWord_rows s h port (fun j _ => congrFun banks j)

theorem read_evt (s : State) (src : Integrated.Sources) (h : System.History) (i : Input) (f : Bool)
    (inv : Invariant s src) (run : i.resetN) (rd : i.a.wr = false) (active : i.active)
    (ready : System.accepted (Integrated.shared s.raw) i.a) (evt : i.a.sel EVT)
    (r : Input) (port : CalPort.State) (banks : port.active = (config s).active) :
    result (step s ⟨f,true⟩ i) r = (CalPort.pop System.device (bus s h) port).1 := by
  rw [read s src h i f inv run rd active ready r,reply,ite_eq_left evt]
  exact eventWord_eq s h port banks

end TsSpec.Micro.Public
