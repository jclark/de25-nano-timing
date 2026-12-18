# From a sampled edge to a PTP event

Draft for [architecture review](architecture.md). Give the driver an event
`(channel, falling, tick, bin)`. The FPGA identifies the interval containing
the edge. The driver estimates the time within that interval and converts it
to PHC time. Keep the three reads and the level interrupt. See the
[proposed register layout](../interface.md#access-and-discovery).

## What a tick and a bin mean

Tick `t` starts when the counter loads `t`. At 400 MHz it lasts 2.5 ns.
Each channel divides a tick into `B` intervals numbered from 0 to `B − 1`
in order of increasing edge time. Widths may differ and `B` need not be
a power of two. For each channel, the event bin, calibration histogram
index and centre table index all name the same interval. A common shift
of all the intervals belongs in [skew](calibration.md#skew-calibration).

### Four or eight phases

Bin `i` starts at sample `i` and ends at the next sample. The last bin
ends at sample 0 of the next tick. Use sample 0 as the nominal origin.

If the first sample at the new level is sample `q` of period `p`, report

| Sample | Tick | Bin |
|---|---|---|
| `q > 0` | `p` | `q − 1` |
| `q = 0` | `p − 1` | `B − 1` |

Use the same rule for either edge and for the calibration histogram.
This assumes ordered samples and a resolvable transition. Which transitions
a sampler can resolve, including its response to an uncertain sample, is
a property of that sampler. The [four-phase proof](../fpga/lean/TsSpec/Edge.lean)
does not establish it for a different decoder.

### Carry-chain TDC

A [delay line](subnanosecond.md#a-tdc-in-the-fpga-design) can measure
how far an edge has travelled by the next clock edge. An earlier edge
has had more time to travel. The FPGA decoder must account for that
direction, the actual order of tap delays and the tick boundary.
Raw tap numbers stay inside the sampler.

For example, suppose a channel resolves 100 intervals. An edge in the
last interval before the counter loads 101 gives tick 100, bin 99.
The driver looks up centre 99 for that channel. It can handle a four-bin
channel alongside it using exactly the same calculation. Include this
combination when checking the event format and calibration table access.

### Why separate them?

Today EVT returns valid, channel and direction. EVT_LO and EVT_HI
together carry `B × (p + 4) + q` in 64 bits. Subtracting
`4 × B + 1` removes four periods of pipeline delay and backs up one
sample to the start of the bin. Dividing the result by `B` gives the tick
and taking the remainder gives the bin. The two implementations make
different choices even though their counters run at the same rate.

| Prototype | Units/s in FREQ | Subtract | Bits left for ticks | Output grid in units |
|---|---:|---:|---:|---:|
| [Four phases](../fpga/src/ts.sv) | 1,600,000,000 | 17 | 62 | 4 |
| Eight phases (`eight-phase`, `c000371`) | 3,200,000,000 | 33 | 61 | 8 |

The experiment combines two groups of four samples from 800 MHz clocks
and delays the counter copy (`event_cnt`) to match the extra stage.
Its driver derives the correction from the number of samples. A further
pipeline stage could change the correction without changing the bin count.

The combined count packs cheaply for powers of two. Its low bits are an
index even when the bins are unequal. Treating them as elapsed time would
give the wrong answer. Sixteen bins at 400 MHz would also overflow today's
32-bit FREQ. With separate fields the queue must carry extra bits, but the
counter keeps all 64 bits and the driver can use the same arithmetic for
any number of bins.

For the new interface advertise the counter frequency in ticks per second
and a positive bin count per channel, even without a calibration engine.
A single shared count suffices when all channels agree. Validate the
interface version, channel and FIFO limits, frequency, bin counts and
available table lengths before enabling interrupts. Reject unsupported
geometry and unversioned prototypes. Give the new interface a distinct
identity so an old driver cannot silently read ticks as quarters.

* **NOW and the optional hub** return the same counter in whole ticks.
  Keep the independent NOW snapshot latch and a bounded wait. All ones
  becomes a legal tick, so indicate failure separately in status. The hub
  operation validates both raw captures against their brackets. Retry if
  the PHC mapping changes across the capture.
* **Periodic output** takes a target tick and a width in ticks. Round the
  requested time to the nearest tick. The grid stays at 2.5 ns in both
  examples. The output rises when the counter loads the target. No input
  delay, bin correction or skew applies to these operations.

## Two events

Both examples use the nominal rate and zero skew. The numbers are chosen
so that the centres are exact in units of 2⁻³² ns.

**Four unequal bins.** On channel 2 the calibration counts are
`1024 1024 512 1536`. With `n` counts in a bin, `s` before it and `N` in
all, the centre is `2.5 × (2s + n) / (2N)` ns. The table is
`0.3125 0.9375 1.40625 2.03125`. The previous period ended low and all
four samples in period 101 are high. The prototype records 420.
Subtracting 17 gives 403, or `4 × 100 + 3`.

The new reads give `(valid, 2, rising, 3)` and tick 100. With tick 100
anchored at 999,999,998 ns the event is at 1,000,000,000.03125 ns.
Linux gets 1 s and 0 ns, with a signed correction of +134,217,728 if
[fractional timestamps](subnanosecond.md#fractional-external-timestamps)
are available. A channel enabled at tick 101 would discard this event.

**Eight equal bins.** On channel 7 the previous period ended high and the
samples in period 101, earliest first, are `11111100`. The first low is
sample 6. The experiment records 846. Subtracting 33 gives 813, or
`8 × 101 + 5`. The new reads give `(valid, 7, falling, 5)` and tick 101.
The centre is `5.5 × 2.5 / 8 = 1.71875` ns. Suppose the anchor has moved
to tick 102 at 1,000,000,003 ns before the interrupt. The event time is
`1,000,000,003 − 2.5 + 1.71875 = 1,000,000,002.21875` ns. Linux gets
1 s and 2 ns with correction +939,524,096. This needs a signed difference
even though both ticks are unsigned.

## Who guarantees what?

The following trace starts from [ts.sv](../fpga/src/ts.sv) and the
[Linux driver](../kernel/driver/ptp_jclark_mctc.c). Each section gives the
proposed rule where the prototype leaves a gap.

### Enabling an input

`mctc_enable` defaults to rising, checks falling-edge support and, under
the driver lock, checks readiness, clock health and calibration ownership.
For a new selection it reads the channel's MISSED byte, then NOW as
`since[ch]`, then writes ENABLE and FALLING with readbacks to flush posted
writes. Repeating the same selection keeps the baseline. Disabling clears
the masks. Neither operation flushes the FIFO.

The two masks cross to the counter clock separately. A readback confirms
a bus write, and the sampler can still be using the old mask. For example,
when changing from falling to rising, a fall after NOW but before FALLING
clears can pass today's IRQ filter. It checks the channel and the corrected
count but ignores the direction in EVT.

Propose that the driver disable both edges of a changed channel first.
Have hardware acknowledge when the sampler has seen both off and reset
its divider. Bound the wait and fail the enable on timeout. Then take the
baseline and snapshot and enable the new selection. Allow a gap during
reconfiguration. Drain old records normally, accepting only the selected
directions with `tick ≥ since[ch]` while enabled. Compare ticks before
calibration or skew. This works because NOW is on a tick boundary, assuming
no counter wrap or reset during service. The cutoff concerns the decoded
interval. It cannot distinguish physical edges within a bin.

### Sampling, capture and transfer

* **Sampler.** In the four-phase design `ts_capv` samples the input.
  After alignment, a change from `last_f` to `v2[i][3]` selects an edge.
  `quarter` counts zeros for a rise and ones for a fall. Keep the input
  switch, placement-sensitive registers and phase alignment together.
  Associate the sample group with its original period and apply the
  borrow above in hardware. A shared pair of delayed counter values
  for `p` and `p − 1` would avoid a subtractor per channel. The sampler
  owns this alignment even if the final selection is pipelined.
* **Calibration.** The hardware counts rising edges by the same bin
  before division, with the selected channel disabled and no events
  injected. The driver checks completion and counts, computes the centres
  and installs a complete table under the lock. Keep the old table on
  failure, initially equal bins. Today's driver requires four bins at
  400 MHz with CAL and uses the corrected sample time without CAL.
  Propose equal centres also when CAL is absent. A supplied table can
  replace them. Use one table for both polarities as today.
* **Capture.** Apply the active edge mask and, where present, select the
  first matching edge and then every `DIV + 1` matching edges, sharing the
  divider across polarities. A selected edge advances the divider even if
  lost. Skipped edges do not count as misses. Hold one complete record
  per channel until acknowledged (`req_f`, `ack_s`, `ack_f`). A further
  selected edge while busy is a miss. Never overwrite the held record.
* **Transfer.** The current arbiter takes at most one waiting channel
  per system clock, lowest index first. When full it leaves records
  pending, even on a simultaneous pop. A full FIFO alone does not lose
  the next edge on a free channel. Require stable data across the
  handshake and one insertion per acknowledged transfer in normal
  service. Preserve channel order. Across channels allow any arbitration
  order, including a later edge first.

Today `miss_f` toggles on each busy miss. Two toggles between system
samples can cancel. Even with perfect transfer, an 8-bit MISSED delta
of 1 could mean 257 misses. `mctc_check_missed` reports the difference
modulo 256 for enabled channels after a nonempty drain. For exact
accounting require a lossless crossing within the advertised input
limits, or a sticky indication that the count is unreliable. Keep an
unbounded tally in the model. Software can recover the exact delta only
with reliable transfer, no clearing and fewer than 256 increments between
observations.

### Queue and registers

Use ordered, single 32-bit accesses. At acceptance of a read, the FIFO
and register block must obey these rules.

1. EVT on a nonempty queue removes its head, returns valid with its
   channel, direction and bin, and latches its tick. EVT on empty returns
   invalid and leaves the latch alone. A simultaneous insertion goes
   behind the old contents. An empty read can therefore be followed
   immediately by a valid one.
2. EVT_LO and EVT_HI read the low and high halves of the latch without
   side effects. Insertions, NOW reads and CLEAR leave it alone. Only a
   successful pop or reset replaces it. The driver holds one lock across
   all three reads and excludes other readers, including diagnostic tools.
3. CLEAR empties the FIFO including an insertion on that cycle, zeros
   MISSED and clears the snapshot failure. Other held records and misses
   in transit may still appear. Use CLEAR during initialisation with
   capture stopped. A clock switch blocks insertion and the prototype
   counts requests discarded at resynchronisation as misses. Switch
   before establishing the PHC anchor.
4. Reset clears the queue, latch, enables and interrupt control. It can
   interrupt a read sequence and invalidate the time base. Add the
   [sticky reset indication](../TODO.md#register-interface). Check status
   after HI and before delivery. Discard the partial result and mark the
   clock bad on reset, lost lock or snapshot failure. Only reinitialisation
   may clear that evidence. Today's driver checks clock health once at
   drain entry and the hardware lacks the reset indication.
5. While interrupts are enabled, a nonempty queue or the output's enabled
   pending bit asserts a level interrupt, allowing for register latency.
   `mctc_irq` services the output first, reads up to twice the advertised
   depth or until invalid, then services the output again and checks misses
   if it popped anything. The bound is driver policy. A queue still holding
   events must keep requesting service.

### Converting a record

Today `mctc_irq` joins the two words and subtracts `MCTC_EVT_DELAY`
before comparing with `since[ch]`. With calibration, `mctc_event_ns`
uses the low two bits as the bin and clears them to get the period start.
It recovers the signed fraction discarded by `mctc_cyc2ns`, adds the
rate-adjusted centre and rounds the sum for `ptp_clock_event`.

With the proposed format, check clock health, channel and bin bounds,
selection and cutoff after reading both words and before indexing a table.
The PTP event carries the channel index. Direction is needed for filtering
even though the current PTP event omits it.

Keep the policy of `mctc_event_ns` for queued events. Use the complete
table and PHC mapping current under the lock at conversion, including for
an event preceding a rate change or time step. A step therefore shifts
queued timestamps too. This policy needs no history of old mappings.

Let `A` be the anchor time in units of 2⁻³² ns at tick `a`, and `M₀`
and `M` the nominal and adjusted durations of one tick in those units.
For centre `c` and signed skew `s` in the same units, calculate

    T = A + (tick − a) × M + floor((c − s) × M / M₀)
    ns = floor((T + 2³¹) / 2³²)
    fraction = T − ns × 2³²

Today's `mctc_adjfine` saves only whole nanoseconds at the new anchor.
Propose keeping the fraction on rate changes. Use wide signed intermediates
and reject results outside the PTP range. Skew defaults to zero and can
move the estimate outside its period. Both kernel builds use the same
rounded ns. Halfway rounds up, giving the representable correction −2³¹.
Split into seconds and nanoseconds after rounding.

## First proof and review

[TsSpec.Event](../fpga/lean/TsSpec/Event.lean) models the FIFO as a list
and the latch as a 64-bit value. `evt` returns an optional header.
`readOne` reads and rejoins the two 32-bit words, allowing arbitrary
lists of successful insertions before either word. `read_empty` and
`read_head` prove the returned value and the entire remaining state.
`read_prefix` proves that with continued service an entry with `k`
predecessors comes out on read `k + 1`, regardless of later insertions.
It assumes the bus completes each operation, a single reader and no CLEAR
or reset during the trace. A held channel also needs space and a turn
at arbitration. Fixed priority alone cannot guarantee that turn.

This proves retrieval of one queue entry. Filtering can still suppress a
PTP event. The model starts after arbitration and abstracts header packing.
For the next proof add `capture`, `miss`, `transfer` and `resync` with a
bounded FIFO and per-channel pending records. Interleave `clear` and
`reset` explicitly and model the driver's status check. Check the same
read sequence on RTL and in C as [planned](architecture.md#a-meaningful-lean-result-before-publication).
In particular, queue two events with different high words and make a
faulty HI read follow the new head. The existing
[handshake checks](../fpga/formal/ts10m_fv.sv) cover a different boundary.

Before implementing the draft, review the cost of the wider FIFO and delayed
tick selection, the disabled-channel acknowledgement, and the policy
for events queued across a PHC step.
