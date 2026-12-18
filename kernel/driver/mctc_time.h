/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef MCTC_TIME_H
#define MCTC_TIME_H

/* Called with mctc->lock held. The counter does not wrap (365 years). */
static inline u64 mctc_ticks_ns(u64 anchor_cyc, u64 anchor_ns, u64 mult, u64 cyc)
{
	if (cyc >= anchor_cyc)
		return anchor_ns + mul_u64_u64_shr(cyc - anchor_cyc,
							mult, MCTC_SHIFT);

	return anchor_ns - mul_u64_u64_shr(anchor_cyc - cyc,
						mult, MCTC_SHIFT);
}

/*
 * cyc is already corrected for MCTC_EVT_DELAY. Its low bits name the
 * interval starting at that sample, including bin 3 after a borrow.
 * Keep the fraction discarded by cyc2ns (signed, since an event may
 * precede the anchor), apply the same rate to the bin center and round
 * just once to the nanoseconds that PTP accepts.
 */
static inline u64 mctc_bin_ns(u64 anchor_cyc, u64 anchor_ns, u64 mult,
			      u64 base_mult, const s64 *centers, u64 cyc)
{
	unsigned int bin;
	u64 ns, offset;
	s64 frac;

	if (!centers)
		return mctc_ticks_ns(anchor_cyc, anchor_ns, mult, cyc);

	bin = cyc & (MCTC_BINS - 1);
	cyc -= bin;
	ns = mctc_ticks_ns(anchor_cyc, anchor_ns, mult, cyc);
	if (cyc >= anchor_cyc)
		frac = lower_32_bits((cyc - anchor_cyc) * mult);
	else
		frac = -(s64)lower_32_bits((anchor_cyc - cyc) * mult);

	offset = centers[bin];
	frac += mul_u64_u64_div_u64(offset, mult, base_mult);
	return ns + ((frac + (1LL << (MCTC_SHIFT - 1))) >> MCTC_SHIFT);
}

#endif
