/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef MCTC_SMTG_H
#define MCTC_SMTG_H

#include "mctc_core.h"

#ifdef CONFIG_ARM_ARCH_TIMER
int mctc_smtg_probe(struct device *dev, struct mctc_capture **op);
#else
static inline int mctc_smtg_probe(struct device *dev, struct mctc_capture **op)
{
	return 0;
}
#endif

#endif
