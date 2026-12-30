// SPDX-License-Identifier: GPL-2.0-only
// Host substitutes for kernel types and division helpers.
#include <stdbool.h>
#include <stdint.h>
#include <errno.h>

typedef uint32_t u32;
typedef int32_t s32;
typedef uint64_t u64;
typedef int64_t s64;
#define KTIME_MAX INT64_MAX
#define U64_MAX UINT64_MAX

struct ptp_clock_event {
	u64 timestamp;
#ifdef PTP_TIMESTAMP_FRAC
	s32 timestamp_frac;
#endif
};

static u64 mul_u64_add_u64_div_u64(u64 a, u64 b, u64 c, u64 d)
{
	return ((unsigned __int128)a * b + c) / d;
}
#define mul_u64_u64_div_u64(a, b, d) mul_u64_add_u64_div_u64(a, b, 0, d)
#define mul_u64_u64_div_u64_roundup(a, b, d) mul_u64_add_u64_div_u64(a, b, (d) - 1, d)
#include "../driver/mctc_time.h"

int stamp(u64 a, u64 ns, u32 frac, u64 mult, u64 tick, unsigned int phase, s64 skew,
	  u64 base, u64 *whole, s32 *residual)
{
	struct ptp_clock_event e;

	if (!mctc_timestamp(mctc_time_at(a, ns, frac, mult, tick), phase, skew,
			    mult, base, &e))
		return 0;
	*whole = e.timestamp;
#ifdef PTP_TIMESTAMP_FRAC
	*residual = e.timestamp_frac;
#else
	*residual = 0;
#endif
	return 1;
}

u64 cycles(u64 base, u64 tick)
{
	return mctc_cycles(base, tick);
}

int target(u64 a, u64 ns, u32 frac, u64 mult, u64 wanted, u64 *tick)
{
	return mctc_target(a, ns, frac, mult, wanted, tick);
}

/* Frozen interface 0.1 calculation for comparison with FPGA results. */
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

int centers(s64 *result, u32 *counts, unsigned int bins, u64 period)
{
	return mctc_bin_centers(result, counts, bins, period);
}
