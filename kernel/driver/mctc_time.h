/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef MCTC_TIME_H
#define MCTC_TIME_H

#define MCTC_SHIFT	32
#define MCTC_NS_Q32	(1ULL << MCTC_SHIFT)

/* Q32 nanoseconds. FREQ >= 1 MHz leaves room for the product of a
 * signed difference of two u64 ticks and a rate up to 1001 ns/tick.
 */
typedef __int128 mctc_q32;

/*
 * Exact floor((a*b+c)/d). All callers have a quotient fitting u64 and
 * 0 < d < 2^63, so doubling the remainder cannot overflow. Linux before
 * 6.19 lacks the fused helper and an arm64 module cannot call __udivti3.
 */
static inline u64 mctc_muladd(u64 a, u64 b, u64 c, u64 d)
{
#ifdef MCTC_LONG_DIV
	unsigned __int128 n = (unsigned __int128)a * b + c;
	u64 rem = n >> 64, bits = (u64)n;
	int i;

	for (i = 0; i < 64; i++) {
		rem = (rem << 1) | (bits >> 63);
		bits <<= 1;
		if (rem >= d) {
			rem -= d;
			bits |= 1;
		}
	}
	return bits;
#else
	return mul_u64_add_u64_div_u64(a, b, c, d);
#endif
}

static inline mctc_q32 mctc_time_at(u64 anchor_cyc, u64 anchor_ns, u32 frac,
				    u64 mult, u64 tick)
{
	return ((mctc_q32)anchor_ns << MCTC_SHIFT) + frac +
	       ((mctc_q32)tick - anchor_cyc) * mult;
}

/*
 * Cycles: the tick at the nominal period, truncated. No anchor applies. The
 * counter starts at zero, so they fit in an s64 for 2^63 ns, about 292 years.
 */
static inline u64 mctc_cycles(u64 base_mult, u64 tick)
{
	return mctc_time_at(0, 0, 0, base_mult, tick) >> MCTC_SHIFT;
}

/* Keep the signed residual relative to the nearest ns. The low word
 * interpreted as s32 is exactly this residual, including a tie at -0.5.
 */
static inline bool mctc_timestamp(mctc_q32 time, unsigned int phase, s64 skew, u64 mult,
				  u64 base_mult, struct ptp_clock_event *event)
{
	/* Q16 ticks at the current rate. The product fits in 58 bits.
	 * Scale skew independently in nominal ns. Form the magnitude in
	 * unsigned arithmetic so the most negative s64 is representable.
	 */
	time += (phase * mult) >> 16;
	if (skew > 0)
		time -= mctc_muladd(skew, mult, base_mult - 1, base_mult);
	else if (skew < 0)
		time += mctc_muladd(-(u64)skew, mult, 0, base_mult);
	if (time < 0 || time >= ((mctc_q32)KTIME_MAX << MCTC_SHIFT) + MCTC_NS_Q32 / 2)
		return false;
	event->timestamp = (time + MCTC_NS_Q32 / 2) >> MCTC_SHIFT;
#ifdef PTP_TIMESTAMP_FRAC
	event->timestamp_frac = (s32)(u32)time;
#endif
	return true;
}

/* Round (ns * 2^32 - frac) / mult once, ties up. Borrow a whole ns
 * if needed to keep the addend unsigned. ns <= KTIME_MAX, mult >=
 * 0.999 ns/tick, so the quotient fits u64 even at maximum adjustment.
 */
static inline u64 mctc_ticks(u64 ns, u32 frac, u64 mult)
{
	u64 add = mult / 2;

	if (add < frac) {
		ns--;
		add += MCTC_NS_Q32;
	}
	return mctc_muladd(ns, MCTC_NS_Q32, add - frac, mult);
}

static inline bool mctc_target(u64 anchor_cyc, u64 anchor_ns, u32 frac,
			       u64 mult, u64 ns, u64 *cyc)
{
	u64 ticks;

	if (ns > KTIME_MAX || ns < anchor_ns || (ns == anchor_ns && frac))
		return false;
	ticks = mctc_ticks(ns - anchor_ns, frac, mult);
	if (ticks > U64_MAX - anchor_cyc)
		return false;
	*cyc = anchor_cyc + ticks;
	return true;
}

#endif
