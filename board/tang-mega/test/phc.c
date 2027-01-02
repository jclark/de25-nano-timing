// SPDX-License-Identifier: GPL-2.0-only
/* Exercise a disposable MCTC PHC. Loop mode uses all eight PMOD inputs, single uses input 0. */
#define _GNU_SOURCE
#include <err.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/ptp_clock.h>
#include <poll.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/timex.h>
#include <time.h>
#include <unistd.h>

#define CHECK(op) do { if ((op) < 0) err(1, "%s", #op); } while (0)
#define NS 1000000000LL
static long long now(clockid_t clk)
{
	struct timespec t;
	CHECK(clock_gettime(clk, &t));
	return t.tv_sec * NS + t.tv_nsec;
}
static long long stamp(struct ptp_clock_time t)
{
	return t.sec * NS + t.nsec;
}

int main(int argc, char **argv)
{
	if (argc != 3 || (strcmp(argv[2], "loop") && strcmp(argv[2], "output") &&
			  strcmp(argv[2], "single") && strcmp(argv[2], "pps")))
		errx(1, "usage: phc /dev/ptpN loop|single|output|pps");
	int pps = !strcmp(argv[2], "pps");
	int loop = !pps && strcmp(argv[2], "output");
	unsigned int inputs = !strcmp(argv[2], "single") ? 1 : 8;
	int fd = open(argv[1], O_RDWR | O_NONBLOCK);
	CHECK(fd);
	clockid_t clk = ((~(unsigned)fd) << 3) | 3;
	struct ptp_clock_caps caps = {};
	CHECK(ioctl(fd, PTP_CLOCK_GETCAPS, &caps));
	if (caps.n_ext_ts != 11 || caps.n_per_out != 1 || caps.max_adj != 1000000 || caps.cross_timestamping)
		errx(1, "unexpected capabilities");
	long long min = LLONG_MAX, max = LLONG_MIN;
	struct ptp_sys_offset_extended off = { .n_samples = 25 };
	CHECK(ioctl(fd, PTP_SYS_OFFSET_EXTENDED, &off));
	for (int i = 0; i < 25; i++) {
		long long latency = stamp(off.ts[i][2])-stamp(off.ts[i][0]);
		if (latency < 0 || (i && stamp(off.ts[i][1]) <= stamp(off.ts[i-1][1])))
			errx(1, "invalid sample %d", i);
		if (latency < min) min = latency;
		if (latency > max) max = latency;
	}
	printf("25 PHC samples, system bracket %lld..%lld ns\n", min, max);
	struct timespec t;
	CHECK(clock_gettime(CLOCK_REALTIME, &t));
	CHECK(clock_settime(clk, &t));
	long long base = now(clk);
	if (llabs(base-now(CLOCK_REALTIME)) > 10000000) errx(1, "settime");
	struct timex tx = { .modes = ADJ_SETOFFSET | ADJ_NANO, .time.tv_usec = 100000000 };
	CHECK(clock_adjtime(clk, &tx));
	long long delta = now(clk)-base;
	if (delta < 100000000 || delta > 110000000) errx(1, "adjtime %lld", delta);
	long long error[2];
	for (int i = 0; i < 2; i++) {
		tx = (struct timex){ .modes = ADJ_FREQUENCY, .freq = (i ? -500 : 500)*65536 };
		CHECK(clock_adjtime(clk, &tx));
		long long a = now(CLOCK_MONOTONIC_RAW);
		base = now(clk);
		usleep(400000);
		error[i] = now(clk)-base - (now(CLOCK_MONOTONIC_RAW)-a);
	}
	printf("rate errors over 400 ms at +500 and -500 ppm, %lld and %lld ns\n", error[0], error[1]);
	if (llabs(error[0]-error[1]-400000) > 80000) errx(1, "adjfine");
	tx = (struct timex){ .modes = ADJ_FREQUENCY };
	CHECK(clock_adjtime(clk, &tx));
	CHECK(clock_gettime(CLOCK_REALTIME, &t));
	CHECK(clock_settime(clk, &t));

	struct ptp_extts_request input = {};
	if (loop) {
		input.flags = PTP_ENABLE_FEATURE | PTP_RISING_EDGE | PTP_FALLING_EDGE;
		for (input.index = 0; input.index < inputs; input.index++)
			CHECK(ioctl(fd, PTP_EXTTS_REQUEST2, &input));
	}
	const int cycles = pps ? 5 : 64;
	const long long period = pps ? NS : 10000000;
	const int width = pps ? 100000000 : 3000000;
	long long start = now(clk) + 50000000;
	struct ptp_perout_request out = {
		.start = { .sec = start / NS, .nsec = start % NS },
		.period = { .sec = period / NS, .nsec = period % NS }, .on.nsec = width, .flags = PTP_PEROUT_DUTY_CYCLE
	};
	CHECK(ioctl(fd, PTP_PEROUT_REQUEST2, &out));
	int count[8] = {}, total = 0;
	min = LLONG_MAX;
	max = LLONG_MIN;
	if (!loop) {
		/* Keep the BAR busy while servicing periodic interrupts. */
		long long until = now(CLOCK_MONOTONIC) + 50000000 + cycles*period;
		unsigned reads = 0;
		while (now(CLOCK_MONOTONIC) < until) {
			now(clk);
			reads++;
		}
		printf("%u snapshots during periodic output\n", reads);
	}
	while (loop && total < (int)inputs*2*cycles) {
		struct pollfd p = { .fd = fd, .events = POLLIN };
		int ready = poll(&p, 1, 500);
		CHECK(ready);
		if (!ready) errx(1, "timeout after %d events", total);
		struct ptp_extts_event ev[16];
		ssize_t bytes = read(fd, ev, sizeof(ev));
		CHECK(bytes);
		if (!bytes || bytes % sizeof(*ev)) errx(1, "event read");
		for (size_t j = 0; j < bytes / sizeof(*ev); j++) {
			unsigned ch = ev[j].index;
			if (ch >= inputs || count[ch] >= 2*cycles) errx(1, "unexpected channel %u", ch);
			int n = count[ch]++;
			long long diff = stamp(ev[j].t) - (start + n/2*period + n%2*width);
			if (llabs(diff) > 30)
				errx(1, "channel %u edge %d error %lld ns", ch, n, diff);
			if (diff < min) min = diff;
			if (diff > max) max = diff;
			total++;
		}
	}
	memset(&out, 0, sizeof(out));
	CHECK(ioctl(fd, PTP_PEROUT_REQUEST2, &out));
	if (loop) {
		input.flags = 0;
		for (input.index = 0; input.index < inputs; input.index++)
			CHECK(ioctl(fd, PTP_EXTTS_REQUEST2, &input));
		printf("%d events on %u input(s), error %lld..%lld ns\n", total, inputs, min, max);
	}
	puts("PHC checks passed");
	close(fd);
}
