/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef MCTC_TIME_H
#define MCTC_TIME_H

#define MCTC_SHIFT	32
#define MCTC_NS_Q32	(1ULL << MCTC_SHIFT)

/* Q32 nanoseconds. FREQ >= 1 MHz leaves room for the product of a
 * signed difference of two u64 ticks and a rate up to 1001 ns/tick.
 */
typedef __int128 mctc_q32;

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
static inline bool mctc_timestamp(mctc_q32 time, s64 center, s64 skew, u64 mult,
				  u64 base_mult, struct ptp_clock_event *event)
{
	s64 offset = center - skew;

	/* Scale the whole signed offset, rounding down even before the tick. */
	if (offset < 0)
		time -= mul_u64_u64_div_u64_roundup(-offset, mult, base_mult);
	else
		time += mul_u64_u64_div_u64(offset, mult, base_mult);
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
	return mul_u64_add_u64_div_u64(ns, MCTC_NS_Q32, add - frac, mult);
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

#define MCTC_MIN_EDGES		4096

/*
 * Each count measures a bin width. Calculate the centers from the cumulative
 * counts, rounding to the nearest unit of 2^-32 ns. An empty bin
 * lies on the boundary, so consecutive empty bins share a center.
 */
static inline int mctc_bin_centers(s64 *centers, const u32 *counts, unsigned int bins,
				   u64 period)
{
	unsigned int k;
	u64 total = 0, sum = 0;

	for (k = 0; k < bins; k++)
		total += counts[k];
	if (total < MCTC_MIN_EDGES)
		return -EIO;

	for (k = 0; k < bins; k++) {
		u64 center = mul_u64_add_u64_div_u64(2 * sum + counts[k], period,
						     total, 2 * total);

		/* The end boundary belongs to the next tick. */
		centers[k] = center < period ? center : period - 1;
		sum += counts[k];
	}
	return 0;
}

#endif
