/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef MCTC_EVENT_H
#define MCTC_EVENT_H

#define MCTC_STATUS			0x0c
#define MCTC_EVT			0x28
#define MCTC_EVT_LO			0x2c
#define MCTC_EVT_HI			0x30
#define MCTC_EVT_VALID			BIT(31)
#define MCTC_EVT_FALLING		BIT(30)
#define MCTC_STATUS_LOCKED		BIT(0)
#define MCTC_STATUS_SWITCHING		BIT(1)
#define MCTC_STATUS_LOCK_LOST		BIT(3)
#define MCTC_STATUS_NOW_FAILED		BIT(7)
#define MCTC_STATUS_RESET		BIT(9)

struct mctc_event {
	u64 tick;
	unsigned int channel;
	unsigned int phase;
	bool falling;
};

static inline bool mctc_healthy(u32 st)
{
	return (st & MCTC_STATUS_LOCKED) &&
	       !(st & (MCTC_STATUS_RESET | MCTC_STATUS_SWITCHING |
		       MCTC_STATUS_LOCK_LOST | MCTC_STATUS_NOW_FAILED));
}

/* One owner from EVT through STATUS. A negative result invalidates the
 * clock even when the popped channel is disabled.
 */
static inline int mctc_pop(void __iomem *base, struct mctc_event *event)
{
	u32 header = readl(base + MCTC_EVT);
	u32 lo, hi;

	if (!(header & MCTC_EVT_VALID))
		return 0;
	lo = readl(base + MCTC_EVT_LO);
	hi = readl(base + MCTC_EVT_HI);
	if (!mctc_healthy(readl(base + MCTC_STATUS)))
		return -EIO;
	event->tick = (u64)hi << 32 | lo;
	event->channel = (header >> 16) & 0xff;
	event->phase = header & 0xffff;
	event->falling = header & MCTC_EVT_FALLING;
	return 1;
}

#endif
