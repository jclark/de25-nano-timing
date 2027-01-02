// SPDX-License-Identifier: GPL-2.0-only
// In the unbound PCI function directory with BAR0 enabled.
#include <err.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static volatile uint32_t *bar;

static uint32_t rd(int off)
{
    uint32_t value = bar[off/4];
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    return value;
}

static void wr(int off, uint32_t value)
{
    bar[off/4] = value;
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
}

static void idle(void)
{
    wr(4,0);
    (void)rd(4);
}

static void wait_status(unsigned want)
{
    for (int i = 0; i < 20000; i++) {
        unsigned state = rd(4);
        if (state == want) return;
        if (!(state & 256)) errx(1, "PLL unlocked");
        usleep(100);
    }
    errx(1, "timeout at %#x waiting for %#x", rd(4), want);
}

int main(int argc, char **argv)
{
    if (argc != 4 || strlen(argv[1]) != 32 || access("driver", F_OK) == 0)
        errx(1, "usage on idle card: read IMAGE_ID MODE BURSTS");
    int mode = atoi(argv[2]), count = atoi(argv[3]);
    if (mode < 0 || mode > 3 || count < 0 || count > 2000)
        errx(1, "bad capture arguments");
    int fd = open("resource0", O_RDWR | O_SYNC);
    if (fd < 0) err(1, "resource0");
    bar = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (bar == MAP_FAILED) err(1, "mmap");
    char id[33];
    for (int i = 0; i < 4; i++)
        snprintf(id+8*i, 9, "%08x", rd(0x110+4*i));
    if (strcmp(id,argv[1]) || rd(0) != 0x4f534136 || rd(0x100) != 0x4d534931)
        errx(1, "wrong image %s", id);
    atexit(idle);
    idle();
    wait_status(256);
    uint32_t refs = rd(20), back = rd(24);
    usleep(10000);
    fprintf(stderr,"image %s status %#x reference edges in ~10ms %u\n", id, rd(4), rd(20)-refs);
    wr(4,mode);
    wait_status(256+mode);
    usleep(100);
    for (int i = 0; i < count; i++) {
        uint64_t samples[2048];
        wr(4,mode+4);
        wait_status(772+mode);
        wr(8,0);
        if (rd(8)) errx(1, "pointer");
        for (int j = 0; j < 2048; j++) {
            uint32_t lo = rd(12);
            samples[j] = lo | (uint64_t)rd(16)<<32;
        }
        if (rd(8) || rd(4) != (unsigned)(772+mode)) errx(1, "burst interrupted");
        wr(4,mode);
        wait_status(256+mode);
        if (fwrite(samples,sizeof(samples),1,stdout)!=1) err(1, "write");
    }
    fprintf(stderr,"mode %d bursts %d feedback pulses %u\n",mode,count,rd(24)-back);
    return 0;
}
