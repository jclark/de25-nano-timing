/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef MCTC_CAPTURE_H
#define MCTC_CAPTURE_H

#include <linux/timekeeping.h>

struct device;
struct mctc;

struct mctc_pair {
	u64 tick;
	struct system_counterval_t system;
};

/* May sleep. Return both raw readings from a single validated trigger. */
struct mctc_capture {
	int (*read)(struct mctc_capture *op, struct mctc *mctc, struct mctc_pair *pair);
};

int mctc_read_tick(struct mctc *mctc, u64 *tick);

#ifdef CONFIG_ARM_ARCH_TIMER
int mctc_smtg_probe(struct device *dev, struct mctc_capture **op);
#else
static inline int mctc_smtg_probe(struct device *dev, struct mctc_capture **op)
{
	return 0;
}
#endif

#endif
