/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef MCTC_COMPAT_H
#define MCTC_COMPAT_H

#include <linux/version.h>

/* The arm64 kernel has no compiler runtime for 128-bit division. */
#if LINUX_VERSION_CODE < KERNEL_VERSION(6, 19, 0)
#define MCTC_LONG_DIV
#endif

/* Older kernels interpolate against the default system clock. */
#if LINUX_VERSION_CODE < KERNEL_VERSION(7, 2, 0)
#define mctc_snapshot(cts, snap) ktime_get_snapshot(snap)
#else
#define mctc_snapshot(cts, snap) ktime_get_snapshot_id((cts)->clock_id, snap)
#endif

#endif
