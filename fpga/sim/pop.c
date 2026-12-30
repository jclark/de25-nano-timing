// SPDX-License-Identifier: GPL-2.0-only
#include <stdbool.h>
#include <errno.h>
#include <stdint.h>

typedef uint32_t u32;
typedef uint64_t u64;
#define BIT(n) (1U << (n))
#define __iomem
extern u32 bus_read(unsigned int offset);
static char regs[256];

static u32 readl(void *addr)
{
	return bus_read((char *)addr - regs);
}

#include "../../kernel/driver/mctc_event.h"

int driver_pop(u64 *fields)
{
	struct mctc_event e;
	int rc = mctc_pop(regs, &e);

	if (rc == 1) {
		fields[0] = e.channel;
		fields[1] = e.falling;
		fields[2] = e.phase;
		fields[3] = e.tick;
	}
	return rc < 0 ? 2 : rc;
}
