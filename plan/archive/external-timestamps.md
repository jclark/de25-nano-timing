# From a sampled edge to a PTP event

> Archived. The [sampler](../../doc/sampler.md) now supplies whole ticks and bins. This plan retains the worked examples and the comparison with the prototypes.

[Interface 0.1](../../doc/interface.md) gives the driver an event
`(channel, falling, tick, bin)`. The FPGA identifies the interval containing
the edge. The driver estimates the time within that interval and converts it
to PHC time. See the
[register layout](../../doc/interface.md#access-and-discovery).

## Ticks and bins

Tick `t` starts when the counter loads `t`. At 400 MHz it lasts 2.5 ns.
Each channel divides a tick into `B` intervals numbered from 0 to `B − 1`
in order of increasing edge time. Widths may differ and `B` need not be
a power of two. For each channel, the event bin, calibration histogram
index and centre table index all name the same interval. A common shift
of all the intervals belongs in [skew](../skew-calibration.md).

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
a property of that sampler. The [edge proof](../../fpga/lean/TsSpec/Edge.lean)
does not establish it for a different decoder.

### Delay-line TDC

A [delay line](../delay-line.md) can measure
how far an edge has travelled by the next clock edge. An earlier edge
has had more time to travel. The FPGA decoder must account for that
direction, the actual order of tap delays and the tick boundary.
Raw tap numbers stay inside the sampler.

For example, suppose a channel resolves 100 intervals. An edge in the
last interval before the counter loads 101 gives tick 100, bin 99.
The driver looks up centre 99 for that channel. It can handle a four-bin
channel alongside it using exactly the same calculation. Include this
combination when checking the event format and calibration table access.

### Tick and bin field separation

On the previous prototype EVT returned valid, channel and direction. EVT_LO and EVT_HI
together carried `B × (p + 4) + q` in 64 bits. Subtracting
`4 × B + 1` removes four periods of pipeline delay and backs up one
sample to the start of the bin. Dividing the result by `B` gives the tick
and taking the remainder gives the bin. The two implementations make
different choices even though their counters run at the same rate.

| Prototype | Units/s in FREQ | Subtract | Bits left for ticks | Output grid in units |
|---|---:|---:|---:|---:|
| Four phases (previous prototype) | 1,600,000,000 | 17 | 62 | 4 |
| Eight phases (`eight-phase`, `c000371`) | 3,200,000,000 | 33 | 61 | 8 |

The [800 MHz trial](../../board/de25-nano/test-fourphase/place800.sh) used two
sampler clocks and left little timing margin. The eight-phase prototype
combines two groups of four samples from 800 MHz clocks and delays the
counter copy (`event_cnt`) to match the extra stage.
Its driver derives the correction from the number of samples. A further
pipeline stage could change the correction without changing the bin count.

The combined count packs cheaply for powers of two. Its low bits are an
index even when the bins are unequal. Treating them as elapsed time would
give the wrong answer. Sixteen bins at 400 MHz would also overflow the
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

The [PTP core patch](https://github.com/jclark/linux/commit/23169f571cbec129255518d07ab93bf2ffd55608)
and the MCTC driver support fractional external timestamps. Both driver
builds return the same rounded nanoseconds. With patched headers the
driver also supplies a signed correction in units of 2⁻³² ns. For example,
100.625 ns arrives as 101 ns with a correction of −0.375 ns. The
[host tests](../../doc/build.md#comparing-implementations) cover both layouts.
See [reading timestamps](../../doc/install.md#reading-timestamps) for the request.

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
[fractional timestamps](../../doc/install.md#reading-timestamps)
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

## Responsibilities

### Enabling an input

The [driver](../../kernel/driver/mctc_main.c) disables both directions of a
changed channel under the lock, waits for IDLE, reads MISSED and takes
NOW before enabling the new directions. A gap is allowed. Old records
can remain in the queue. Accept only matching directions at or after
the new snapshot within one counter epoch.

### Sampling, capture and transfer

* **Sampler.** In the four-phase design `ts_capv` samples the input.
  After alignment, a change from `last_f` to `v2[i][3]` selects an edge.
  `quarter` counts zeros for a rise and ones for a fall. The [sampler](../../doc/sampler.md)
  receives the switched input and owns placement and phase alignment.
  Associate the sample group with its original period and apply the
  borrow above in hardware. A shared pair of delayed counter values
  for `p` and `p − 1` avoids a subtractor per channel. The sampler
  owns this alignment even if the final selection is pipelined.
* **Calibration.** The hardware counts rising edges by the same bin
  before division, with the selected channel disabled and no events
  injected. The driver checks completion and counts, computes the centres
  and installs a complete table under the lock. Keep the old table on
  failure, initially equal bins. Use equal centres also when CAL is absent.
  A supplied table can replace them. Use one table for both polarities.
* **Capture.** Apply the active edge mask and, where present, select the
  first matching edge and then every `DIV + 1` matching edges, sharing the
  divider across polarities. A selected edge advances the divider even if
  lost. Skipped edges do not count as misses. Hold one complete record
  per channel until acknowledged (`req_f`, `ack_s`, `ack_f`). A further
  selected edge while busy is a miss. Never overwrite the held record.
* **Transfer.** The current arbiter takes at most one waiting channel
  per system clock, starting after the previous winner and wrapping at
  the last channel. A continuously pending request wins within one
  round of successful insertions. Reset, CLEAR and clock
  resynchronisation restart the round. When full it leaves records
  pending, even on a simultaneous pop. A full FIFO alone does not lose
  the next edge on a free channel. Require stable data across the
  handshake and one insertion per acknowledged transfer in normal
  service. Preserve channel order. Across channels allow any arbitration
  order, including a later edge first.

The [Gray counters](../../doc/how-it-works.md#timestamp-resolution)
preserve multiple misses between system clock samples. A difference of 1
in a wrapping byte could still mean 257 misses.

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
   interrupt a read sequence and invalidate the time base. Check sticky RESET and the clock flags after HI. Only
   reinitialisation may clear that evidence.
5. While interrupts are enabled, a nonempty queue or the output's enabled
   pending bit asserts a level interrupt, allowing for register latency.
   `mctc_irq` services the output first, reads up to twice the advertised
   depth or until invalid, then services the output again and checks misses
   if it popped anything. The bound is driver policy. A queue still holding
   events must keep requesting service.

### Converting a record

After reading both words, check clock health, channel and bin bounds,
selection and cutoff before indexing a table.
The PTP event carries the channel index. Direction is needed for filtering
even though the current PTP event omits it.

Use the table and PHC mapping current under the lock at conversion, including for
an event preceding a rate change or time step. A step therefore shifts
queued timestamps too. This policy needs no history of old mappings.

Let `A` be the anchor time in units of 2⁻³² ns at tick `a`, and `M₀`
and `M` the nominal and adjusted durations of one tick in those units.
For centre `c` and signed skew `s` in the same units, calculate

    T = A + (tick − a) × M + floor((c − s) × M / M₀)
    ns = floor((T + 2³¹) / 2³²)
    fraction = T − ns × 2³²

The driver keeps the fraction on rate changes and rejects results
outside the PTP range. The current driver uses zero skew. Both kernel builds use the same
rounded ns. Halfway rounds up, giving the representable correction −2³¹.
Split into seconds and nanoseconds after rounding.

## First proof and review

[TsSpec.Event](../../fpga/lean/TsSpec/Event.lean) models the FIFO as a list
and the latch as a 64-bit value. `evt` returns an optional header.
`readOne` reads and rejoins the two 32-bit words, allowing arbitrary
lists of successful insertions before either word. `read_empty` and
`read_head` prove the returned value and the entire remaining state.
`read_prefix` proves that with continued service an entry with `k`
predecessors comes out on read `k + 1`, regardless of later insertions.
It assumes the bus completes each operation, a single reader and no CLEAR
or reset during the trace.

[Protocol](../../fpga/lean/TsSpec/Protocol.lean) executes the driver's
offset reads on the [bus model](../../fpga/lean/TsSpec/Bus.lean), deriving
the final status check across insertions, reset and lock loss. The
channel and bin limits and FIFO depth come from discovery. [Accounting](../../fpga/lean/TsSpec/Accounting.lean)
models pending requests, grants, misses and reconfiguration.
[Arbitration](../../fpga/lean/TsSpec/Arbitration.lean) proves the grant bound
for any number of channels. The [timestamp theorem](../../fpga/lean/TsSpec/Multiphase.lean)
relates resolved samples to PHC time. For a selected edge with a free
slot, it derives insertion and arrival at the head given an intact
crossing and continued space and reads in the same service interval.
See the [verification guide](../../doc/build.md#comparing-implementations)
for the RTL and C checks.
