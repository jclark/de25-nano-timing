/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef MCTC_CORE_H
#define MCTC_CORE_H

#include <linux/ioport.h>
#include <linux/timekeeping.h>

struct device;
struct mctc;
struct module;

struct mctc_options {
	struct module *owner;
	int clock;
	unsigned int ref_rate;
};

struct mctc_pair {
	u64 tick;
	struct system_counterval_t system;
};

/* May sleep. Return both raw readings for one validated instant. */
struct mctc_capture {
	int (*read)(struct mctc_capture *op, struct mctc *mctc, struct mctc_pair *pair);
};

int mctc_read_tick(struct mctc *mctc, u64 *tick);

/*
 * Optional, independent of capture. Supply a masked interrupt. Both
 * operations run under the IRQ lock and must take effect before return.
 * A rearm must also signal work that arrived while masked.
 */
struct mctc_irq_control {
	void (*set_enabled)(struct mctc_irq_control *ctl, bool enable);
};

/*
 * Map registers before setup. Setup consumes the options and reserves
 * dev_get_drvdata() for the core. Acquire any providers before register.
 * Use managed resources so they outlive all PHC and IRQ callbacks.
 */
int mctc_setup(struct device *dev, void __iomem *base, resource_size_t size,
	       const struct mctc_options *options);
int mctc_register(struct device *dev, unsigned int irq, struct mctc_capture *capture,
		  struct mctc_irq_control *control);
void mctc_shutdown(struct device *dev);

#endif
