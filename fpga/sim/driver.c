// SPDX-License-Identifier: GPL-2.0-only
// Host environment for the production functions extracted by driver.py.
#include <assert.h>
#include <errno.h>
#include <inttypes.h>
#include <linux/ptp_clock.h>
#include <stdbool.h>
#include <stdio.h>

typedef uint32_t u32;
typedef uint64_t u64;
typedef int irqreturn_t;
#define BIT(n) (1U << (n))
#define __iomem
#define IRQ_NONE 0
#define IRQ_HANDLED 1
#define PTP_CLK_REQ_EXTTS 1
#define PTP_CLK_REQ_PEROUT 2
#define PTP_CLOCK_EXTTS 1
#define container_of(ptr, type, member) ((type *)(ptr))
#define dev_err(...) ((void)0)
#define ptp_read_system_prets(x) ((void)0)
#define ptp_read_system_postts(x) ((void)0)
#define spin_lock(x) do { assert(!locked); locked = true; } while (0)
#define spin_unlock(x) do { assert(locked); locked = false; } while (0)
#define spin_lock_irqsave(x, flags) do { flags = 0; spin_lock(x); } while (0)
#define spin_unlock_irqrestore(x, flags) do { (void)flags; spin_unlock(x); } while (0)
#define readl_poll_timeout_atomic(addr, val, cond, delay, timeout) \
    ({ val = readl(addr); if (!(cond)) val = readl(addr); (cond) ? 0 : -ETIMEDOUT; })

struct ptp_clock_info { int unused; };
struct ptp_system_timestamp;
struct ptp_clock_request { int type; struct ptp_extts_request extts; };
struct ptp_clock_event { int type; unsigned index; u64 tick; };
struct mctc_channel { unsigned bins; };
struct mctc {
    struct ptp_clock_info info;
    char *base;
    bool has_pout, pout_on, ready, has_falling, bad;
    unsigned rising, falling, enabled, calibrating_bins, nch, fifo_depth;
    u64 since[8];
    unsigned char missed[8];
    struct mctc_channel channels[8];
};
static bool locked;
static char regs[256];
static unsigned trial;

static u64 expect(char op, unsigned offset)
{
    char got;
    unsigned addr;
    u64 value;

    assert(locked);
    assert(scanf(" %c %u %" SCNu64, &got, &addr, &value) == 3);
    if (op != got || offset != addr)
        fprintf(stderr, "trial %u expected %c %u, got %c %u\n", trial, got, addr, op, offset);
    assert(op == got && offset == addr);
    return value;
}
static u32 readl(void *p) { return expect('R', (char *)p - regs); }
static void writel(u32 val, void *p) { assert(val == expect('W', (char *)p - regs)); }
#include "mctc_event.h"
#define mctc_pout_enable(...) (-EINVAL)
static bool mctc_pout_irq(struct mctc *m) { return false; }
#define mctc_check_missed(...) ((void)0)
#define mctc_time(m, tick) (tick)
#define mctc_timestamp(t, center, mult, base, e) (((e)->tick = (t)), true)
#define ptp_clock_event(ptp, e) assert(expect('E', (e)->index) == (e)->tick)
#include "production.inc"

int main(void)
{
    char op;
    unsigned k, edges, mode;
    while (scanf(" %c", &op) == 1) {
        assert(op == 'T' && scanf("%u%u%u", &k, &edges, &mode) == 3);
        ++trial;
        struct mctc m = { .ready = true, .has_falling = true, .base = regs,
                          .nch = 8, .fifo_depth = 4 };
        m.channels[k].bins = 4;
        struct ptp_clock_request rq = { .type = PTP_CLK_REQ_EXTTS,
            .extts = { .index = k, .flags = edges << 1 } };
        unsigned other = BIT((k + 1) % 8);
        m.enabled = m.rising = other;
        if (mode >= 5) {
            unsigned old = mode == 7 ? edges : (edges == 1 ? 2 : 1);
            m.enabled |= BIT(k);
            if (old & 1) m.rising |= BIT(k);
            if (old & 2) m.falling |= BIT(k);
        }
        int rc = mctc_enable(&m.info, &rq, mode != 6);
        assert(!locked);
        if (mode == 1 || mode == 2) {
            assert(rc == (mode == 1 ? -ETIMEDOUT : -EIO));
            assert(m.rising == (mode == 1 ? other : 0) && !m.falling);
            assert(m.enabled == m.rising && m.bad == (mode == 2));
            continue;
        }
        if (mode == 6 || mode == 7) {
            assert(!rc && m.enabled == (mode == 6 ? other : other | BIT(k)));
            continue;
        }
        u64 since;
        unsigned missed;
        assert(scanf(" %c %" SCNu64 "%u", &op, &since, &missed) == 3 && op == 'S');
        assert(!rc && m.enabled == (other | BIT(k)) && since == m.since[k] && missed == m.missed[k]);
        assert(mctc_irq(0, &m) == IRQ_HANDLED);
        assert(!locked && m.bad == (mode == 4));
    }
    assert(trial);
    printf("%u driver transactions passed\n", trial);
}
