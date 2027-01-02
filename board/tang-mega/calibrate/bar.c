// SPDX-License-Identifier: GPL-2.0-only
/* One aligned, ordered word per MMIO access. Map only resource0, uncached. */
#include <stdint.h>

#if __BYTE_ORDER__ != __ORDER_LITTLE_ENDIAN__
#error "The Dock register helper needs a little endian host"
#endif

static inline void barrier(void)
{
#ifdef __aarch64__
	__asm__ volatile("dmb sy" ::: "memory");
#else
	__atomic_thread_fence(__ATOMIC_SEQ_CST);
#endif
}

uint32_t dock_read(volatile uint32_t *base, unsigned offset)
{
	uint32_t value;

	barrier();
	value = base[offset / 4];
	barrier();
	return value;
}

void dock_write(volatile uint32_t *base, unsigned offset, uint32_t value)
{
	barrier();
	base[offset / 4] = value;
	barrier();
}
