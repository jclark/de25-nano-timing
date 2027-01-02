// SPDX-License-Identifier: GPL-2.0-only
/* Arbitrary initial state and bus replies. Only the environment below
 * supplies assumptions. A poll represents its final observation. */
#include "linux.h"

enum decision {
	UNSUPPORTED, DISABLE, WAIT_READY, FAULT, BUSY, UNCHANGED, TIMEOUT, SNAPSHOT_FAULT, INSTALL
};
#include "contract.h"
_Static_assert(sizeof(contract)/sizeof(contract[0]) == 512, "enable table");

static char base[0x280];
static unsigned pos, length, errors;
static unsigned irq_trace;
static bool tracing_irq;
static unsigned sleep_begin, sleep_end;
static struct mctc *sleeping;
static u32 owner;
static bool shutting_down;

static void check_context(void)
{
	if (pos >= sleep_begin && pos < sleep_end) {
		assert(!locked);
		if (sleeping) {
			assert(sleeping->calibrating == owner);
			if (shutting_down) sleeping->ready = false;
		}
	} else {
		assert(locked);
	}
}
static struct access { unsigned off; u32 value; bool write; } script[32];

static void expect(unsigned off, u32 value, bool write)
{
	assert(length < 32);
	script[length++] = (struct access){ off, value, write };
}
static void rd(unsigned off, u32 value) { expect(off, value, false); }
static void wr(unsigned off, u32 value)
{
	u32 reply;
	expect(off, value, true);
	rd(12, reply); /* flush data are unspecified */
}
static void masks(bool falling, u32 up, u32 down)
{
	wr(0x18, up);
	if (falling)
		wr(0x3c, down);
}

u32 readl(void *p)
{
	if (tracing_irq && !pos) irq_trace = 10 * irq_trace + 2;
	check_context();
	assert(pos < length && !script[pos].write);
	assert(p == base + script[pos].off);
	return script[pos++].value;
}
void writel(u32 value, void *p)
{
	check_context();
	assert(pos < length && script[pos].write);
	assert(p == base + script[pos].off && value == script[pos].value);
	pos++;
}
void diagnostic(const char *fmt, ...) { errors++; }

static bool good(u32 word) { return (word & 0x28b) == 1; }

void enable(void)
{
	struct mctc m = { .base = base };
	unsigned ch, nch, flags, j, measurement;
	u32 rising, falling, reservation, status, cal, idle, miss, lo, hi, last;
	unsigned options;
	bool on = options & 1, ready = options & 2, bad = options & 4;
	bool has_fall = options & 8, has_pout = options & 16;
	u64 old_since;
	u8 old_miss;
	__CPROVER_assume(ch < nch && nch <= 32 && j < nch);
	__CPROVER_assume(has_fall || !falling);
	__CPROVER_assume(!bad || !(rising | falling));
	#ifdef TIMEOUT_WITNESS
	/* After a timed-out calibration, with every channel still disabled.
	 * Leave the choice of channel to the solver. */
	__CPROVER_assume(on && ready && !bad && flags == 2);
	__CPROVER_assume(!reservation && !rising && !falling);
	__CPROVER_assume(cal == (512 | ch) && status == 1);
#endif
	m.nch = nch;
	m.has_falling = has_fall;
	m.measurement = measurement;
	m.has_pout = has_pout;
	m.pout_on = has_pout && !bad;
	m.ready = ready;
	m.bad = bad;
	m.rising = rising;
	m.falling = falling;
	m.enabled = rising | falling;
	m.calibrating = reservation;
	m.since[j] = old_since;
	m.missed[j] = old_miss;
	struct ptp_clock_request rq = { .type = PTP_CLK_REQ_EXTTS,
		.extts = { .index = ch, .flags = flags } };

	u32 bit = 1U << ch;
	bool down = flags & 4, up = !down || (flags & 2);
	bool same = up == !!(rising & bit) && down == !!(falling & bit);
	bool busy = (cal & 512) && (cal & 31) == ch;
	unsigned index = (down && (!has_fall || (on && (measurement & bit)))) + 2*on + 4*ready + 8*(!bad && good(status))
		+ 16*!!(reservation & bit) + 32*busy + 64*same + 128*!!(idle & bit)
		+ 256*good(last);
	enum decision action = contract[index];
	int rc = 0;
	bool fault = action == FAULT || action == SNAPSHOT_FAULT;
	bool change = action == INSTALL || action == SNAPSHOT_FAULT || action == TIMEOUT;
	if (action == UNSUPPORTED)
		rc = -EOPNOTSUPP;
	if (action == WAIT_READY)
		rc = -EAGAIN;
	if (action == BUSY)
		rc = -EBUSY;
	if (action == TIMEOUT)
		rc = -ETIMEDOUT;
	if (action >= FAULT && !bad)
		rd(12, status);
	if (action >= BUSY)
		rd(0x98, cal);
	if (action == DISABLE || change) {
		rising &= ~bit;
		falling &= ~bit;
		masks(has_fall, rising, falling);
	}
	if (change)
		rd(0x84, idle);
	if (action == INSTALL || action == SNAPSHOT_FAULT) {
		rd(0x40 + (ch & ~3U), miss);
		rd(0x20, lo);
		rd(0x24, hi);
		rd(12, last);
	}
	if (fault) {
		rc = -EIO;
		rising = falling = 0;
		if (!bad) {
			masks(has_fall, 0, 0);
			if (has_pout)
				wr(0x6c, 0);
		}
	}
	if (action == INSTALL) {
		if (up) rising |= bit;
		if (down) falling |= bit;
		masks(has_fall, rising, falling);
		if (j == ch) {
			old_since = (u64)hi << 32 | lo;
			old_miss = miss >> (8*(ch & 3));
		}
	}
	int result = mctc_enable(&m.info, &rq, on);
	assert(result == rc);
	assert(pos == length && !locked && !m.lock);
	assert(m.rising == rising && m.falling == falling && m.enabled == (rising | falling));
	assert(m.bad == (bad || fault) && m.calibrating == reservation);
	assert(errors == (fault && !bad));
	assert(m.pout_on == (has_pout && !bad && !fault) && m.ready == ready);
	assert(m.nch == nch && m.has_falling == has_fall && m.has_pout == has_pout);
	assert(m.since[j] == old_since && m.missed[j] == old_miss);
	assert(!on || result || (!busy && !(reservation & bit)));
}

void pop(void)
{
	struct mctc_event event;
	u32 header, lo, hi, status;
	locked = 1;
	rd(0x28, header);
	if (header >> 31) {
		rd(0x2c, lo);
		rd(0x30, hi);
		rd(12, status);
	}
	int result = mctc_pop(base, &event);
	assert(pos == length);
	assert(result == (!(header >> 31) ? 0 : good(status) ? 1 : -EIO));
	if (result > 0) {
		assert(event.channel == (u8)(header >> 16));
		assert(event.phase == (header & 65535));
		assert(event.falling == !!(header & (1U << 30)));
		assert(event.tick == ((u64)hi << 32 | lo));
	}
}

void snapshot(void)
{
	struct mctc m = { .base = base };
	struct timespec64 ts;
	struct ptp_system_timestamp sts = {};
	u32 lo, hi, status;
	u64 ns, anchor;
	u32 frac;
	__CPROVER_assume(anchor <= ((u64)hi << 32 | lo));
	u64 delta = ((u64)hi << 32 | lo) - anchor;
	__CPROVER_assume(ns <= KTIME_MAX && delta <= KTIME_MAX - ns);
	m.mult = 1ULL << 32;
	m.anchor_frac = frac;
	m.anchor_ns = ns;
	m.anchor_cyc = anchor;
	rd(0x20, lo);
	rd(0x24, hi);
	rd(12, status);
	if (!good(status))
		masks(false, 0, 0);
	int ret = mctc_gettimex64(&m.info, &ts, &sts);
	assert(!locked && pos == length && sts.stage == 2);
	assert(ret == (good(status) ? 0 : -EIO) && m.bad == !good(status));
	if (!ret) {
		assert(converted == ns + delta);
	}
}

/* Cycles at 400 MHz, 2.5 ns per tick, written without a product. The
 * solver cannot compare products at an arbitrary rate: Lean and the Q32
 * comparison cover every rate. */
#define PERIOD_400MHZ (5ULL << 31)
static u64 cycles_400mhz(u64 tick) { return 2*tick + tick/2; }

/* Cycles of the snapshot tick, whatever the mapping, the result once the
 * clock is invalid and with no access once it already was. */
void cycles(void)
{
	unsigned choice;
	bool bad = choice & 1;
	struct mctc m = { .base = base, .bad = bad };
	struct timespec64 ts;
	struct ptp_system_timestamp sts = {};
	u32 lo, hi, status, frac;
	u64 mult, anchor, ns, base_mult = PERIOD_400MHZ;
	u64 tick = (u64)hi << 32 | lo;
	/* Within 2^63 ns of configuration, when the counter was zero (cycles_fit). */
	__CPROVER_assume(tick <= KTIME_MAX / 5 * 2);
	u64 want = cycles_400mhz(tick);
	m.mult = mult;
	m.base_mult = base_mult;
	m.anchor_frac = frac;
	m.anchor_ns = ns;
	m.anchor_cyc = anchor;
	if (!bad) {
		rd(0x20, lo);
		rd(0x24, hi);
		rd(12, status);
		if (!good(status))
			masks(false, 0, 0);
	}
	int ret = mctc_getcyclesx64(&m.info, &ts, &sts);
	assert(!locked && pos == length && sts.stage == (bad ? 0 : 2));
	assert(ret == (!bad && good(status) ? 0 : -EIO) && m.bad == (bad || !good(status)));
	if (!ret)
		assert(converted == want);
}

void disarm(void)
{
	struct mctc m = { .base = base };
	u32 first, last, status;
	locked = 1;
	rd(0x6c, first);
	if (first & 1) wr(0x6c, 0x22);
	rd(0x6c, last);
	if (last & 4) wr(0x6c, 0);
	int result = mctc_pout_disarm(&m, &status);
	assert(pos == length && errors == !!(last & 4));
	assert(result == ((last & 4) ? -EIO : 0));
	assert(result || status == last);
}

void timestamp(void)
{
	struct ptp_clock_event e;
	/* All values in the reachable signed range, including negative time. */
	mctc_q32 time;
	unsigned phase;
	s64 skew;
	__CPROVER_assume(time >= -((mctc_q32)1 << 108) && time < ((mctc_q32)1 << 108));
	__CPROVER_assume(phase < 65536);
	bool ok = mctc_timestamp(time, phase, skew, 1ULL << 32, 1ULL << 32, &e);
	mctc_q32 q = time + ((u64)phase << 16) - skew;
	assert(ok == (q >= 0 && (q + (1LL << 31)) >> 32 <= KTIME_MAX));
	if (ok) {
		mctc_q32 residual = q - ((mctc_q32)e.timestamp << 32);
		assert(residual >= -2147483648LL && residual <= 2147483647LL);
#ifdef FRACTIONAL
		assert(residual == e.timestamp_frac);
#endif
	}
}

void request(void)
{
	struct ptp_clock_time t;
	u64 result;
	bool ok = mctc_req_ns(&t, &result);
	bool range = t.sec >= 0 && t.nsec < 1000000000 &&
		(t.sec < 9223372036LL || (t.sec == 9223372036LL && t.nsec <= 854775807));
	assert(ok == range);
	assert(!ok || result == (u64)t.sec * 1000000000 + t.nsec);
}

void missed(void)
{
	struct mctc m = { .base = base };
	unsigned ch, nch;
	u8 before;
	u32 word, uncertain;
	__CPROVER_assume(ch < nch && nch <= 32);
	locked = 1;
	m.nch = nch;
	m.enabled = 1U << ch;
	m.missed[ch] = before;
	rd(0x40 + (ch & ~3U), word);
	rd(0x88, uncertain);
	mctc_check_missed(&m);
	u8 value = word >> (8*(ch & 3));
	assert(pos == length && m.missed[ch] == value);
	assert(errors == (value != before) + !!(uncertain & m.enabled));
}

void adjust(void)
{
	struct mctc m = { .base = base, .mult = 1ULL << 32 };
	u64 anchor, ns, now;
	s64 delta;
	u32 frac;
	__CPROVER_assume(anchor <= now && ns <= KTIME_MAX && now-anchor <= KTIME_MAX-ns);
	m.anchor_cyc = anchor;
	m.anchor_ns = ns;
	m.anchor_frac = frac;
	if (delta) {
		rd(0x20, (u32)now);
		rd(0x24, now >> 32);
	}
	rd(12, 1);
	int ret = mctc_adjtime(&m.info, delta);
	mctc_q32 expected = (mctc_q32)ns + (now-anchor) + delta;
	bool valid = expected >= 0 && expected <= KTIME_MAX;
	assert(!locked && pos == length && ret == (valid ? 0 : -ERANGE));
	assert(m.generation == (valid && delta));
	assert(m.anchor_frac == frac);
	if (valid)
		assert((mctc_q32)m.anchor_ns + now - m.anchor_cyc == expected);
	else
		assert(m.anchor_ns == ns && m.anchor_cyc == anchor);
}

void calibration(void)
{
	struct mctc_channel channels[32] = {};
	struct mctc m = { .base = base, .channels = channels, .base_mult = 1ULL << 32,
			  .ready = true, .nch = 32 };
	unsigned ch, opts;
	u32 enabled, reserved, cal, idle, start, finish, status, refused;
	__CPROVER_assume(ch < 32);
	owner = 1U << ch;
	channels[ch].can_calibrate = true;
	m.enabled = m.rising = enabled;
	m.calibrating = reserved;
	shutting_down = opts & 1;
	bool replace = opts & 2;
	u32 command = replace ? 4096 : opts & 4 ? 2048 : 256;
	sleeping = &m;
	rd(12, 1);
	int rc = -EBUSY;
	if (!reserved && !(enabled & owner)) {
		rd(0x98, cal);
		if (!(cal & 512)) {
			rd(0x84, idle);
			rc = -ETIMEDOUT;
			if (idle & owner) {
				expect(0x98, command | ch, true);
				rd(0x98, start);
				rc = -EIO;
				if (!(start & 1536) && (start & 31) == ch && replace) {
					rd(12, refused);
					if (good(refused))
						rc = -EINVAL;
					else
						masks(false, 0, 0);
				}
				if ((start & 1536) && (start & 31) == ch) {
					sleep_begin = length;
					rd(0x98, finish);
					if (finish & 512)
						rc = -ETIMEDOUT;
					else if ((finish & 31) == ch)
						rc = finish & 1024 ? 0 : replace ? -EINVAL : -EIO;
					sleep_end = length;
					if (shutting_down) rc = -EIO;
					else {
						rd(12, status);
						if (!good(status)) {
							rc = -EIO;
							masks(false, 0, 0);
						}
					}
				}
			}
		}
	}
	int result = mctc_apply(&m, ch, false, command);
	assert(locked && m.lock);
	release(&m.lock); /* cleanup of the returning scope */
	assert(pos == length && result == rc);
	assert(m.calibrating == reserved);
	assert(!channels[ch].skew_q32);
}

#ifdef CONFIG_ARM_ARCH_TIMER
void mdio(void)
{
	struct mctc_hub hub = { .base = base };
	unsigned first, divider;
	u64 capture, out;
	__CPROVER_assume(divider < 8 && (first == 12 || first == 16));
	hub.mdio_cr = divider;
	sleep_end = 20;
	for (unsigned n = 0; n < 4; n++) {
		unsigned k = 3 - n;
		rd(0x204, 0);
		expect(0x200, (21U << 16) | (first+k), true);
		expect(0x204, (divider << 19) | 0x430000, true);
		rd(0x204, 0);
		rd(0x204, (capture >> (16*k)) & 65535);
	}
	assert(!mctc_hub_read64(&hub, first, &out));
	assert(out == capture && pos == length);

	u64 lo, hi, sample;
	int rc = mctc_hub_validate(lo, out, hi);
	assert(rc == (lo > out || out > hi ? -EIO :
		      hi - lo > 65535 ? -EAGAIN : 0));
	/* Even arbitrary high words cannot disguise a different sample. */
	if (!rc && lo <= sample && sample - lo < 65536 &&
	    (out & 65535) == (sample & 65535))
		assert(out == sample);
}
#endif

static unsigned reports;
static struct ptp_clock_event reported;
void ptp_clock_event(struct ptp_clock *ptp, struct ptp_clock_event *e)
{
	assert(locked && ptp->live);
	reports++;
	reported = *e;
}

/* Trace digits, in order, as in DriverContract.lean. The first access
 * starts service and rearm must follow the final access. */
static void set_enabled(struct mctc_irq_control *ctl, bool enable)
{
	assert(locked);
	if (enable) {
		assert(pos == length);
		irq_trace = 10 * irq_trace + 3;
	} else {
		assert(!pos && !irq_trace);
		irq_trace = 1;
	}
}

void interrupt(void)
{
	struct mctc_irq_control control = { .set_enabled = set_enabled };
	struct mctc_channel channels[32] = {};
	struct ptp_clock ptp = { 1 };
	struct mctc m = { .base = base, .channels = channels, .ptp = &ptp,
		.fifo_depth = 2, .has_falling = true, .mult = 1ULL << 32, .base_mult = 1ULL << 32 };
	unsigned nch, ch, opts;
	u32 header, status, fraction;
	u64 tick, since;
	__CPROVER_assume(ch < nch && nch <= 32);
	m.nch = nch;
	m.since[ch] = since;
	m.enabled = 1U << ch;
	m.rising = opts & 1 ? m.enabled : 0;
	m.falling = opts & 1 ? 0 : m.enabled;
	fraction = header << 16;
	rd(12, 1);
	rd(0x28, header);
	bool valid = header >> 31;
	if (valid) {
		rd(0x2c, tick);
		rd(0x30, tick >> 32);
		rd(12, status);
		if (!good(status)) masks(true, 0, 0);
		rd(0x28, 0);
		if (good(status)) {
			rd(0x40 + (ch & ~3U), 0);
			rd(0x88, 0);
		}
	}
	bool controlled = opts & 2, ready = opts & 4;
	m.control = controlled ? &control : NULL;
	m.ready = ready;
	tracing_irq = true;
	int ret = mctc_irq(0, &m);
	assert(irq_trace == irq_contract[controlled + 2 * ready + 4 * m.bad]);
	assert(pos == length && !locked && ret == (valid ? IRQ_HANDLED : IRQ_NONE));
	assert(m.bad == (valid && !good(status)));
	bool send = valid && good(status) && (u8)(header >> 16) == ch &&
		!!(header & (1U << 30)) != !!(opts & 1) && tick >= since &&
		tick <= KTIME_MAX - (fraction >> 31);
	assert(reports == send);
	if (send) {
		assert(reported.index == ch && reported.type == PTP_CLOCK_EXTTS);
		assert(reported.timestamp == tick + (fraction >> 31));
#ifdef FRACTIONAL
		assert(reported.timestamp_frac == (s32)fraction);
#endif
	}
}

/* Stop exactly at entry to channel discovery by failing the next allocation.
 * This leaves INFO and FREQ entirely symbolic, including malformed devices. */
static struct mctc probed;
static struct resource resource;
static unsigned allocations;
void *devm_kcalloc(struct device *d, size_t n, size_t size, int flags)
{
	if (allocations++) return NULL;
	assert(n == 1 && size == sizeof(probed));
	return &probed;
}
void *devm_platform_get_and_ioremap_resource(struct platform_device *p, int i,
					     struct resource **r)
{
	assert(!i);
	*r = &resource;
	return base;
}
void discovery(void)
{
	struct platform_device p = {};
	u32 bytes, id, version, info, internal, freq;
	unsigned nch = (u8)info, log = (u8)(info >> 8), refs = (info >> 16) & 15;
	resource.size = bytes;
	int rc = -EINVAL;
	if (bytes >= 256) {
		rd(0, id);
		rc = -ENODEV;
		if (id == 0x4d435431) {
			rd(128, version);
			if (version == 2 || version == 3) {
				rd(4, info);
				if (nch && nch <= 32 && log && log <= 12 && refs <= 4) {
					rd(0x1c, internal);
					rc = -EINVAL;
					if (!((u64)internal >> nch) && (!(info & BIT(23)) ||
					    (version == 3 && (internal & BIT(nch - 1))))) {
						rd(8, freq);
						rc = -ERANGE;
						if (freq >= 1000000 && freq <= 1000000000) {
							rc = -ENOMEM;
							wr(16, 0);
							masks(info & BIT(20), 0, 0);
							if (info & BIT(21)) wr(0x6c, 0);
						}
					}
				}
			}
		}
	}
	sleep_end = length;
	if (rc == -ENOMEM && (info & BIT(23))) rd(0xbc, 0);
	int result = mctc_probe(&p);
	assert(pos == length && !locked && result == rc);
	assert((allocations > 1) == (rc == -ENOMEM));
	if (rc == -ENOMEM) {
		assert(probed.nch == nch && probed.fifo_depth == (1U << log));
		assert(probed.has_falling == !!(info & BIT(20)));
		assert(probed.has_pout == !!(info & BIT(21)));
	}
}

static unsigned attempts, snapshots, conversions, race;
static int capture_rc[3];
static u64 sample;

static int capture_result(void)
{
	int rc;
	__CPROVER_assume(rc == 0 || rc == -ETIMEDOUT || rc == -EAGAIN || rc == -EIO);
	return rc;
}

static int capture(struct mctc_capture *op, struct mctc *m, struct mctc_pair *pair)
{
	assert(!locked && attempts < 3 && snapshots == attempts+1);
	int rc = capture_rc[attempts];
	unsigned bit = 1U << attempts++;
	if (race & bit) {
		m->generation++;
		m->anchor_ns++;
	}
	if (rc)
		return rc;
	pair->tick = sample + attempts;
	pair->system = (struct system_counterval_t){ .cycles = sample - attempts, .cs_id = CSID_ARM_ARCH_COUNTER };
	return 0;
}
void ktime_get_snapshot_id(int id, struct system_time_snapshot *snap)
{
	assert(!locked && id == 2);
	snap->id = ++snapshots;
}
int get_device_system_crosststamp(int (*fn)(ktime_t *, struct system_counterval_t *, void *),
				  void *ctx, struct system_time_snapshot *snap,
				  struct system_device_crosststamp *cts)
{
	assert(!locked && snap->id == attempts);
	conversions++;
	return fn(&cts->device, &cts->system, ctx);
}
void cross(void)
{
	unsigned changes;
	u64 tick, generation;
	struct mctc_capture backend = { .read = capture };
	struct mctc m = { .base = base, .capture = &backend, .generation = generation,
		.mult = 1ULL << 32 };
	struct system_device_crosststamp cts = { .clock_id = 2 };
	__CPROVER_assume(tick >= 3 && tick < KTIME_MAX - 6);
	sample = tick;
	race = changes;
	int rc = -EAGAIN;
	unsigned n;
	for (n = 1; n <= 3; n++) {
		unsigned bit = 1U << (n-1);
		capture_rc[n-1] = capture_result();
		if (capture_rc[n-1]) {
			rc = capture_rc[n-1];
			break;
		}
		rd(12, 1);
		if (!(changes & bit)) {
			rc = 0;
			break;
		}
	}
	int result = mctc_getcrosststamp(&m.info, &cts);
	/* Only retry exhaustion returns -EAGAIN inside the scoped guard. */
	if (n > 3) release(&m.lock);
	assert(!locked && pos == length && attempts == min(n, 3U) && snapshots == attempts);
	assert(result == rc && conversions == !rc);
	if (!rc) {
		assert(cts.device == tick + n + (n-1));
		assert(cts.system.cycles == tick - n && cts.system.cs_id == CSID_ARM_ARCH_COUNTER);
	}
}

/* One capture under an arbitrary mapping, even when the mapping changes
 * during it. A STATUS failure gives EIO. */
void crosscycles(void)
{
	unsigned changes;
	u32 status;
	u64 tick, generation, mult, anchor, ns, base_mult = PERIOD_400MHZ;
	struct mctc_capture backend = { .read = capture };
	struct mctc m = { .base = base, .capture = &backend, .generation = generation,
		.mult = mult, .base_mult = base_mult, .anchor_cyc = anchor, .anchor_ns = ns };
	struct system_device_crosststamp cts = { .clock_id = 2 };
	/* As in cycles(): within 2^63 ns of configuration (cycles_fit). */
	__CPROVER_assume(tick >= 1 && tick <= KTIME_MAX / 5 * 2);
	u64 want = cycles_400mhz(tick + 1);
	sample = tick;
	race = changes;
	capture_rc[0] = capture_result();
	int rc = capture_rc[0];
	if (!rc) {
		rd(12, status);
		rc = good(status) ? 0 : -EIO;
		if (rc)
			masks(false, 0, 0);
	}
	int result = mctc_getcrosscycles(&m.info, &cts);
	/* Only a STATUS failure returns -EIO inside the scoped guard. */
	if (!capture_rc[0] && !good(status)) release(&m.lock);
	assert(!locked && pos == length && attempts == 1 && snapshots == 1);
	assert(result == rc && conversions == !rc);
	if (!rc) {
		assert(cts.device == want);
		assert(cts.system.cycles == tick - 1 && cts.system.cs_id == CSID_ARM_ARCH_COUNTER);
	}
}

static unsigned cancelled;
void cancel_delayed_work_sync(struct delayed_work *w)
{
	assert(!locked);
	w->pending = 0;
	cancelled++;
}

void shutdown(void)
{
	struct mctc_irq_control control = { .set_enabled = set_enabled };
	unsigned caps, up, down;
	struct mctc m = { .base = base, .ready = true, .check.pending = 1,
		.has_skew = caps & 8, .nch = 21,
		.has_falling = caps & 1, .has_pout = caps & 2, .pout_on = caps & 4,
		.rising = up, .falling = down, .enabled = up | down };
	struct platform_device p = { .dev.data = &m };
	bool controlled = caps & 128;
	m.control = controlled ? &control : NULL;
	__CPROVER_assume(!m.pout_on || m.has_pout);
	if (m.pout_on) wr(0x6c, 0);
	wr(16, 0);
	masks(m.has_falling, 0, 0);
	if (m.has_skew) {
		bool active = caps & 16, late = caps & 32, stopped = caps & 64;
		rd(0xbc, active);
		if (active) {
			rd(0x84, late ? 0 : BIT(20));
			if (late) {
				rd(0x20, 0);
				rd(12, stopped ? 129 : 1);
				rd(0xbc, !stopped);
				if (!stopped) rd(0x84, BIT(20));
			}
			if (!late || !stopped) {
				expect(0xbc, 0, true);
				rd(0xbc, 0);
			}
		}
	}
	if (m.has_pout) wr(0x6c, 0);
	mctc_platform_shutdown(&p);
	assert(irq_trace == controlled);
	assert(cancelled == 1 && !m.check.pending);
	assert(pos == length && !locked && !m.ready && !m.pout_on);
	assert(!m.rising && !m.falling && !m.enabled);
}

static void now_words(u64 tick)
{
	rd(0x20, tick);
	rd(0x24, tick >> 32);
	rd(12, 1);
}

/* A fresh phase request, tick = ns. Exercise all four programming words
 * with a possible target carry, stale targets and rejected ARM readback. */
void pulse(void)
{
	u64 anchor, width, later;
	u32 first, final;
	__CPROVER_assume(anchor < KTIME_MAX && width >= 100 && width <= 999900);
	struct mctc m = { .base = base, .has_pout = true, .pout_on = true,
		.pout_phase = 500000, .pout_period = 1000000, .pout_width = width,
		.anchor_cyc = anchor, .mult = 1ULL << 32, .base_mult = 1ULL << 32 };
	u64 target = anchor + 500000;
	locked = 1;
	rd(0x6c, 0x22);
	rd(0x6c, 0x22);
	rd(0x6c, 0x22);
	now_words(anchor);
	wr(0x70, target);
	wr(0x74, target >> 32);
	wr(0x78, width);
	wr(0x7c, 0);
	expect(0x6c, 35, true);
	rd(0x6c, first);
	bool accepted = first & 9;
	if (accepted) {
		now_words(later);
		rd(0x6c, final);
	}
	int result = mctc_pout_arm(&m, anchor, true);
	assert(pos == length);
	assert(result == (!accepted ? -EIO : (final & 1) && target <= later ? -EAGAIN : 0));
	if (accepted) {
		assert(m.pout_next == 500000 && m.pout_cyc == target && m.pout_wcyc == width);
		assert(target + width > target && target > anchor);
	}
}

void udelay(unsigned n) { assert(locked && n == 1); }

void source(void)
{
	unsigned n, nch;
	u32 mode, actual;
	__CPROVER_assume(n < 256 && nch >= 1 && nch <= 32);
	__CPROVER_assume(mode == 0 || mode == 1 || mode == 3);
	__CPROVER_assume((actual == mode) == !!(n & 64));
	u32 last = BIT(nch - 1);
	struct mctc m = { .base = base, .nch = nch, .ready = n & 1, .has_skew = true,
		.enabled = n & 4 ? last : 0, .calibrating = n & 8 ? 1 : 0 };
	if (n & 1) {
		rd(12, n & 2 ? 1 : 0);
		if (!(n & 2)) {
			masks(false, 0, 0);
			rd(0xbc, 0);
		} else if (!(n & 12)) {
			rd(0x98, n & 16 ? 512 : 0);
			if (!(n & 16)) {
				rd(0x84, n & 32 ? last : 0);
				if (n & 32) {
					expect(0xbc, mode, true);
					rd(0xbc, actual);
					rd(12, n & 128 ? 1 : 0);
					if (!(n & 128)) {
						masks(false, 0, 0);
						rd(0xbc, 0);
					}
				}
			}
		}
	}
	int result = mctc_set_source(&m, mode);
	assert(locked && m.lock);
	release(&m.lock);
	assert(pos == length && result == source_contract[n]);
}

void measurement(void)
{
	unsigned n, ch;
	u32 div, actual, cal;
	__CPROVER_assume(n < 256 && ch < 32);
	__CPROVER_assume(div == 0 || div == 9999 || div == 9999999);
	__CPROVER_assume((actual == div) == !!(n & 64));
	__CPROVER_assume(((cal & 512) && (cal & 31) == ch) == !!(n & 16));
	u32 bit = 1U << ch;
	struct mctc m = { .base = base, .nch = 32, .ready = n & 1,
		.enabled = n & 4 ? bit : 0, .calibrating = n & 8 ? bit : 0 };
	if (n & 1) {
		rd(12, n & 2 ? 1 : 0);
		if (!(n & 2)) {
			masks(false, 0, 0);
		} else {
			rd(0x98, cal);
			if (!(n & 28)) {
				rd(0x84, n & 32 ? bit : 0);
				if (n & 32) {
					wr(0x8c, ch);
					wr(0x94, div);
					rd(0x94, actual);
					rd(12, n & 128 ? 1 : 0);
					if (!(n & 128)) masks(false, 0, 0);
				}
			}
		}
	}
	int result = mctc_set_prescaler(&m, ch, div);
	assert(locked && m.lock);
	release(&m.lock);
	assert(pos == length && result == measurement_contract[n]);
}
