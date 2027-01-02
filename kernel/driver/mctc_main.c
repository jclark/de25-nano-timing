// SPDX-License-Identifier: GPL-2.0-only
/*
 * PTP hardware clock for the multi-channel timestamping clock (MCTC), a
 * register interface implemented in FPGA designs. The reference design is
 * for the Terasic DE25-Nano (Altera Agilex 5).
 *
 * The MCTC is a free-running 64-bit counter, whose rate the FREQ register gives,
 * and a number of input channels. An edge on an enabled channel (rising, or,
 * where the hardware can, falling or both: PTP_RISING_EDGE, PTP_FALLING_EDGE)
 * puts a tick, fraction, channel and direction into a FIFO. A level interrupt is
 * high while the FIFO holds an event (or the periodic output's own interrupt
 * is pending). Each channel is an external timestamp
 * (extts) channel of the clock. There is no network interface.
 *
 * The MCTC may have one periodic output (PEROUT): a register on the counter's
 * clock that goes high when the counter reaches a target the driver has
 * written, once for each time it is armed, and low a written width later. The
 * driver computes every rising edge's target from the clock's time (never from
 * the edge before), arms it, and arms the next when that one has begun: a
 * pulse's beginning sets PEND in PEROUT, which raises the interrupt while IE
 * is set, and no channel or FIFO entry is used. A change of the clock's rate
 * or time programs the pending edge again.
 *
 * The time of the clock is kept in software as an anchor (a counter value and
 * the time at that value) and a rate, so settime, adjtime and adjfine never
 * change the counter itself. The conversion uses a 128-bit product, so it does
 * not overflow however long ago the anchor was set, and nothing has to read
 * the counter periodically.
 *
 * The counter converted at the nominal rate from FREQ, with no anchor, is the
 * clock's free-running cycle counter (getcyclesx64, getcrosscycles). No
 * adjustment changes it, so virtual clocks can be built on it while the clock
 * itself stays adjustable.
 *
 * The counter's clock comes from a PLL whose reference the hardware can switch
 * (NREF in INFO): reference 0, the board's own oscillator, or a 10 MHz input
 * (of one of two kinds: for an oscillator, or for an external reference). The
 * driver chooses it once, at probe, before the clock is registered (module
 * parameter "clock"); the rate is the same whatever the reference. Each 10 MHz input is also a channel with a
 * divider, which timestamps every Nth edge (module parameter "ref_rate").
 * On fixed-clock devices DIVMASK instead identifies rising-only measurement
 * inputs, each with an independent prescaler set while disabled.
 *
 * A reset, unexpected switch, lost lock or failed snapshot invalidates
 * the PHC mapping. Stop the channels and output until the next probe.
 * Check STATUS after each read sequence and once per second while idle.
 *
 * An optional capture operation returns a validated pair of raw ticks
 * for PTP_SYS_OFFSET_PRECISE and PTP_SYS_OFFSET_PRECISE_CYCLES. See
 * mctc_smtg.c for the Agilex 5 hardware.
 */

#include <linux/bitfield.h>
#include <linux/bits.h>
#include <linux/cleanup.h>
#include <linux/ctype.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/mutex.h>
#include <linux/math64.h>
#include <linux/module.h>
#include <linux/slab.h>
#include <linux/ptp_clock_kernel.h>
#include <linux/spinlock.h>
#include <linux/sysfs.h>
#include <linux/timekeeping.h>
#include <linux/workqueue.h>

#include "mctc_core.h"
#include "mctc_event.h"
#include "mctc_compat.h"
#include "mctc_time.h"

/* MCTC registers. Every access is one 32-bit read or write. */
#define MCTC_ID			0x00
#define MCTC_INFO		0x04
#define MCTC_FREQ		0x08
#define MCTC_CTRL		0x10
#define MCTC_CLEAR		0x14
#define MCTC_ENABLE		0x18	/* channels that timestamp rising edges */
#define MCTC_INTERNAL		0x1c
#define MCTC_NOW_LO		0x20	/* reading takes a snapshot */
#define MCTC_NOW_HI		0x24
#define MCTC_CLKSEL		0x34
#define MCTC_REFOK		0x38
#define MCTC_MISSED(k)		(0x40 + 4 * (k))
#define MCTC_REFINFO		0x60
#define MCTC_REFFREQ		0x64
#define MCTC_DIVMASK		0x68
#define MCTC_FALLING		0x3c	/* channels that timestamp falling edges */
#define MCTC_PEROUT		0x6c
#define MCTC_PEROUT_T_LO		0x70	/* target; written while not armed or busy */
#define MCTC_PEROUT_T_HI		0x74
#define MCTC_PEROUT_W_LO		0x78	/* width; as the target */
#define MCTC_PEROUT_W_HI		0x7c
#define MCTC_VERSION		0x80
#define MCTC_IDLE		0x84
#define MCTC_UNCERTAIN		0x88
#define MCTC_CHSEL		0x8c
#define MCTC_CHINFO		0x90
#define MCTC_CHINFO_LENGTH	GENMASK(15, 0)
#define MCTC_CHINFO_CAL		BIT(16)
#define MCTC_DIV		0x94
#define MCTC_CAL			0x98
#define MCTC_CALBIN		0x9c
#define MCTC_CAL_COUNT		0xa0
#define MCTC_CAL_CHAN		GENMASK(4, 0)
#define MCTC_CAL_START		BIT(8)
#define MCTC_CAL_BUSY		BIT(9)
#define MCTC_CAL_DONE		BIT(10)
#define MCTC_CAL_DEFAULT	BIT(11)
#define MCTC_CAL_REPLACE	BIT(12)
#define MCTC_CAL_LO		0xa4
#define MCTC_CAL_HI		0xa8
#define MCTC_CAL_NAME0		0xac
#define MCTC_CAL_NAME1		0xb0
#define MCTC_CAL_NAME2		0xb4
#define MCTC_CAL_NAME3		0xb8
#define MCTC_SKEW		0xbc	/* calibration source, not the per-input correction */
#define MCTC_SKEW_RUN		BIT(0)
#define MCTC_SKEW_FIXED		BIT(1)
/* Leave room for a line of signed decimal values in a 4 KiB sysfs page. */
#define MCTC_MAX_VALUES		128

#define MCTC_ID_MAGIC		0x4d435431	/* "MCT1" */
#define MCTC_INFO_NCH		GENMASK(7, 0)
#define MCTC_INFO_FIFO_LOG2	GENMASK(15, 8)
#define MCTC_INFO_NREF		GENMASK(19, 16)
#define MCTC_INFO_SKEW		BIT(23)
#define MCTC_INFO_CAL		BIT(22)
#define MCTC_INFO_PEROUT	BIT(21)
#define MCTC_INFO_FALLING	BIT(20)	/* FALLING and EVT_FALLING exist */
#define MCTC_STATUS_SWITCH_FAIL	BIT(2)
#define MCTC_STATUS_CLKCUR	GENMASK(6, 4)
#define MCTC_STATUS_MEASURED	BIT(8)
#define MCTC_REFINFO_CHAN	GENMASK(4, 0)
#define MCTC_REFINFO_KIND	GENMASK(7, 6)
#define MCTC_REF_EXTERNAL	1
#define MCTC_REF_OSCILLATOR	2
#define MCTC_MAX_REFS		4	/* REFINFO has a byte for each */
#define MCTC_MAX_REF_RATE	1000	/* events a second on a reference channel */
#define MCTC_DIV_MAX		GENMASK(23, 0)
#define MCTC_CTRL_IRQ_EN		BIT(0)
#define MCTC_CLEAR_ALL		BIT(0)
#define MCTC_PEROUT_ARM		BIT(0)
#define MCTC_PEROUT_EN		BIT(1)
#define MCTC_PEROUT_BUSY		BIT(2)	/* disarmed; the counter side has yet to follow */
#define MCTC_PEROUT_FIRED	BIT(3)	/* a pulse has begun since ARM was set */
#define MCTC_PEROUT_LEVEL	BIT(4)
#define MCTC_PEROUT_IE		BIT(5)	/* a pulse's beginning raises the interrupt */
/* A pulse has begun. A write of 1 clears it, and does nothing else. */
#define MCTC_PEROUT_PEND	BIT(6)
/* What the driver writes while the output is on, besides ARM. */
#define MCTC_PEROUT_ON		(MCTC_PEROUT_EN | MCTC_PEROUT_IE)

#define MCTC_MAX_CHANNELS	32

/*
 * Minimum pulse and gap are four ticks each. The driver
 * refuses a period below 1 ms (it arms each edge from the interrupt of the
 * one before) and a pulse or a gap below 100 ns or below MCTC_PEROUT_MIN_CYC
 * counts (twice the hardware's, so that rounding to the grid and the clock's
 * rate adjustment cannot take either below the hardware's), and arms no new
 * edge less than 100 us ahead: one nearer is skipped. An edge that was due,
 * and is still 20 us or more ahead, is armed (again). A period above
 * 1,000,000 s is refused too, so that the edge arithmetic has room.
 */
#define MCTC_PEROUT_HW_MIN	4
#define MCTC_PEROUT_MIN_CYC	(2 * MCTC_PEROUT_HW_MIN)
#define MCTC_PEROUT_MIN_PERIOD	NSEC_PER_MSEC
#define MCTC_PEROUT_MAX_PERIOD	(1000000ULL * NSEC_PER_SEC)
#define MCTC_PEROUT_MIN_WIDTH	100
#define MCTC_PEROUT_MARGIN	(100 * NSEC_PER_USEC)
#define MCTC_PEROUT_REARM	(20 * NSEC_PER_USEC)

struct mctc_channel {
	struct device_attribute attr;
	struct device_attribute skew_attr, prescaler_attr;
	struct attribute_group group;
	struct attribute *attrs[4];
	char name[16];
	unsigned int length;
	bool can_calibrate;
	s64 skew_q32;		/* ns late relative to the reference input */
};

struct mctc {
	struct device *dev;
	void __iomem *base;
	unsigned int nch;
	unsigned int fifo_depth;
	unsigned int freq;
	struct mctc_irq_control *control;
	u32 internal;

	struct ptp_clock_info info;
	struct ptp_clock *ptp;

	/*
	 * lock protects the anchor and rate, the counter snapshot (NOW_LO then
	 * NOW_HI), the channel enables, the missed-edge bookkeeping, since[],
	 * ready, calibration reservations and the periodic output. The interrupt handler takes it.
	 */
	spinlock_t lock;
	u64 anchor_cyc;
	u64 anchor_ns;
	u32 anchor_frac;
	u64 generation;		/* changes with the mapping */
	u64 mult;
	u64 base_mult;
	u32 measurement;	/* rising-only channels with independent dividers */
	u32 enabled;		/* channels on: rising | falling */
	u32 rising;		/* ENABLE */
	u32 falling;		/* FALLING */
	bool has_skew;		/* selectable source for the last internal input */
	bool has_falling;	/* the hardware timestamps falling edges */
	u8 missed[MCTC_MAX_CHANNELS];
	u64 since[MCTC_MAX_CHANNELS];	/* count at which the channel was enabled */
	bool bad;		/* the counter's clock has failed */
	bool ready;		/* the interrupt is in place */

	/*
	 * The periodic output, under lock. Rising edges are at start, or the
	 * first time after it that is phase past a multiple of the period,
	 * and every period from then on.
	 */
	bool has_pout;		/* there is one */
	bool pout_on;
	u64 pout_period;	/* ns */
	u64 pout_width;		/* ns */
	u64 pout_start;		/* ns: no edge before this */
	u64 pout_phase;		/* ns, below the period */
	u64 pout_next;		/* ns: the edge last armed; 0: none */
	u64 pout_cyc;		/* its target */
	u64 pout_wcyc;		/* its width, counts */
	u64 pout_fall;		/* count at which the last pulse that began ends */
	u64 pout_skipped;	/* edges skipped, not yet logged */
	int pout_err;		/* why the output was turned off, not yet logged */

	u32 calibrating;	/* mask, at most one channel */
	struct mctc_channel *channels;
	struct mutex cal_lock;	/* serializes indexed sysfs accesses */

	struct delayed_work check;	/* the counter's clock, once a second */
	struct mctc_capture *capture;
};

static u32 mctc_read(struct mctc *mctc, unsigned int off)
{
	return readl(mctc->base + off);
}

/* The bridge posts writes: read back so that the write has landed. */
static void mctc_write(struct mctc *mctc, unsigned int off, u32 val)
{
	writel(val, mctc->base + off);
	readl(mctc->base + MCTC_STATUS);
}

/* Called with mctc->lock held: the channels' edges to the hardware. */
static void mctc_write_edges(struct mctc *mctc)
{
	mctc_write(mctc, MCTC_ENABLE, mctc->rising);
	if (mctc->has_falling)
		mctc_write(mctc, MCTC_FALLING, mctc->falling);
}

/* With the lock held or before registration. The last input must have
 * stopped in the counter domain. Leave time for the sampler pipeline
 * after the readback and before another callback can enable capture.
 */
static int mctc_select_source(struct mctc *mctc, u32 mode)
{
	u32 idle, actual;

	if (readl_poll_timeout_atomic(mctc->base + MCTC_IDLE, idle,
				      idle & BIT(mctc->nch - 1), 1, 200))
		return -ETIMEDOUT;
	writel(mode, mctc->base + MCTC_SKEW);
	actual = mctc_read(mctc, MCTC_SKEW);
	udelay(1);
	return actual == mode ? 0 : -EIO;
}

static int mctc_release_source(struct mctc *mctc)
{
	int ret;

	if (!mctc->has_skew || !mctc_read(mctc, MCTC_SKEW))
		return 0;
	ret = mctc_select_source(mctc, 0);
	if (ret != -ETIMEDOUT)
		return ret;

	/* Teardown or probe, with both masks clear. A stopped counter cannot
	 * acknowledge disable. A bounded snapshot then sets NOW_FAILED, which
	 * clears SKEW in hardware. If the counter resumed, retry once.
	 */
	mctc_read(mctc, MCTC_NOW_LO);
	mctc_read(mctc, MCTC_STATUS);
	if (!mctc_read(mctc, MCTC_SKEW))
		return 0;
	return mctc_select_source(mctc, 0);
}

/* Called with mctc->lock held. */
static void mctc_channels_off(struct mctc *mctc)
{
	mctc->enabled = 0;
	mctc->rising = 0;
	mctc->falling = 0;
	mctc_write_edges(mctc);
	if (mctc_release_source(mctc))
		dev_err(mctc->dev, "could not release skew source\n");
}

/*
 * Called with mctc->lock held. The counter's time is lost for good: stop the
 * channels, so that they no longer interrupt, and refuse time from now on.
 */
static void mctc_mark_bad(struct mctc *mctc, const char *why)
{
	if (mctc->bad)
		return;
	dev_err(mctc->dev, "counter clock failed (%s): time unavailable until the driver is loaded again\n",
		why);
	mctc->bad = true;
	mctc->pout_on = false;
	mctc_channels_off(mctc);
	if (mctc->has_pout)
		mctc_write(mctc, MCTC_PEROUT, 0);
}

/*
 * Called with mctc->lock held. Turn the output off, and its interrupt (with EN
 * clear, PEND is clear too).
 */
static void mctc_pout_off(struct mctc *mctc)
{
	if (!mctc->has_pout)
		return;
	mctc->pout_on = false;
	mctc->pout_next = 0;
	if (mctc->bad)
		return;
	mctc_write(mctc, MCTC_PEROUT, 0);
}

/*
 * Called with mctc->lock held. Has the counter's clock failed? STATUS keeps a
 * lost lock, failed snapshot or reset visible until CLEAR.
 */
static bool mctc_failed(struct mctc *mctc)
{
	u32 st;

	if (mctc->bad)
		return true;
	st = mctc_read(mctc, MCTC_STATUS);
	if (!mctc_healthy(st))
		mctc_mark_bad(mctc, "reset, switch, lost lock or failed snapshot");
	return mctc->bad;
}

/* Every tick is legal. Inspect mctc->bad before using the result. */
static u64 mctc_now(struct mctc *mctc, struct ptp_system_timestamp *sts)
{
	u32 lo, hi;

	if (mctc->bad)
		return 0;

	ptp_read_system_prets(sts);
	lo = mctc_read(mctc, MCTC_NOW_LO);
	ptp_read_system_postts(sts);
	hi = mctc_read(mctc, MCTC_NOW_HI);

	mctc_failed(mctc);
	return (u64)hi << 32 | lo;
}

static mctc_q32 mctc_time(struct mctc *mctc, u64 cyc)
{
	return mctc_time_at(mctc->anchor_cyc, mctc->anchor_ns,
			    mctc->anchor_frac, mctc->mult, cyc);
}

static u64 mctc_cyc2ns(struct mctc *mctc, u64 cyc)
{
	return mctc_time(mctc, cyc) >> MCTC_SHIFT;
}

static void mctc_reanchor(struct mctc *mctc, u64 now)
{
	mctc_q32 time = mctc_time(mctc, now);

	mctc->anchor_ns = time >> MCTC_SHIFT;
	mctc->anchor_frac = (u32)time;
	mctc->anchor_cyc = now;
}

static bool mctc_ns2cyc(struct mctc *mctc, u64 ns, u64 *cyc)
{
	return mctc_target(mctc->anchor_cyc, mctc->anchor_ns,
			   mctc->anchor_frac, mctc->mult, ns, cyc);
}

/*
 * Called with mctc->lock held. Disarm the output, and wait until the counter
 * side has followed (about 100 ns): then no pulse can begin, the target can be
 * written, and FIRED (in *st) says whether the edge last armed came out.
 */
static int mctc_pout_disarm(struct mctc *mctc, u32 *st)
{
	u32 val;

	if (mctc_read(mctc, MCTC_PEROUT) & MCTC_PEROUT_ARM)
		mctc_write(mctc, MCTC_PEROUT, MCTC_PEROUT_ON);
	if (readl_poll_timeout_atomic(mctc->base + MCTC_PEROUT, val,
				      !(val & MCTC_PEROUT_BUSY), 1, 200)) {
		mctc_write(mctc, MCTC_PEROUT, 0);
		dev_warn_ratelimited(mctc->dev,
				     "periodic output: still busy (PEROUT %#x)\n", val);
		return -EIO;
	}
	*st = val;
	return 0;
}

/* Called with mctc->lock held. The first edge at or after ns. */
static u64 mctc_pout_edge(struct mctc *mctc, u64 ns)
{
	u64 first = max(mctc->pout_start, mctc->pout_phase);

	if (ns <= first)
		return first;
	return mctc->pout_phase +
	       DIV64_U64_ROUND_UP(ns - mctc->pout_phase, mctc->pout_period) *
	       mctc->pout_period;
}

/* Called with mctc->lock held. ns in counts, at the clock's present rate. */
static u64 mctc_ns2cnt(struct mctc *mctc, u64 ns)
{
	return mctc_ticks(ns, 0, mctc->mult);
}

/*
 * Called with mctc->lock held and the output on. Arm the next rising edge: the
 * first one due MCTC_PEROUT_MARGIN or more from now (or the edge that was due,
 * if it is still MCTC_PEROUT_REARM ahead), and after the last pulse
 * that began has ended (a target reached while the output is high makes no
 * edge). An edge already armed is armed again from the clock's rate and time as
 * they now are, unless it is less than MCTC_PEROUT_MARGIN ahead and !restart:
 * then it stays, and this is called again when it has begun. now: a counter
 * snapshot just taken. restart: the time was stepped, or the schedule replaced,
 * so an armed edge belongs to the old one, however near, and the edges skipped
 * are not counted. Returns 0; -EAGAIN if the edge was armed but the counter
 * had passed its target by then (it will not fire); or another error, with
 * nothing armed.
 */
static int mctc_pout_arm(struct mctc *mctc, u64 now, bool restart)
{
	u64 now_ns, min_ns, next, cyc, low, due = 0;
	bool retry = false;
	unsigned int i;
	u32 st;
	int ret;

	st = mctc_read(mctc, MCTC_PEROUT);
	/* A target the counter has passed never fires: always disarm it. */
	if ((st & MCTC_PEROUT_ARM) && !restart && mctc->pout_cyc > now &&
	    mctc->pout_next < mctc_cyc2ns(mctc, now) + MCTC_PEROUT_MARGIN)
		return 0;
	ret = mctc_pout_disarm(mctc, &st);
	if (ret)
		return ret;
	if (mctc->pout_next) {
		if (st & MCTC_PEROUT_FIRED) {
			mctc->pout_fall = mctc->pout_cyc + mctc->pout_wcyc;
			due = mctc->pout_next + mctc->pout_period;
		} else {
			due = mctc->pout_next;
			retry = true;
		}
	}
	if (restart)
		due = 0;

	/* The poll and the reads above take time: measure the margin from now. */
	now = mctc_now(mctc, NULL);
	if (mctc->bad)
		return -EIO;
	now_ns = mctc_cyc2ns(mctc, now);
	min_ns = now_ns + MCTC_PEROUT_MARGIN;
	/*
	 * An edge disarmed above, from the caller's snapshot, as far enough
	 * ahead to arm again, still is, unless it is now too near even to
	 * write. (A new edge gets the whole margin.)
	 */
	if (retry && due < min_ns && due >= now_ns + MCTC_PEROUT_REARM)
		min_ns = due;
	/* After the last pulse and a gap; the pulse is shorter than a period. */
	low = mctc->pout_fall + MCTC_PEROUT_HW_MIN;
	/* (A grid step less in ns: the count, rounded, decides below.) */
	if (low > now + 1)
		min_ns = max(min_ns, mctc_cyc2ns(mctc, low - 1));
	next = mctc_pout_edge(mctc, min_ns);
	if (!mctc_ns2cyc(mctc, next, &cyc))
		return -ERANGE;
	/* Rounding to the grid can take a target back a little. */
	for (i = 0; (cyc < low || cyc <= now) && i < 2; i++) {
		next += mctc->pout_period;
		if (!mctc_ns2cyc(mctc, next, &cyc))
			return -ERANGE;
	}
	if (cyc < low || cyc <= now)
		return -ERANGE;

	mctc->pout_wcyc = max_t(u64, mctc_ns2cnt(mctc, mctc->pout_width),
				MCTC_PEROUT_HW_MIN);
	if (cyc > U64_MAX - mctc->pout_wcyc - MCTC_PEROUT_HW_MIN)
		return -ERANGE;
	mctc_write(mctc, MCTC_PEROUT_T_LO, lower_32_bits(cyc));
	mctc_write(mctc, MCTC_PEROUT_T_HI, upper_32_bits(cyc));
	mctc_write(mctc, MCTC_PEROUT_W_LO, lower_32_bits(mctc->pout_wcyc));
	mctc_write(mctc, MCTC_PEROUT_W_HI, upper_32_bits(mctc->pout_wcyc));
	writel(MCTC_PEROUT_ON | MCTC_PEROUT_ARM, mctc->base + MCTC_PEROUT);
	st = mctc_read(mctc, MCTC_PEROUT);
	if (!(st & (MCTC_PEROUT_ARM | MCTC_PEROUT_FIRED))) {
		dev_warn_ratelimited(mctc->dev,
				     "periodic output: not armed (PEROUT %#x)\n", st);
		return -EIO;
	}
	if (due && next > due)
		mctc->pout_skipped += div64_u64(next - due, mctc->pout_period);
	mctc->pout_next = next;
	mctc->pout_cyc = cyc;

	/* Armed in time? (The thread may have been held up since the snapshot.) */
	now = mctc_now(mctc, NULL);
	if (mctc->bad)
		return -EIO;
	if ((mctc_read(mctc, MCTC_PEROUT) & MCTC_PEROUT_ARM) && cyc <= now)
		return -EAGAIN;
	return 0;
}

/*
 * Called with mctc->lock held and the output on: as mctc_pout_arm(), again if
 * the edge was armed too late (it is then counted as skipped), up to three
 * times.
 */
static int mctc_pout_program(struct mctc *mctc, u64 now, bool restart)
{
	bool first = restart;
	unsigned int i;
	int ret;

	for (i = 0; i < 3; i++) {
		ret = mctc_pout_arm(mctc, now, restart);
		if (ret != -EAGAIN)
			return ret;
		if (i == 2)
			break;
		restart = false;
		now = mctc_now(mctc, NULL);
		if (mctc->bad)
			return -EIO;
	}
	/*
	 * Held up every time. A request (or a step) fails: the caller can
	 * try again. Otherwise the once-a-second check replaces the edge.
	 */
	return first ? -EBUSY : 0;
}

/* Called with mctc->lock held. The output could not be armed: turn it off. */
static void mctc_pout_stop(struct mctc *mctc, int err)
{
	mctc_pout_off(mctc);
	mctc->pout_err = err;	/* logged by mctc_check_work() */
}

/*
 * Called with mctc->lock held, before the time is stepped: no edge of the old
 * time may come out after the counter snapshot the step is made at.
 */
static void mctc_pout_step_begin(struct mctc *mctc)
{
	u32 st;

	if (mctc->pout_on && !mctc->bad && mctc_pout_disarm(mctc, &st))
		mctc_pout_stop(mctc, -EIO);
}

/*
 * Called with mctc->lock held: after the clock's rate or time has changed
 * (stepped: its time), with the counter snapshot the change was made at. The
 * clock's change stands whatever happens to the output; -EIO if the clock has
 * failed.
 */
static int mctc_pout_changed(struct mctc *mctc, u64 now, bool stepped)
{
	int ret;

	if (!mctc->pout_on)
		return 0;
	ret = mctc_pout_program(mctc, now, stepped);
	if (ret) {
		mctc_pout_stop(mctc, ret);
		mctc_failed(mctc);	/* the failure may be the clock's */
	}
	/* Only a failed clock fails the change itself. */
	return mctc->bad ? -EIO : 0;
}

/*
 * Called with mctc->lock held: on the output's interrupt (late: false), and
 * once a second (late: true). If the edge that was armed has begun, arm the
 * next. Going by the hardware's state (ARM), not by the interrupt, means that
 * the once-a-second call alone keeps the output going. Once a second, also catch an edge armed too late to
 * fire (its target already passed), which would otherwise stay armed for good.
 */
static void mctc_pout_service(struct mctc *mctc, bool late)
{
	u64 now;
	int ret;

	if (!mctc->pout_on || mctc->bad)
		return;
	/* Not armed: the edge has begun. (now is used only on an armed edge.) */
	now = 0;
	if (mctc_read(mctc, MCTC_PEROUT) & MCTC_PEROUT_ARM) {
		if (!late)
			return;
		now = mctc_now(mctc, NULL);
		if (mctc->bad || mctc->pout_cyc > now)
			return;
	}
	ret = mctc_pout_program(mctc, now, false);
	if (ret)
		mctc_pout_stop(mctc, ret);
}

static int mctc_adjfine(struct ptp_clock_info *info, long scaled_ppm)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned long flags;
	u64 now;
	int ret;

	/* Move the anchor to now, so that the new rate applies from now. */
	spin_lock_irqsave(&mctc->lock, flags);
	now = mctc_now(mctc, NULL);
	if (mctc->bad) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	mctc_reanchor(mctc, now);
	mctc->mult = adjust_by_scaled_ppm(mctc->base_mult, scaled_ppm);
	mctc->generation++;
	ret = mctc_pout_changed(mctc, now, false);
	spin_unlock_irqrestore(&mctc->lock, flags);

	return ret;
}

static int mctc_adjtime(struct ptp_clock_info *info, s64 delta)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned long flags;
	u64 now;
	int ret;

	spin_lock_irqsave(&mctc->lock, flags);
	if (!delta) {
		ret = mctc_failed(mctc) ? -EIO : 0;
		spin_unlock_irqrestore(&mctc->lock, flags);
		return ret;
	}
	now = mctc_now(mctc, NULL);
	if (mctc->bad) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	/* Refused before the output is touched; the time only goes on. */
	if ((delta < 0 && mctc_cyc2ns(mctc, now) < -(u64)delta) ||
	    (delta > 0 && mctc_cyc2ns(mctc, now) > KTIME_MAX - delta)) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -ERANGE;
	}
	if (mctc->pout_on) {
		mctc_pout_step_begin(mctc);
		now = mctc_now(mctc, NULL);
		if (mctc->bad) {
			spin_unlock_irqrestore(&mctc->lock, flags);
			return -EIO;
		}
	}
	if (delta >= 0 || mctc->anchor_ns >= -(u64)delta) {
		/* Exact: the anchor's count stays. */
		mctc->anchor_ns += delta;
	} else {
		/* Move the anchor to now, so that it cannot go below 0. */
		mctc_reanchor(mctc, now);
		mctc->anchor_ns += delta;
	}
	mctc->generation++;
	ret = mctc_pout_changed(mctc, now, true);
	spin_unlock_irqrestore(&mctc->lock, flags);

	return ret;
}

/* gettimex64 and getcyclesx64 differ only in the conversion. */
static int mctc_read_ns(struct ptp_clock_info *info, struct timespec64 *ts,
			struct ptp_system_timestamp *sts, bool nominal)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned long flags;
	u64 now, ns;

	spin_lock_irqsave(&mctc->lock, flags);
	now = mctc_now(mctc, sts);
	if (mctc->bad) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	ns = nominal ? mctc_cycles(mctc->base_mult, now) : mctc_cyc2ns(mctc, now);
	spin_unlock_irqrestore(&mctc->lock, flags);

	*ts = ns_to_timespec64(ns);

	return 0;
}

static int mctc_gettimex64(struct ptp_clock_info *info, struct timespec64 *ts,
			   struct ptp_system_timestamp *sts)
{
	return mctc_read_ns(info, ts, sts, false);
}

static int mctc_getcyclesx64(struct ptp_clock_info *info, struct timespec64 *ts,
			     struct ptp_system_timestamp *sts)
{
	return mctc_read_ns(info, ts, sts, true);
}

static int mctc_settime64(struct ptp_clock_info *info,
			  const struct timespec64 *ts)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned long flags;
	u64 now;
	int ret;

	if (!timespec64_valid_strict(ts))
		return -ERANGE;
	spin_lock_irqsave(&mctc->lock, flags);
	mctc_pout_step_begin(mctc);
	now = mctc_now(mctc, NULL);
	if (mctc->bad) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	mctc->anchor_cyc = now;
	mctc->anchor_ns = timespec64_to_ns(ts);
	mctc->anchor_frac = 0;
	mctc->generation++;
	ret = mctc_pout_changed(mctc, now, true);
	spin_unlock_irqrestore(&mctc->lock, flags);

	return ret;
}

/* A time from a request in ns; false if negative, not normalised, or past KTIME_MAX. */
static bool mctc_req_ns(const struct ptp_clock_time *t, u64 *ns)
{
	if (t->sec < 0 || t->sec > KTIME_SEC_MAX || t->nsec >= NSEC_PER_SEC)
		return false;
	*ns = (u64)t->sec * NSEC_PER_SEC + t->nsec;
	return *ns <= KTIME_MAX;
}

/*
 * The core has checked the index and the flags, and that on and phase are
 * below the period (by their seconds first, so not that they are positive or
 * normalised).
 */
static int mctc_pout_enable(struct mctc *mctc, struct ptp_perout_request *rq,
			    int on)
{
	u64 period = 0, width = 0, start = 0, phase = 0, now, wcyc, pcyc, cyc;
	u64 first;
	unsigned long flags;
	int ret;

	if (on) {
		if (!mctc_req_ns(&rq->period, &period) ||
		    period > MCTC_PEROUT_MAX_PERIOD ||
		    period < MCTC_PEROUT_MIN_PERIOD)
			return -ERANGE;
		if (rq->flags & PTP_PEROUT_DUTY_CYCLE) {
			if (!mctc_req_ns(&rq->on, &width))
				return -ERANGE;
		} else {
			width = period / 2;
		}
		if (width < MCTC_PEROUT_MIN_WIDTH ||
		    width > period - MCTC_PEROUT_MIN_WIDTH)
			return -ERANGE;
		/*
		 * The pulse and the gap in counts at the nominal rate, at least
		 * MCTC_PEROUT_MIN_CYC as the hardware will have them: the width
		 * rounded to the grid, and the gap after the shortest spacing
		 * of two targets, each rounded to the grid.
		 */
		wcyc = mctc_ticks(width, 0, mctc->base_mult);
		pcyc = mctc_muladd(period, MCTC_NS_Q32, 0, mctc->base_mult);
		if (wcyc < MCTC_PEROUT_MIN_CYC || pcyc < wcyc ||
		    pcyc - wcyc < MCTC_PEROUT_MIN_CYC)
			return -ERANGE;
		if (rq->flags & PTP_PEROUT_PHASE) {
			if (!mctc_req_ns(&rq->phase, &phase) || phase >= period)
				return -ERANGE;
		} else {
			if (!mctc_req_ns(&rq->start, &start))
				return -ERANGE;
			div64_u64_rem(start, period, &phase);
		}
	}

	spin_lock_irqsave(&mctc->lock, flags);
	if (!on) {
		mctc_pout_off(mctc);
		spin_unlock_irqrestore(&mctc->lock, flags);
		return 0;
	}
	/* Each edge is armed from the interrupt of the one before. */
	if (!mctc->ready) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EAGAIN;
	}
	now = mctc_now(mctc, NULL);
	if (mctc->bad) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	/*
	 * Too far ahead for the counter: refused before the schedule that is
	 * running is touched. (A start already passed is not refused.)
	 */
	if (start > mctc->anchor_ns && !mctc_ns2cyc(mctc, start, &cyc)) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -ERANGE;
	}
	mctc->pout_period = period;
	mctc->pout_width = width;
	mctc->pout_start = start;
	mctc->pout_phase = phase;
	/*
	 * Off and on again: a pulse of the old schedule ends now, so that the
	 * new one's first edge is not held back until it has.
	 */
	mctc_write(mctc, MCTC_PEROUT, 0);
	mctc->pout_on = true;
	mctc->pout_next = 0;
	mctc->pout_fall = 0;
	mctc_write(mctc, MCTC_PEROUT, MCTC_PEROUT_ON);
	ret = mctc_pout_program(mctc, now, true);
	if (ret)	/* Off, rather than running a schedule that was not asked for. */
		mctc_pout_stop(mctc, ret);
	first = mctc->pout_next;
	spin_unlock_irqrestore(&mctc->lock, flags);

	/* After the unlock: a slow console must not hold up the next edge. */
	if (!ret && start && first > start)
		dev_info(mctc->dev,
			 "periodic output: start %llu ns passed or too near; first edge at %llu ns\n",
			 start, first);
	return ret;
}

static int mctc_enable(struct ptp_clock_info *info,
		       struct ptp_clock_request *rq, int on)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned int ch, edges, cur;
	unsigned long flags;
	u32 cal, missed;
	u64 now;

	if (rq->type == PTP_CLK_REQ_PEROUT && mctc->has_pout)
		return mctc_pout_enable(mctc, &rq->perout, on);
	if (rq->type != PTP_CLK_REQ_EXTTS)
		return -EOPNOTSUPP;

	/*
	 * The core has checked the index and the flags. The old ioctl may name
	 * no edge: rising then.
	 */
	ch = rq->extts.index;
	edges = rq->extts.flags & PTP_EXTTS_EDGES;
	if (!edges)
		edges = PTP_RISING_EDGE;
	if ((edges & PTP_FALLING_EDGE) &&
	    (!mctc->has_falling || (on && (mctc->measurement & BIT(ch)))))
		return -EOPNOTSUPP;

	spin_lock_irqsave(&mctc->lock, flags);
	/* No events without the interrupt (before probe ends, after shutdown). */
	if (on && !mctc->ready) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EAGAIN;
	}
	if (on && mctc_failed(mctc)) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	if (on) {
		/* A timed-out calibration may still mask this channel's writes. */
		cal = mctc_read(mctc, MCTC_CAL);
		if ((mctc->calibrating & BIT(ch)) ||
		    ((cal & MCTC_CAL_BUSY) && FIELD_GET(MCTC_CAL_CHAN, cal) == ch)) {
			spin_unlock_irqrestore(&mctc->lock, flags);
			return -EBUSY;
		}
	}
	cur = (mctc->rising & BIT(ch) ? PTP_RISING_EDGE : 0) |
	      (mctc->falling & BIT(ch) ? PTP_FALLING_EDGE : 0);
	if (!on || cur != edges) {
		mctc->enabled &= ~BIT(ch);
		mctc->rising &= ~BIT(ch);
		mctc->falling &= ~BIT(ch);
		mctc_write_edges(mctc);
	}
	if (on && cur != edges) {
		u32 idle;

		if (readl_poll_timeout_atomic(mctc->base + MCTC_IDLE, idle,
					      idle & BIT(ch), 1, 200)) {
			spin_unlock_irqrestore(&mctc->lock, flags);
			return -ETIMEDOUT;
		}

		/*
		 * Newly enabled, or for other edges. Count only the edges
		 * missed from now on, and report only the edges from now on:
		 * the channel may have events from an earlier enable still in
		 * the FIFO. The count is read first, so that an edge missed
		 * between the two is counted, not absorbed.
		 */
		missed = mctc_read(mctc, MCTC_MISSED(ch / 4));
		now = mctc_now(mctc, NULL);
		if (mctc->bad) {
			spin_unlock_irqrestore(&mctc->lock, flags);
			return -EIO;
		}
		mctc->since[ch] = now;
		mctc->missed[ch] = missed >> (8 * (ch % 4));
		mctc->enabled |= BIT(ch);
		if (edges & PTP_RISING_EDGE)
			mctc->rising |= BIT(ch);
		if (edges & PTP_FALLING_EDGE)
			mctc->falling |= BIT(ch);
		mctc_write_edges(mctc);
	}
	spin_unlock_irqrestore(&mctc->lock, flags);

	return 0;
}

/* Called with mctc->lock held. */
static void mctc_check_missed(struct mctc *mctc)
{
	unsigned int k, i, ch;
	u32 val;
	u8 n;

	for (k = 0; k < DIV_ROUND_UP(mctc->nch, 4); k++) {
		if (!(mctc->enabled & (0xfu << (4 * k))))
			continue;
		val = mctc_read(mctc, MCTC_MISSED(k));
		if (mctc_read(mctc, MCTC_UNCERTAIN) & mctc->enabled & (0xfu << (4 * k)))
			dev_warn_ratelimited(mctc->dev, "MISSED[%u] may be incomplete\n", k);
		for (i = 0; i < 4; i++) {
			ch = 4 * k + i;
			if (!(mctc->enabled & BIT(ch)))
				continue;
			/* The counts wrap at 256. */
			n = (u8)(val >> (8 * i)) - mctc->missed[ch];
			if (!n)
				continue;
			mctc->missed[ch] += n;
			dev_warn_ratelimited(mctc->dev,
					     "channel %u: at least %u edges missed\n",
					     ch, n);
		}
	}
}

/*
 * Called with mctc->lock held, from the interrupt handler. The periodic
 * output's interrupt: a pulse has begun. PEND is cleared before the next edge
 * is armed, so that a pulse that begins meanwhile interrupts again; the write
 * clears PEND and changes nothing else, whether or not the output is armed.
 */
static bool mctc_pout_irq(struct mctc *mctc)
{
	if (!mctc->has_pout ||
	    !(mctc_read(mctc, MCTC_PEROUT) & MCTC_PEROUT_PEND))
		return false;
	mctc_write(mctc, MCTC_PEROUT, MCTC_PEROUT_PEND);
	mctc_pout_service(mctc, false);
	return true;
}

/* Called under the IRQ lock after enabling CTRL or finishing service. */
static void mctc_rearm(struct mctc *mctc)
{
	if (mctc->control && mctc->ready && !mctc->bad)
		mctc->control->set_enabled(mctc->control, true);
}

static irqreturn_t mctc_irq(int irq, void *data)
{
	struct ptp_clock_event event = { .type = PTP_CLOCK_EXTTS };
	struct mctc *mctc = data;
	unsigned int limit = min(2 * mctc->fifo_depth, 128U);
	irqreturn_t ret = IRQ_NONE;
	bool events = false;
	unsigned int i, ch;
	struct mctc_event raw;
	struct mctc_channel *chan;
	int result;

	spin_lock(&mctc->lock);
	if (mctc->control)
		mctc->control->set_enabled(mctc->control, false);

	/* Check even on an empty interrupt. */
	mctc_failed(mctc);

	/*
	 * Arm the output's next edge before the drain as well as after it: a
	 * long drain must not delay it past the margin.
	 */
	if (mctc_pout_irq(mctc))
		ret = IRQ_HANDLED;

	/*
	 * Bound the drain. The level interrupt stays asserted while the
	 * FIFO has more work, including arrivals during service.
	 */
	for (i = 0; i < limit; i++) {
		result = mctc_pop(mctc->base, &raw);
		if (!result)
			break;
		events = true;
		if (result < 0) {
			mctc_mark_bad(mctc, "invalid status after event");
			continue;
		}
		ch = raw.channel;
		if (mctc->bad || ch >= mctc->nch ||
		    !((raw.falling ? mctc->falling : mctc->rising) & BIT(ch)) ||
		    raw.tick < mctc->since[ch])
			continue;
		chan = &mctc->channels[ch];
		if (!mctc_timestamp(mctc_time(mctc, raw.tick), raw.phase,
				    chan->skew_q32, mctc->mult, mctc->base_mult, &event))
			continue;
		event.index = ch;
		ptp_clock_event(mctc->ptp, &event);
	}

	if (events) {
		ret = IRQ_HANDLED;
		mctc_pout_irq(mctc);
		mctc_check_missed(mctc);
	}

	mctc_rearm(mctc);
	spin_unlock(&mctc->lock);

	return ret;
}

int mctc_read_tick(struct mctc *mctc, u64 *tick)
{
	guard(spinlock_irqsave)(&mctc->lock);
	*tick = mctc_now(mctc, NULL);
	return mctc->bad ? -EIO : 0;
}
EXPORT_SYMBOL_GPL(mctc_read_tick);

struct mctc_xtstamp {
	ktime_t device;
	struct system_counterval_t system;
};

static int mctc_xtstamp_get_time(ktime_t *device,
				 struct system_counterval_t *system, void *ctx)
{
	struct mctc_xtstamp *xt = ctx;

	*device = xt->device;
	*system = xt->system;

	return 0;
}

/* getcrosststamp and getcrosscycles. Cycles need no mapping, so no retry. */
static int mctc_cross(struct ptp_clock_info *info,
		      struct system_device_crosststamp *cts, bool nominal)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	struct system_time_snapshot snap;
	struct mctc_xtstamp xt;
	struct mctc_pair pair;
	u64 generation;
	int ret, retries = 2;

	/*
	 * Capture can sleep (for example, during MDIO reads). It can take too long
	 * to do inside get_device_system_crosststamp(): a timekeeper update
	 * in that time would make it call back again, and trigger again. So
	 * capture first. If the timekeeper has started a new interval since
	 * the capture, the core interpolates back to it from the snapshot
	 * taken before the trigger.
	 */
retry:
	scoped_guard(spinlock_irqsave, &mctc->lock)
		generation = mctc->generation;
	mctc_snapshot(cts, &snap);

	ret = mctc->capture->read(mctc->capture, mctc, &pair);
	if (ret)
		return ret;

	scoped_guard(spinlock_irqsave, &mctc->lock) {
		if (mctc_failed(mctc))
			return -EIO;
		/* Never use a mapping changed mid-capture. */
		if (!nominal && generation != mctc->generation) {
			if (retries--)
				goto retry;
			return -EAGAIN;
		}
		xt.device = ns_to_ktime(nominal ? mctc_cycles(mctc->base_mult, pair.tick) :
					mctc_cyc2ns(mctc, pair.tick));
	}
	xt.system = pair.system;

	return get_device_system_crosststamp(mctc_xtstamp_get_time, &xt, &snap,
					     cts);
}

static int mctc_getcrosststamp(struct ptp_clock_info *info,
			       struct system_device_crosststamp *cts)
{
	return mctc_cross(info, cts, false);
}

static int mctc_getcrosscycles(struct ptp_clock_info *info,
			       struct system_device_crosststamp *cts)
{
	return mctc_cross(info, cts, true);
}

static const struct ptp_clock_info mctc_info = {
	.name			= "jclark MCTC",
	.max_adj		= 1000000,
	.supported_extts_flags	= PTP_RISING_EDGE | PTP_STRICT_FLAGS,
	.adjfine		= mctc_adjfine,
	.adjtime		= mctc_adjtime,
	.gettimex64		= mctc_gettimex64,
	.getcyclesx64		= mctc_getcyclesx64,
	.settime64		= mctc_settime64,
	.enable			= mctc_enable,
};

static void mctc_disable_channels(struct mctc *mctc)
{
	unsigned long flags;

	spin_lock_irqsave(&mctc->lock, flags);
	mctc->pout_on = false;
	mctc_channels_off(mctc);
	if (mctc->has_pout)
		mctc_write(mctc, MCTC_PEROUT, 0);
	spin_unlock_irqrestore(&mctc->lock, flags);
}

static void mctc_ptp_unregister(void *data)
{
	struct mctc *mctc = data;

	ptp_clock_unregister(mctc->ptp);
	/*
	 * Until ptp_clock_unregister() has removed the character device, an
	 * ioctl could still enable a channel, so disable them all after it.
	 */
	mctc_disable_channels(mctc);
}

/*
 * With no interrupt, the output's edges cannot be armed one after another:
 * stop it, and refuse it from now on.
 */
static void mctc_irq_disable(void *data)
{
	struct mctc *mctc = data;
	unsigned long flags;

	spin_lock_irqsave(&mctc->lock, flags);
	mctc->ready = false;
	if (mctc->control)
		mctc->control->set_enabled(mctc->control, false);
	if (mctc->pout_on)
		mctc_pout_off(mctc);
	mctc_write(mctc, MCTC_CTRL, 0);
	spin_unlock_irqrestore(&mctc->lock, flags);
}

static const char *mctc_ref_kind(u32 refinfo, unsigned int k)
{
	if (!k)
		return "board oscillator";
	if (k > MCTC_MAX_REFS)
		return "input";
	switch (FIELD_GET(MCTC_REFINFO_KIND, refinfo >> (8 * (k - 1)))) {
	case MCTC_REF_OSCILLATOR:
		return "oscillator input";
	case MCTC_REF_EXTERNAL:
		return "external input";
	default:
		return "input";
	}
}

static int mctc_wait_idle(struct mctc *mctc)
{
	u32 idle, mask = GENMASK(mctc->nch - 1, 0);
	int ret;

	ret = readl_poll_timeout(mctc->base + MCTC_IDLE, idle,
				 (idle & mask) == mask, 10, 1000);
	if (ret)
		return dev_err_probe(mctc->dev, ret, "inputs not idle (IDLE %#x, need %#x)\n",
				     idle, mask);
	return 0;
}

/*
 * Ask for a switch of the counter clock and wait for it to end, leaving STATUS
 * in *st. SWITCHING is set as the write lands, so the poll cannot end early.
 */
static int mctc_switch(struct mctc *mctc, unsigned int ref, u32 *st)
{
	int ret;

	if ((*st & MCTC_STATUS_LOCKED) && mctc_wait_idle(mctc))
		return -ETIMEDOUT;
	mctc_write(mctc, MCTC_CLKSEL, ref);
	/* Two attempts at most, each given up within about 11 ms. */
	ret = readl_poll_timeout(mctc->base + MCTC_STATUS, *st,
				 !(*st & MCTC_STATUS_SWITCHING), 1000, 200000);
	if (ret)
		dev_err(mctc->dev, "counter clock switch to reference %u did not end (STATUS %#x)\n",
			ref, *st);
	return ret;
}

/* Can the reference channels' dividers give rate timestamps a second? */
static bool mctc_rate_ok(u32 refhz, unsigned int rate)
{
	return rate && rate <= MCTC_MAX_REF_RATE && refhz && !(refhz % rate) &&
	       refhz / rate - 1 <= MCTC_DIV_MAX;
}

/*
 * Choose the counter's reference (before the counter is used: a switch stops
 * the counter clock and leaves the counter meaningless) and set the dividers
 * of the reference channels. If the reference asked for cannot be used, the
 * counter goes on reference 0, the board's own oscillator.
 */
static int mctc_clock_setup(struct mctc *mctc, unsigned int nref,
			    int clock, unsigned int ref_rate)
{
	struct device *dev = mctc->dev;
	u32 ok, refinfo, divmask, refhz, st;
	unsigned int k, cur, rate, want = 0;
	int ret;

	/* The references are measured over two counts (about 21 ms) after the
	 * FPGA starts, and a switch left from before may still be under way.
	 */
	ret = readl_poll_timeout(mctc->base + MCTC_STATUS, st,
				 (st & MCTC_STATUS_MEASURED) &&
				 !(st & MCTC_STATUS_SWITCHING), 1000, 300000);
	if (ret)
		return dev_err_probe(dev, ret,
				     "clock controller not ready (STATUS %#x)\n", st);

	if (FIELD_GET(MCTC_STATUS_CLKCUR, st) > nref)
		return dev_err_probe(dev, -EINVAL,
				     "invalid current reference (STATUS %#x, NREF %u)\n", st, nref);
	ok = mctc_read(mctc, MCTC_REFOK) & (BIT(nref) - 1);
	refinfo = mctc_read(mctc, MCTC_REFINFO);
	divmask = mctc_read(mctc, MCTC_DIVMASK);
	refhz = mctc_read(mctc, MCTC_REFFREQ);
	if (divmask & ~GENMASK(mctc->nch - 1, 0))
		return dev_err_probe(dev, -EINVAL, "invalid DIVMASK %#x for %u channels\n",
				     divmask, mctc->nch);
	if (nref ? !refhz : (refhz || refinfo))
		return dev_err_probe(dev, -EINVAL,
				     "inconsistent NREF %u, REFFREQ %u and REFINFO %#x\n",
				     nref, refhz, refinfo);
	for (k = 0; k < nref; k++) {
		u32 byte = refinfo >> (8 * k);
		u32 kind = FIELD_GET(MCTC_REFINFO_KIND, byte);

		if (FIELD_GET(MCTC_REFINFO_CHAN, byte) >= mctc->nch ||
		    (kind != MCTC_REF_EXTERNAL && kind != MCTC_REF_OSCILLATOR))
			return dev_err_probe(dev, -EINVAL,
					     "invalid reference %u in REFINFO %#x (%u channels)\n",
					     k + 1, refinfo, mctc->nch);
	}
	if (clock == -1) {
		for (k = 1; k <= nref; k++)
			if ((ok & BIT(k - 1)) &&
			    FIELD_GET(MCTC_REFINFO_KIND, refinfo >> (8 * (k - 1))) ==
				    MCTC_REF_OSCILLATOR) {
				want = k;
				break;
			}
	} else if (clock < -1 || clock > (int)nref) {
		dev_warn(dev, "clock=%d: no such reference, using 0\n", clock);
	} else if (clock > 0 && !(ok & BIT(clock - 1))) {
		dev_warn(dev, "clock=%d: reference %d (%s) not present, using 0\n",
			 clock, clock, mctc_ref_kind(refinfo, clock));
	} else {
		want = clock;
	}

	/* Switch unless already on it and locked. */
	if (nref && (FIELD_GET(MCTC_STATUS_CLKCUR, st) != want ||
		     !(st & MCTC_STATUS_LOCKED) ||
		     (st & (MCTC_STATUS_LOCK_LOST | MCTC_STATUS_SWITCH_FAIL)))) {
		ret = mctc_switch(mctc, want, &st);
		if (ret)
			return ret;
		if ((st & MCTC_STATUS_SWITCH_FAIL) && want) {
			dev_warn(dev, "reference %u (%s) did not lock, using 0\n",
				 want, mctc_ref_kind(refinfo, want));
			/*
			 * Even if the counter is still on 0: a switch to it
			 * qualifies its lock afresh.
			 */
			want = 0;
			ret = mctc_switch(mctc, 0, &st);
			if (ret)
				return ret;
		}
		if (st & MCTC_STATUS_SWITCH_FAIL)
			return dev_err_probe(dev, -EIO,
					     "counter PLL did not lock on the board oscillator (STATUS %#x)\n",
					     st);
	}
	cur = FIELD_GET(MCTC_STATUS_CLKCUR, st);
	if (cur != want)
		return dev_err_probe(dev, -EIO,
				     "counter clock on reference %u, not %u\n",
				     cur, want);

	ret = readl_poll_timeout(mctc->base + MCTC_STATUS, st,
				 (st & MCTC_STATUS_LOCKED) &&
				 !(st & MCTC_STATUS_SWITCHING), 1000, 200000);
	if (ret)
		return dev_err_probe(dev, ret, "counter not ready (STATUS %#x)\n", st);
	ret = mctc_wait_idle(mctc);
	if (ret)
		return ret;

	mctc->measurement = nref ? 0 : divmask;
	rate = ref_rate;
	if (nref && !mctc_rate_ok(refhz, rate)) {
		dev_warn(dev, "invalid ref_rate=%u for %u Hz, trying 1\n", rate, refhz);
		rate = 1;
	}
	for (k = 0; k < mctc->nch; k++) {
		unsigned int i;
		u32 actual, div = nref ? 0 : 9999999;

		if (!(divmask & BIT(k)))
			continue;
		for (i = 0; i < nref; i++) {
			if (FIELD_GET(MCTC_REFINFO_CHAN, refinfo >> (8 * i)) != k)
				continue;
			if (!mctc_rate_ok(refhz, rate))
				return dev_err_probe(dev, -ERANGE,
						     "channel %u cannot divide REFFREQ %u to %u Hz\n",
						     k, refhz, rate);
			div = refhz / rate - 1;
		}
		mctc_write(mctc, MCTC_CHSEL, k);
		mctc_write(mctc, MCTC_DIV, div);
		actual = mctc_read(mctc, MCTC_DIV) & MCTC_DIV_MAX;
		if (actual != div)
			return dev_err_probe(dev, -EIO, "channel %u DIV read %u, wrote %u\n",
					     k, actual, div);
	}
	dev_info(dev, "counter clock on reference %u (%s), inputs present %#x\n",
		 cur, mctc_ref_kind(refinfo, cur), ok);
	return 0;
}

/* Once a second: has the counter's clock failed while nothing used it? */
static void mctc_check_work(struct work_struct *work)
{
	struct mctc *mctc = container_of(to_delayed_work(work), struct mctc, check);
	unsigned long flags;
	u64 skipped;
	int err;

	spin_lock_irqsave(&mctc->lock, flags);
	mctc_failed(mctc);
	mctc_pout_service(mctc, true);
	skipped = mctc->pout_skipped;
	mctc->pout_skipped = 0;
	err = mctc->pout_err;
	mctc->pout_err = 0;
	spin_unlock_irqrestore(&mctc->lock, flags);

	if (err)
		dev_err(mctc->dev, "periodic output: could not arm (%d): turned off\n",
			err);

	/* Logged here, not where they are found: a slow console would skip more. */
	if (skipped)
		dev_warn(mctc->dev, "periodic output: %llu edges skipped\n", skipped);

	schedule_delayed_work(&mctc->check, HZ);
}

static void mctc_check_stop(void *data)
{
	struct mctc *mctc = data;

	cancel_delayed_work_sync(&mctc->check);
}

/* At probe all channels are disabled and the PHC is not yet registered. */
static int mctc_apply(struct mctc *mctc, unsigned int ch, bool probing, u32 command)
{
	u32 st;
	int ret;

	if (command == MCTC_CAL_START && !mctc->channels[ch].can_calibrate)
		return -EOPNOTSUPP;
	/* Reserve this input under the same lock as extts enables. */
	scoped_guard(spinlock_irqsave, &mctc->lock) {
		if ((!probing && !mctc->ready) || mctc_failed(mctc))
			return -EIO;
		if (mctc->calibrating || (mctc->enabled & BIT(ch)) ||
		    (mctc->has_skew && mctc_read(mctc, MCTC_SKEW)) ||
		    (mctc_read(mctc, MCTC_CAL) & MCTC_CAL_BUSY))
			return -EBUSY;
		if (readl_poll_timeout_atomic(mctc->base + MCTC_IDLE, st,
					      st & BIT(ch), 1, 200))
			return -ETIMEDOUT;
		writel(command | ch, mctc->base + MCTC_CAL);
		st = mctc_read(mctc, MCTC_CAL);
		if (FIELD_GET(MCTC_CAL_CHAN, st) != ch)
			return -EIO;
		/* On a working clock, REPLACE fails only for values the sampler refuses. */
		if (!(st & (MCTC_CAL_BUSY | MCTC_CAL_DONE)))
			return command == MCTC_CAL_REPLACE && !mctc_failed(mctc) ? -EINVAL : -EIO;
		mctc->calibrating = BIT(ch);
	}

	/* The burst lasts about 656 us. Leave interrupts and other inputs live. */
	ret = readl_poll_timeout(mctc->base + MCTC_CAL, st,
				 !(st & MCTC_CAL_BUSY), 100, 200000);
	if (!ret && FIELD_GET(MCTC_CAL_CHAN, st) != ch)
		ret = -EIO;
	else if (!ret && !(st & MCTC_CAL_DONE))
		ret = command == MCTC_CAL_REPLACE ? -EINVAL : -EIO;
	guard(spinlock_irqsave)(&mctc->lock);
	mctc->calibrating = 0;
	if ((!probing && !mctc->ready) || mctc_failed(mctc))
		return -EIO;
	return ret;
}

/* Convert the whole and fractional parts separately. Scaling the whole
 * number by 10^10 would lose part of the signed Q32 range.
 */
#define MCTC_SCALE	10000000000ULL

static int mctc_parse_ns(const char **pos, s64 *value)
{
	const char *p = *pos;
	bool negative = *p == '-';
	u64 whole = 0, fraction = 0, scale = 1, mag;

	if (negative || *p == '+')
		p++;
	if (!isdigit(*p))
		return -EINVAL;
	while (isdigit(*p)) {
		whole = 10 * whole + (*p++ - '0');
		if (whole > BIT(31))
			return -ERANGE;
	}
	if (*p++ != '.' || !isdigit(*p))
		return -EINVAL;
	while (isdigit(*p)) {
		if (scale == MCTC_SCALE)
			return -EINVAL;
		fraction = 10 * fraction + (*p++ - '0');
		scale *= 10;
	}
	mag = (whole << 32) + mctc_muladd(fraction, MCTC_NS_Q32,
						       scale / 2, scale);
	if (mag > (1ULL << 63) - !negative)
		return -ERANGE;
	*value = negative ? -mag : mag;
	*pos = p;
	return 0;
}

static int mctc_emit_ns(char *buf, int at, s64 value)
{
	u64 mag = value < 0 ? -(u64)value : value;
	u64 frac = mctc_muladd((u32)mag, MCTC_SCALE,
					    MCTC_NS_Q32 / 2, MCTC_NS_Q32);
	int len;

	len = sysfs_emit_at(buf, at, "%s%llu.%010llu", value < 0 ? "-" : "",
			    mag >> 32, frac);
	while (len > 1 && buf[at + len - 1] == '0' && buf[at + len - 2] != '.')
		len--;
	return len;
}

static ssize_t calibration_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct mctc_channel *chan = container_of(attr, struct mctc_channel, attr);
	struct mctc *mctc = dev_get_drvdata(dev);
	unsigned int k;
	int len = 0;

	guard(mutex)(&mctc->cal_lock);
	/* A command that timed out could still change the active bank. */
	if (mctc_read(mctc, MCTC_CAL) & MCTC_CAL_BUSY)
		return -EBUSY;
	mctc_write(mctc, MCTC_CHSEL, chan - mctc->channels);
	for (k = 0; k < chan->length; k++) {
		u64 value;

		mctc_write(mctc, MCTC_CALBIN, k);
		value = mctc_read(mctc, MCTC_CAL_LO);
		value |= (u64)mctc_read(mctc, MCTC_CAL_HI) << 32;
		len += mctc_emit_ns(buf, len, (s64)value);
		len += sysfs_emit_at(buf, len, "%c", k + 1 == chan->length ? '\n' : ' ');
	}
	if (!mctc_healthy(mctc_read(mctc, MCTC_STATUS)))
		return -EIO;
	return len;
}

static ssize_t calibration_store(struct device *dev, struct device_attribute *attr,
				 const char *buf, size_t len)
{
	struct mctc_channel *chan = container_of(attr, struct mctc_channel, attr);
	struct mctc *mctc = dev_get_drvdata(dev);
	unsigned int ch = chan - mctc->channels, k;
	u32 command;
	int ret;

	/* A full page may be the start of a longer write, cut inside a number. */
	if (len >= PAGE_SIZE || memchr(buf, '\0', len))
		return -EINVAL;
	guard(mutex)(&mctc->cal_lock);
	if (sysfs_streq(buf, "calibrate")) {
		command = MCTC_CAL_START;
	} else if (sysfs_streq(buf, "default")) {
		command = MCTC_CAL_DEFAULT;
	} else {
		/* CHSEL discards any partial line. Only REPLACE makes values
		 * visible, after the FPGA has checked the entire array.
		 */
		if (mctc_read(mctc, MCTC_CAL) & MCTC_CAL_BUSY)
			return -EBUSY;
		mctc_write(mctc, MCTC_CHSEL, ch);
		for (k = 0; k < chan->length; k++) {
			s64 x;

			if (k) {
				if (*buf != ' ' && *buf != '\t')
					return -EINVAL;
				buf += strspn(buf, " \t");
			}
			ret = mctc_parse_ns(&buf, &x);
			if (ret)
				return ret;
			mctc_write(mctc, MCTC_CALBIN, k);
			mctc_write(mctc, MCTC_CAL_LO, (u32)x);
			mctc_write(mctc, MCTC_CAL_HI, (u64)x >> 32);
		}
		if (!sysfs_streq(buf, ""))
			return -EINVAL;
		command = MCTC_CAL_REPLACE;
	}
	ret = mctc_apply(mctc, ch, false, command);
	return ret ? ret : len;
}

static ssize_t skew_source_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct mctc *mctc = dev_get_drvdata(dev);
	u32 mode;

	scoped_guard(spinlock_irqsave, &mctc->lock) {
		mode = mctc_read(mctc, MCTC_SKEW);
	}
	return sysfs_emit(buf, "%s\n", !mode ? "off" : mode & MCTC_SKEW_FIXED ? "fixed" : "ring");
}

static int mctc_set_source(struct mctc *mctc, u32 mode)
{
	int ret;

	guard(spinlock_irqsave)(&mctc->lock);
	if (!mctc->ready || mctc_failed(mctc))
		return -EIO;
	if ((mctc->enabled & BIT(mctc->nch - 1)) || mctc->calibrating ||
	    (mctc_read(mctc, MCTC_CAL) & MCTC_CAL_BUSY))
		return -EBUSY;
	ret = mctc_select_source(mctc, mode);
	if (ret == -ETIMEDOUT)
		return ret;
	return mctc_failed(mctc) ? -EIO : ret;
}

static ssize_t skew_source_store(struct device *dev, struct device_attribute *attr,
				 const char *buf, size_t count)
{
	struct mctc *mctc = dev_get_drvdata(dev);
	u32 mode;
	int ret;

	if (sysfs_streq(buf, "off"))
		mode = 0;
	else if (sysfs_streq(buf, "ring"))
		mode = MCTC_SKEW_RUN;
	else if (sysfs_streq(buf, "fixed"))
		mode = MCTC_SKEW_RUN | MCTC_SKEW_FIXED;
	else
		return -EINVAL;

	ret = mctc_set_source(mctc, mode);
	if (ret)
		return ret;
	return count;
}

static DEVICE_ATTR_RW(skew_source);

static struct attribute *mctc_source_attrs[] = {
	&dev_attr_skew_source.attr,
	NULL,
};

static const struct attribute_group mctc_source_group = {
	.attrs = mctc_source_attrs,
};

static ssize_t skew_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct mctc_channel *chan = container_of(attr, struct mctc_channel, skew_attr);
	struct mctc *mctc = dev_get_drvdata(dev);
	s64 skew;
	int len;

	scoped_guard(spinlock_irqsave, &mctc->lock)
		skew = chan->skew_q32;
	len = mctc_emit_ns(buf, 0, skew);
	return len + sysfs_emit_at(buf, len, "\n");
}

static ssize_t skew_store(struct device *dev, struct device_attribute *attr,
			  const char *buf, size_t len)
{
	struct mctc_channel *chan = container_of(attr, struct mctc_channel, skew_attr);
	struct mctc *mctc = dev_get_drvdata(dev);
	unsigned int ch = chan - mctc->channels;
	const char *p = buf;
	s64 skew = 0;
	u32 cal, idle;
	int ret;

	/* As in calibration_store(), refuse a write that may have been cut. */
	if (len >= PAGE_SIZE || memchr(buf, '\0', len))
		return -EINVAL;
	if (!sysfs_streq(buf, "default")) {
		ret = mctc_parse_ns(&p, &skew);
		if (ret)
			return ret;
		if (!sysfs_streq(p, ""))
			return -EINVAL;
	}

	guard(spinlock_irqsave)(&mctc->lock);
	if (!mctc->ready || mctc_failed(mctc))
		return -EIO;
	cal = mctc_read(mctc, MCTC_CAL);
	if (((mctc->calibrating | mctc->enabled) & BIT(ch)) ||
	    ((cal & MCTC_CAL_BUSY) && FIELD_GET(MCTC_CAL_CHAN, cal) == ch))
		return -EBUSY;
	/* The capture logic takes a moment to acknowledge a disable. */
	if (readl_poll_timeout_atomic(mctc->base + MCTC_IDLE, idle,
				      idle & BIT(ch), 1, 200))
		return -ETIMEDOUT;
	chan->skew_q32 = skew;
	return len;
}

/* Hold cal_lock across CHSEL and DIV, and exclude enables until readback. */
static int mctc_set_prescaler(struct mctc *mctc, unsigned int ch, u32 div)
{
	u32 idle, cal, actual;

	guard(spinlock_irqsave)(&mctc->lock);
	if (!mctc->ready || mctc_failed(mctc))
		return -EIO;
	cal = mctc_read(mctc, MCTC_CAL);
	if (((mctc->calibrating | mctc->enabled) & BIT(ch)) ||
	    ((cal & MCTC_CAL_BUSY) && FIELD_GET(MCTC_CAL_CHAN, cal) == ch))
		return -EBUSY;
	if (readl_poll_timeout_atomic(mctc->base + MCTC_IDLE, idle,
				      idle & BIT(ch), 1, 200))
		return -ETIMEDOUT;
	mctc_write(mctc, MCTC_CHSEL, ch);
	mctc_write(mctc, MCTC_DIV, div);
	actual = mctc_read(mctc, MCTC_DIV);
	return mctc_failed(mctc) || actual != div ? -EIO : 0;
}

static ssize_t prescaler_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct mctc_channel *chan = container_of(attr, struct mctc_channel, prescaler_attr);
	struct mctc *mctc = dev_get_drvdata(dev);
	u32 div;

	guard(mutex)(&mctc->cal_lock);
	scoped_guard(spinlock_irqsave, &mctc->lock) {
		if (!mctc->ready || mctc_failed(mctc))
			return -EIO;
		mctc_write(mctc, MCTC_CHSEL, chan - mctc->channels);
		div = mctc_read(mctc, MCTC_DIV);
		if (mctc_failed(mctc) || div > MCTC_DIV_MAX)
			return -EIO;
	}
	return sysfs_emit(buf, "%u\n", div + 1);
}

static ssize_t prescaler_store(struct device *dev, struct device_attribute *attr,
			       const char *buf, size_t len)
{
	struct mctc_channel *chan = container_of(attr, struct mctc_channel, prescaler_attr);
	struct mctc *mctc = dev_get_drvdata(dev);
	u32 div;
	int ret;

	if (len >= PAGE_SIZE || memchr(buf, '\0', len))
		return -EINVAL;
	if (sysfs_streq(buf, "10000000"))
		div = 9999999;
	else if (sysfs_streq(buf, "10000"))
		div = 9999;
	else if (sysfs_streq(buf, "1"))
		div = 0;
	else
		return -EINVAL;
	guard(mutex)(&mctc->cal_lock);
	ret = mctc_set_prescaler(mctc, chan - mctc->channels, div);
	return ret ? ret : (ssize_t)len;
}

/* 1 to 15 printable characters, usable as a file name, then only NULs. */
static bool mctc_name_ok(const char *name, unsigned int size)
{
	unsigned int len = strnlen(name, size), k;

	if (!len || len == size || !strcmp(name, "skew"))
		return false;
	for (k = 0; k < size; k++) {
		if (k >= len ? name[k] != '\0' :
		    name[k] < 0x21 || name[k] > 0x7e || name[k] == '/' || name[k] == '.')
			return false;
	}
	return true;
}

static int mctc_channels_init(struct mctc *mctc, bool has_cal)
{
	struct device *dev = mctc->dev;
	unsigned int ch, k;
	bool any_cal = false;
	int ret;

	mctc->channels = devm_kcalloc(dev, mctc->nch, sizeof(*mctc->channels), GFP_KERNEL);
	if (!mctc->channels)
		return -ENOMEM;
	ret = devm_mutex_init(dev, &mctc->cal_lock);
	if (ret)
		return ret;
	for (ch = 0; ch < mctc->nch; ch++) {
		struct mctc_channel *chan = &mctc->channels[ch];
		struct device_attribute *attr = &chan->attr;
		u32 info, word = 0;

		chan->group.name = devm_kasprintf(dev, GFP_KERNEL, "channel%u", ch);
		if (!chan->group.name)
			return -ENOMEM;
		chan->group.attrs = chan->attrs;
		sysfs_attr_init(&chan->skew_attr.attr);
		chan->skew_attr.attr.name = "skew";
		chan->skew_attr.attr.mode = 0644;
		chan->skew_attr.show = skew_show;
		chan->skew_attr.store = skew_store;
		chan->attrs[0] = &chan->skew_attr.attr;

		mctc_write(mctc, MCTC_CHSEL, ch);
		info = mctc_read(mctc, MCTC_CHINFO);
		chan->length = FIELD_GET(MCTC_CHINFO_LENGTH, info);
		chan->can_calibrate = info & MCTC_CHINFO_CAL;
		any_cal |= chan->can_calibrate;
		if (!chan->length && !chan->can_calibrate)
			continue;
		if (!chan->length || chan->length > MCTC_MAX_VALUES)
			return dev_err_probe(dev, -EINVAL, "channel %u calibration length %u\n",
					     ch, chan->length);
		for (k = 0; k < sizeof(chan->name); k++) {
			if (!(k % 4))
				word = mctc_read(mctc, MCTC_CAL_NAME0 + k);
			chan->name[k] = (u8)word;
			word >>= 8;
		}
		if (!mctc_name_ok(chan->name, sizeof(chan->name)))
			return dev_err_probe(dev, -EINVAL, "channel %u calibration name invalid\n",
					     ch);
		sysfs_attr_init(&attr->attr);
		attr->attr.name = chan->name;
		attr->attr.mode = 0644;
		attr->show = calibration_show;
		attr->store = calibration_store;
		chan->attrs[1] = &attr->attr;
	}
	if (has_cal != any_cal)
		return dev_err_probe(dev, -EINVAL, "inconsistent calibration capabilities\n");
	return 0;
}

int mctc_setup(struct device *dev, void __iomem *base, resource_size_t size,
	       const struct mctc_options *options)
{
	unsigned long flags;
	unsigned int nref, ch;
	struct mctc *mctc;
	u32 val, freq, version;
	int ret;

	mctc = devm_kzalloc(dev, sizeof(*mctc), GFP_KERNEL);
	if (!mctc)
		return -ENOMEM;
	mctc->dev = dev;
	mctc->base = base;
	spin_lock_init(&mctc->lock);
	mctc->info = mctc_info;
	mctc->info.owner = options->owner;

	if (size < 256)
		return dev_err_probe(dev, -EINVAL, "short register mapping\n");
	val = mctc_read(mctc, MCTC_ID);
	if (val != MCTC_ID_MAGIC)
		return dev_err_probe(dev, -ENODEV, "ID %#010x, not an MCTC\n",
				     val);

	version = mctc_read(mctc, MCTC_VERSION);
	/* Before 1.0 even a minor revision can break compatibility. */
	if (version != 2 && version != 3)
		return dev_err_probe(dev, -ENODEV, "unsupported VERSION %#x, need 0.2 or 0.3\n", version);
	val = mctc_read(mctc, MCTC_INFO);
	nref = FIELD_GET(MCTC_INFO_NREF, val);
	mctc->nch = FIELD_GET(MCTC_INFO_NCH, val);
	if (!mctc->nch || mctc->nch > MCTC_MAX_CHANNELS ||
	    nref > MCTC_MAX_REFS || !FIELD_GET(MCTC_INFO_FIFO_LOG2, val) ||
	    FIELD_GET(MCTC_INFO_FIFO_LOG2, val) > 12)
		return dev_err_probe(dev, -ENODEV, "INFO %#010x\n", val);
	mctc->fifo_depth = 1U << FIELD_GET(MCTC_INFO_FIFO_LOG2, val);
	/* Falling edges, if the hardware has them. */
	if (val & MCTC_INFO_FALLING) {
		mctc->has_falling = true;
		mctc->info.supported_extts_flags |= PTP_FALLING_EDGE;
	}
#ifdef PTP_TIMESTAMP_FRAC
	mctc->info.supported_extts_flags |= PTP_TIMESTAMP_FRAC;
#endif
	mctc->internal = mctc_read(mctc, MCTC_INTERNAL);
	if (mctc->internal & ~GENMASK(mctc->nch - 1, 0))
		return dev_err_probe(dev, -EINVAL, "invalid INTERNAL %#x for %u channels\n",
				     mctc->internal, mctc->nch);

	if (val & MCTC_INFO_SKEW) {
		if (version != 3 || !(mctc->internal & BIT(mctc->nch - 1)))
			return dev_err_probe(dev, -EINVAL, "invalid skew source\n");
		mctc->has_skew = true;
	}

	freq = mctc_read(mctc, MCTC_FREQ);
	if (freq < 1000000 || freq > NSEC_PER_SEC)
		return dev_err_probe(dev, -ERANGE, "unsupported FREQ %u\n", freq);
	mctc->freq = freq;
	mctc->base_mult = div_u64(((u64)NSEC_PER_SEC << MCTC_SHIFT) + freq / 2, freq);
	mctc->mult = mctc->base_mult;

	if (val & MCTC_INFO_PEROUT) {
		mctc->has_pout = true;
		mctc->info.n_per_out = 1;
		mctc->info.supported_perout_flags = PTP_PEROUT_DUTY_CYCLE |
						    PTP_PEROUT_PHASE;
	}

	/* No interrupt, no channels and no output while the counter clock may switch. */
	mctc_write(mctc, MCTC_CTRL, 0);
	mctc_write_edges(mctc);
	if (mctc->has_pout)
		mctc_write(mctc, MCTC_PEROUT, 0);
	scoped_guard(spinlock_irqsave, &mctc->lock) {
		ret = mctc_release_source(mctc);
	}
	if (ret)
		return dev_err_probe(dev, ret, "cannot release skew source\n");
	ret = mctc_channels_init(mctc, val & MCTC_INFO_CAL);
	if (ret)
		return ret;
	ret = readl_poll_timeout(mctc->base + MCTC_CAL, val,
				 !(val & MCTC_CAL_BUSY), 100, 200000);
	if (ret)
		return dev_err_probe(dev, ret, "calibration still busy (CAL %#x)\n", val);
	ret = mctc_clock_setup(mctc, nref, options->clock, options->ref_rate);
	if (ret)
		return ret;

	for (ch = 0; ch < mctc->nch; ch++) {
		struct mctc_channel *chan = &mctc->channels[ch];
		struct device_attribute *attr = &chan->prescaler_attr;

		if (!(mctc->measurement & BIT(ch)))
			continue;
		if (!strcmp(chan->name, "prescaler"))
			return dev_err_probe(dev, -EINVAL, "reserved calibration name\n");
		sysfs_attr_init(&attr->attr);
		attr->attr.name = "prescaler";
		attr->attr.mode = 0644;
		attr->show = prescaler_show;
		attr->store = prescaler_store;
		chan->attrs[chan->length ? 2 : 1] = &attr->attr;
	}
	mctc_write(mctc, MCTC_CLEAR, MCTC_CLEAR_ALL);
	val = mctc_read(mctc, MCTC_STATUS);
	if (!mctc_healthy(val))
		return dev_err_probe(dev, -EIO, "unhealthy counter after CLEAR (STATUS %#x)\n",
				     val);

	/*
	 * A module reload leaves the FPGA running with its old arrays. Restore
	 * every default before the first calibration, since one that times out
	 * can keep the engine busy, and must not stop the probe.
	 */
	for (ch = 0; ch < mctc->nch; ch++) {
		if (!mctc->channels[ch].length)
			continue;
		ret = mctc_apply(mctc, ch, true, MCTC_CAL_DEFAULT);
		if (ret)
			return dev_err_probe(dev, ret, "channel %u defaults failed\n", ch);
	}
	for (ch = 0; ch < mctc->nch; ch++) {
		if (!mctc->channels[ch].can_calibrate)
			continue;
		ret = mctc_apply(mctc, ch, true, MCTC_CAL_START);
		if (mctc->bad)
			return -EIO;
		if (ret)
			dev_warn(dev, "channel %u calibration failed (%d)\n",
				 ch, ret);
	}

	spin_lock_irqsave(&mctc->lock, flags);
	mctc->anchor_cyc = mctc_now(mctc, NULL);
	spin_unlock_irqrestore(&mctc->lock, flags);
	if (mctc->bad)
		return dev_err_probe(dev, -EIO, "no counter snapshot\n");
	mctc->anchor_ns = ktime_get_real_ns();

	dev_set_drvdata(dev, mctc);
	return 0;
}
EXPORT_SYMBOL_GPL(mctc_setup);

int mctc_register(struct device *dev, unsigned int irq, struct mctc_capture *capture,
		  struct mctc_irq_control *control)
{
	struct mctc *mctc = dev_get_drvdata(dev);
	unsigned int ch;
	int ret;

	mctc->control = control;
	if (capture) {
		mctc->capture = capture;
		mctc->info.getcrosststamp = mctc_getcrosststamp;
		mctc->info.getcrosscycles = mctc_getcrosscycles;
	}

	mctc->info.n_ext_ts = mctc->nch;
	mctc->ptp = ptp_clock_register(&mctc->info, dev);
	if (IS_ERR(mctc->ptp))
		return dev_err_probe(dev, PTR_ERR(mctc->ptp),
				     "PTP clock register failed\n");
	if (!mctc->ptp)
		return -ENODEV;
	ret = devm_add_action_or_reset(dev, mctc_ptp_unregister, mctc);
	if (ret)
		return ret;

	/*
	 * The handler uses mctc->ptp. Requesting the interrupt after the clock
	 * is registered means that free_irq(), which waits for a running
	 * handler, comes before the clock is unregistered.
	 */
	ret = devm_request_irq(dev, irq, mctc_irq, 0, dev_name(dev), mctc);
	if (ret)
		return dev_err_probe(dev, ret, "request IRQ %u\n", irq);

	ret = devm_add_action_or_reset(dev, mctc_irq_disable, mctc);
	if (ret)
		return ret;
	scoped_guard(spinlock_irqsave, &mctc->lock) {
		mctc_write(mctc, MCTC_CTRL, MCTC_CTRL_IRQ_EN);
		mctc->ready = true;
		mctc_rearm(mctc);
	}

	/* Stopped before anything above is undone (devm runs in reverse). */
	INIT_DELAYED_WORK(&mctc->check, mctc_check_work);
	ret = devm_add_action_or_reset(dev, mctc_check_stop, mctc);
	if (ret)
		return ret;
	schedule_delayed_work(&mctc->check, HZ);

	dev_info(dev,
		 "ptp%d: %u channels (internal %#x), %s, FIFO %u, %u Hz\n",
		 ptp_clock_index(mctc->ptp), mctc->nch, mctc->internal,
		 mctc->has_falling ? "rising and falling edges" : "rising edges",
		 mctc->fifo_depth, mctc->freq);
	if (mctc->has_pout)
		dev_info(dev, "one periodic output\n");
	if (mctc->has_skew) {
		ret = devm_device_add_group(dev, &mctc_source_group);
		if (ret)
			return ret;
	}
	for (ch = 0; ch < mctc->nch; ch++) {
		ret = devm_device_add_group(dev, &mctc->channels[ch].group);
		if (ret)
			return ret;
	}
	return 0;
}
EXPORT_SYMBOL_GPL(mctc_register);

/* Nothing may come out of the output, or interrupt, after this (kexec). */
void mctc_shutdown(struct device *dev)
{
	struct mctc *mctc = dev_get_drvdata(dev);

	if (!mctc)
		return;
	cancel_delayed_work_sync(&mctc->check);
	/* Let an in-flight sysfs command report its result before clearing ready. */
	guard(mutex)(&mctc->cal_lock);
	mctc_irq_disable(mctc);
	mctc_disable_channels(mctc);
}
EXPORT_SYMBOL_GPL(mctc_shutdown);

MODULE_DESCRIPTION("Multi-channel timestamping clock (MCTC) core");
MODULE_LICENSE("GPL");
