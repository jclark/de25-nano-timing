// SPDX-License-Identifier: GPL-2.0-only
/* Minimal arm64 initramfs test. No target libc or userspace headers. */
typedef unsigned int u32;
typedef unsigned long u64;

static long invoke(long number, long a, long b, long c, long d, long e)
{
	register long x8 asm("x8") = number;
	register long x0 asm("x0") = a;
	register long x1 asm("x1") = b;
	register long x2 asm("x2") = c;
	register long x3 asm("x3") = d;
	register long x4 asm("x4") = e;

	asm volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4) : "memory");
	return x0;
}

#define call(n,a,b,c) invoke(n, (long)(a), (long)(b), (long)(c), 0, 0)
#define print(x) call(64, 1, x, sizeof(x)-1)
#define require(expr) do { if (!(expr)) { print("FAIL " #expr "\n"); goto end; } } while (0)
#define EXTTS_REQUEST2 0x40103d0b

static long load(char *file, char *options)
{
	long fd = call(56, -100, file, 0); /* openat */
	long rc = call(273, fd, options, 0); /* finit_module */

	call(57, fd, 0, 0);
	return rc;
}

static int receive(long fd, u32 fraction)
{
	struct {
		u64 sec;
		u32 ns, residual, channel, flags, reserved[2];
	} event;
	long wait[] = {0, 10000000};

	for (int i = 0; i < 100; i++) {
		long n = call(63, fd, &event, sizeof(event));

		if (n == sizeof(event))
			return event.channel == 8 && event.residual == fraction;
		if (n != -11) /* EAGAIN */
			return 0;
		call(101, wait, 0, 0); /* nanosleep */
	}
	return 0;
}

#ifdef WITH_PLATFORM
#define PLATFORM "/sys/bus/platform/devices/5e000000.mctc"
#define PCI "/sys/bus/pci/devices/0000:00:03.0"

/* Each device must retain its own corrections even with a single core. */
static int write_skew(const char *path, char value)
{
	long attr = call(56, -100, path, 2);
	char text[] = {value, '.', '5'};
	int ok = attr >= 0 && call(64, attr, text, sizeof(text)) == sizeof(text);

	call(57, attr, 0, 0);
	return ok;
}

static int read_skew(const char *path, char value)
{
	char text[8];
	long attr = call(56, -100, path, 0);
	int ok = attr >= 0 && call(63, attr, text, sizeof(text)) == 4 &&
			 text[0] == value && text[1] == '.' && text[2] == '5' && text[3] == '\n';

	call(57, attr, 0, 0);
	return ok;
}
#endif

void _start(void)
{
	long console, fd, divider, timespec[2];
	u32 request[] = {8, 1 | 2 | 32, 0, 0}; /* rising, fractional */

	invoke(40, (long)"devtmpfs", (long)"/dev", (long)"devtmpfs", 0, 0);
	call(57, 0, 0, 0);
	require(!invoke(40, (long)"sysfs", (long)"/sys", (long)"sysfs", 0, 0));
	console = call(56, -100, "/dev/console", 2);
	call(24, console, 1, 0);
	require(!load("/core.ko", ""));
	require(!load("/pci.ko", "pci_bdf=0000:00:03.0 image_id=0123456789abcdef76543210fedcba98"));
	fd = call(56, -100, "/dev/ptp0", 2 | 2048);
	require(fd >= 0);
	require(!call(113, ((~(u32)fd) << 3) | 3, timespec, 0)); /* clock_gettime */
#ifdef WITH_PLATFORM
	require(!load("/platform.ko", "clock=0"));
	long other = call(56, -100, "/dev/ptp1", 2);
	require(other >= 0);
	require(!call(113, ((~(u32)other) << 3) | 3, timespec, 0));
	require(write_skew(PLATFORM "/channel0/skew", '1'));
	require(write_skew(PCI "/channel0/skew", '2'));
	require(read_skew(PLATFORM "/channel0/skew", '1'));
	require(read_skew(PCI "/channel0/skew", '2'));
	long unbind = call(56, -100, PLATFORM "/driver/unbind", 1);
	require(unbind >= 0);
	require(call(64, unbind, "5e000000.mctc", 13) == 13);
	require(call(113, ((~(u32)other) << 3) | 3, timespec, 0) == -19);
	require(!call(113, ((~(u32)fd) << 3) | 3, timespec, 0));
	require(read_skew(PCI "/channel0/skew", '2'));
	print("PASS shared platform and PCI core\n");
#endif
	divider = call(56, -100, "/sys/bus/pci/devices/0000:00:03.0/channel8/prescaler", 2);
	require(divider >= 0);
	require(call(64, divider, "10000", 5) == 5);
	request[1] = 1 | 4 | 32;
	require(call(29, fd, EXTTS_REQUEST2, request) == -95);
	request[1] = 1 | 2 | 32;
	require(!call(29, fd, EXTTS_REQUEST2, request));
	require(call(68, divider, "1", 1) == -16); /* pwrite64 at offset zero, EBUSY */
	/* 1/4 and 1/8 of a 10 ns tick become -0.5 and +0.25 ns. */
	require(receive(fd, 0x80000000));
	require(receive(fd, 0x40000000));
	request[1] = 0;
	require(!call(29, fd, EXTTS_REQUEST2, request));
	print("PASS fractional PCI\n");
end:
	call(142, 0xfee1dead, 672274793, 0x4321fedc); /* power off the guest */
	for (;;);
}
