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

int stamp(u64 a, u64 ns, u32 frac, u64 mult, u64 tick, s64 center, s64 skew,
	  u64 base, u64 *whole, s32 *residual)
{
	struct ptp_clock_event e;

	if (!mctc_timestamp(mctc_time_at(a, ns, frac, mult, tick), center, skew,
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

int centers(s64 *result, u32 *counts, unsigned int bins, u64 period)
{
	return mctc_bin_centers(result, counts, bins, period);
}
