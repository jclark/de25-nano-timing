// SPDX-License-Identifier: GPL-2.0-only
/* Run in the unbound PCI device directory, with memory decoding enabled. */
#include <err.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static volatile uint32_t *bar;
static uint32_t rd(unsigned off)
{
	uint32_t value = bar[off/4];

	__atomic_thread_fence(__ATOMIC_SEQ_CST);
	return value;
}
static void check(unsigned off, unsigned expected)
{
	unsigned v = rd(off);
	if (v != expected)
		errx(1, "BAR0+%#x = %#x, expected %#x", off, v, expected);
}
static uint64_t tick(void)
{
	uint64_t lo = rd(0x20);
	return lo | (uint64_t)rd(0x24) << 32;
}

int main(int argc, char **argv)
{
	if ((argc != 2 && argc != 3) || strlen(argv[1]) != 32 ||
	    (argc == 3 && strcmp(argv[2], "--osides")))
		errx(1, "usage: bar IMAGE_ID [--osides]");
	if (access("driver", F_OK) == 0) errx(1, "driver bound");
	int fd = open("resource0", O_RDONLY | O_SYNC);
	if (fd < 0) err(1, "resource0");
	bar = mmap(NULL, 4096, PROT_READ, MAP_SHARED, fd, 0);
	if (bar == MAP_FAILED) err(1, "mmap");
	check(0, 0x4d435431);
	check(0x80, 3);
	check(0x100, 0x4d534931);
	check(0x104, 1);
	check(4, 0x00b0060b);
	check(8, 100000000);
	check(0x10, 0);
	check(0x18, 0);
	check(0x3c, 0);
	check(0x108, 0);
	char id[33];
	for (int i = 0; i < 4; i++)
		snprintf(id + 8*i, 9, "%08x", rd(0x110 + 4*i));
	if (strcmp(id, argv[1]))
		errx(1, "running build %s differs from %s", id, argv[1]);
	check(0x1c, 1024);
	check(0x60, 0);
	check(0x64, 0);
	check(0x68, 0x300);
	check(0xbc, 0);
	check(0x90, argc == 3 ? 64 : 14);
	uint64_t a = tick();
	usleep(10000);
	uint64_t b = tick();
	printf("MCT1 v0.3 MSI1, %u bins, status %#x, ticks %llu -> %llu, missed %08x %08x uncertain %x, perout %#x\n",
	       rd(0x90), rd(12), (unsigned long long)a, (unsigned long long)b,
	       rd(0x40), rd(0x44), rd(0x88), rd(0x6c));
	if (b <= a || (rd(12) & 0x181) != 0x101) errx(1, "clock");
	if (munmap((void *)bar, 4096)) err(1, "munmap");
	close(fd);
}
