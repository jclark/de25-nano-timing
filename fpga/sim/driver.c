// SPDX-License-Identifier: GPL-2.0-only
// Host environment for the production functions extracted by driver.py.
#include <assert.h>
#include <errno.h>
#include <inttypes.h>
#include <linux/ptp_clock.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <ctype.h>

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
#define dev_err_probe(dev, err, ...) (err)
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
struct ptp_clock_event { int type; unsigned index; u64 tick, timestamp; int64_t skew_q32; };
struct mctc_channel {
    unsigned bins;
    bool can_calibrate;
    int64_t bin_center_q32[4];
    int64_t skew_q32;
};
struct mctc {
    struct ptp_clock_info info;
    char *base;
    bool has_pout, pout_on, ready, has_falling, bad;
    unsigned rising, falling, enabled, calibrating_bins, nch, fifo_depth;
    u64 anchor_ns, anchor_cyc, mult, base_mult, generation;
    u32 anchor_frac;
    u64 pout_start, pout_phase, pout_period, pout_width, pout_next, pout_fall;
    u64 pout_wcyc, pout_cyc, pout_skipped;
    int pout_err;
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

    if (!locked) op = tolower(op);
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
static bool mctc_pout_irq(struct mctc *m);
typedef int64_t s64;
#define KTIME_MAX (UINT64_MAX >> 1)
#define U64_MAX UINT64_MAX
#define NSEC_PER_USEC 1000
#define max(a,b) ((a) > (b) ? (a) : (b))
#define min(a,b) ((a) < (b) ? (a) : (b))
#define max_t(type,a,b) max((type)(a),(type)(b))
#define lower_32_bits(x) ((u32)(x))
#define upper_32_bits(x) ((u32)((x) >> 32))
#define div64_u64(a,b) ((a) / (b))
#define DIV64_U64_ROUND_UP(a,b) DIV_ROUND_UP(a,b)
#define mul_u64_add_u64_div_u64(a,b,c,d) ((u64)(((unsigned __int128)(a)*(b)+(c))/(d)))
#define mul_u64_u64_div_u64(a,b,d) mul_u64_add_u64_div_u64(a,b,0,d)
#define mul_u64_u64_div_u64_roundup(a,b,d) mul_u64_add_u64_div_u64(a,b,(d)-1,d)
#include "mctc_time.h"
struct timespec64 { s64 ns; };
#define timespec64_valid_strict(ts) ((ts)->ns >= 0)
#define timespec64_to_ns(ts) ((ts)->ns)
#define adjust_by_scaled_ppm(mult,ppm) ((mult) + (s64)(mult)*(ppm)/65536000000LL)
typedef uint8_t u8;
#define DIV_ROUND_UP(n, d) (((n) + (d) - 1) / (d))
#define check_warning_1(k) assert(expect('U', (k)) == 1)
#define check_warning_2(ch, n) assert(expect('M', (ch)) == (n))
#define warning_kind(a, b, f, ...) f
#define dev_warn_ratelimited(dev, fmt, ...) \
    warning_kind(__VA_ARGS__, check_warning_2, check_warning_1)(__VA_ARGS__)
#define mctc_time(m, tick) (tick)
#define mctc_timestamp(t, center, skew, mult, base, e) \
    (((e)->skew_q32 = (skew)), ((e)->tick = (t)), true)
#define ptp_clock_event(ptp, e) do { \
    assert((e)->skew_q32 == -(int64_t)((e)->index + 1)); \
    assert(expect('E', (e)->index) == (e)->tick); \
} while (0)
#define GENMASK(h,l) ((~0u << (l)) & (~0u >> (31-(h))))
#define FIELD_GET(mask, w) (((w) & (mask)) >> __builtin_ctz(mask))
#define readl_poll_timeout readl_poll_timeout_atomic
static int acquire(void) { spin_lock(NULL); return 1; }
static void release(int *g) { spin_unlock(NULL); }
#define acquireGuard(x) acquire()
#define guard(kind) int held __attribute__((cleanup(release))) = acquireGuard
#define scoped_guard(kind, x) for (int g __attribute__((cleanup(release))) = acquire(); g; g = 0)
#include "production.inc"

int main(void)
{
    char op;
    unsigned k, edges, mode, depth;
    while (scanf(" %c", &op) == 1) {
        if (op == 'C') {
            assert(scanf("%u", &mode) == 1);
            struct mctc m = { .base = regs, .ready = true, .has_falling = true, .base_mult = MCTC_NS_Q32 };
            m.channels[2].bins = 4;
            m.channels[2].can_calibrate = true;
            for (unsigned j = 0; j < 4; j++)
                m.channels[2].bin_center_q32[j] = j+1;
            int rc = mctc_calibrate_bins(&m, 2, false);
            assert(rc == (mode == 2 ? -ETIMEDOUT : mode ? -EIO : 0) && !locked && !m.calibrating_bins);
            for (unsigned j = 0; j < 4; j++) {
                int64_t center;
                assert(scanf("%" SCNd64, &center) == 1);
                assert(m.channels[2].bin_center_q32[j] == center);
            }
            if (mode == 2) {
                struct ptp_clock_request rq = { .type = PTP_CLK_REQ_EXTTS,
                    .extts = { .index = 2, .flags = PTP_RISING_EDGE } };
                assert(mctc_enable(&m.info, &rq, 1) == -EBUSY && !locked);
                assert(!m.enabled && !m.rising && !m.falling);
                assert(!mctc_enable(&m.info, &rq, 1) && !locked);
                assert(m.enabled == BIT(2) && m.rising == BIT(2));
            }
            ++trial;
            continue;
        }
        if (op == 'K') {
            u32 st = 1, expected;
            assert(scanf("%u", &expected) == 1);
            struct mctc m = { .base = regs, .nch = 8 };
            assert(!mctc_switch(&m, 1, &st) && st == expected);
            ++trial;
            continue;
        }
        if (op == 'P') {
            unsigned mode, restart, err;
            u64 target, width, now;
            assert(scanf("%u %" SCNu64 " %" SCNu64 " %" SCNu64 " %u %u",
                         &mode, &target, &width, &now, &restart, &err) == 6);
            struct mctc m = { .base = regs, .pout_on = true, .has_pout = true,
                .pout_period = 1000000, .pout_width = 500000, .pout_phase = 27,
                .pout_next = 1000027, .pout_cyc = 1000027, .pout_wcyc = 500000,
                .base_mult = MCTC_NS_Q32, .mult = MCTC_NS_Q32 };
            spin_lock(&m.lock);
            if (mode == 4)
                assert(mctc_pout_irq(&m));
            else {
                int rc = mctc_pout_program(&m, now, restart);
                assert(rc == (err == 2 ? -EBUSY : err == 1 ? -EIO : 0));
            }
            spin_unlock(&m.lock);
            if (mode != 3 && mode != 5)
                assert(m.pout_cyc == target && m.pout_wcyc == width);
            ++trial;
            continue;
        }
        if (op == 'A') {
            unsigned mode;
            u64 tick, ns, frac, mult;
            assert(scanf("%u %" SCNu64 " %" SCNu64 " %" SCNu64 " %" SCNu64,
                         &mode, &tick, &ns, &frac, &mult) == 5);
            struct mctc m = { .base = regs, .anchor_ns = 50, .anchor_frac = 17,
                .base_mult = MCTC_NS_Q32, .mult = MCTC_NS_Q32 };
            int rc;
            if (mode == 0) rc = mctc_adjfine(&m.info, 65536);
            else if (mode == 1) rc = mctc_settime64(&m.info, &(struct timespec64){123});
            else rc = mctc_adjtime(&m.info, mode == 2 ? -80 : 10);
            assert(!rc && !locked && m.generation == 1);
            assert(m.anchor_cyc == tick && m.anchor_ns == ns && m.anchor_frac == frac && m.mult == mult);
            ++trial;
            continue;
        }
        assert(op == 'T' && scanf("%u%u%u%u", &k, &edges, &mode, &depth) == 4);
        ++trial;
        struct mctc m = { .ready = true, .has_falling = true, .base = regs,
                          .nch = 8, .fifo_depth = depth };
        m.channels[k].bins = 4;
        m.channels[k].skew_q32 = -(int64_t)(k + 1);
        struct ptp_clock_request rq = { .type = PTP_CLK_REQ_EXTTS,
            .extts = { .index = k, .flags = edges << 1 } };
        unsigned other = BIT((k + 1) % 8);
        m.enabled = m.rising = other;
        if (mode >= 5 && mode <= 7) {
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
