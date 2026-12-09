// SPDX-License-Identifier: GPL-2.0-only
/*
 * PTP hardware clock for the multi-channel timestamping clock (MCTC), a
 * register interface implemented in FPGA designs. The reference design is
 * for the Terasic DE25-Nano (Altera Agilex 5).
 *
 * The MCTC is a free-running 64-bit counter, whose rate the FREQ register gives,
 * and a number of input channels. A rising edge on an enabled channel puts the
 * counter value and the channel number into a FIFO, and a level interrupt is
 * high while the FIFO holds an event. Each channel is an external timestamp
 * (extts) channel of the clock. There is no network interface.
 *
 * The MCTC may have one periodic output (PEROUT): a register on the counter's
 * clock that goes high when the counter reaches a target the driver has
 * written, once for each time it is armed, and low a written width later. The
 * driver computes every rising edge's target from the clock's time (never from
 * the edge before), arms it, and arms the next when that one has begun. The
 * output is also a channel, which timestamps its rising edges: its event is
 * the interrupt at which the next edge is armed. A change of the clock's rate
 * or time programs the pending edge again.
 *
 * The time of the clock is kept in software as an anchor (a counter value and
 * the time at that value) and a rate, so settime, adjtime and adjfine never
 * change the counter itself. The conversion uses a 128-bit product, so it does
 * not overflow however long ago the anchor was set, and nothing has to read
 * the counter periodically.
 *
 * The counter's clock comes from a PLL whose reference the hardware can switch
 * (NREF in INFO): reference 0, the board's own oscillator, or a 10 MHz input
 * (of one of two kinds: for an oscillator, or for an external reference). The
 * driver chooses it once, at probe, before the clock is registered (module
 * parameter "clock"); the rate is the same whatever the reference. Each 10 MHz input is also a channel with a
 * divider, which timestamps every Nth edge (module parameter "ref_rate").
 *
 * If the counter's clock fails after that (its PLL loses its lock, or a
 * counter snapshot does not come back: the hardware then gives up and reads
 * all ones), the clock is marked bad: its channels are disabled, its time
 * functions return -EIO and its events are dropped, until the driver is loaded
 * again. STATUS records both failures until the next switch or CLEAR, and is
 * checked on every use of the counter. A check once a second also catches a
 * failure while the clock is idle.
 *
 * Cross timestamps (PTP_SYS_OFFSET_PRECISE) come from the SMTG hub of an HPS
 * Ethernet MAC (Synopsys XGMAC) that is otherwise unused. The fabric feeds the
 * MCTC's counter into the hubs' fabric counter input, and one trigger (the MAC's
 * GPO0 output going high) makes a hub capture both the HPS system counter
 * (the ARM generic timer's counter) and the fabric counter. The hub's
 * registers are read over that MAC's own MDIO interface, at port 0x15. The
 * MAC is named by the "jclark,smtg-mac" phandle. Its node must be disabled,
 * so that stmmac does not bind to it; this driver takes the MAC's clocks,
 * takes it out of reset, and uses only its MDIO and GPIO registers.
 */

#include <linux/bitfield.h>
#include <linux/bits.h>
#include <linux/cleanup.h>
#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/math64.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/platform_device.h>
#include <linux/ptp_clock_kernel.h>
#include <linux/reset.h>
#include <linux/spinlock.h>
#include <linux/timekeeping.h>
#include <linux/workqueue.h>

#include <clocksource/arm_arch_timer.h>

/* MCTC registers. Every access is one 32-bit read or write. */
#define MCTC_ID			0x00
#define MCTC_INFO		0x04
#define MCTC_FREQ		0x08
#define MCTC_STATUS		0x0c
#define MCTC_CTRL		0x10
#define MCTC_CLEAR		0x14
#define MCTC_ENABLE		0x18
#define MCTC_INTERNAL		0x1c
#define MCTC_NOW_LO		0x20	/* reading takes a snapshot */
#define MCTC_NOW_HI		0x24
#define MCTC_EVT			0x28	/* reading pops an event */
#define MCTC_EVT_LO		0x2c
#define MCTC_EVT_HI		0x30
#define MCTC_CLKSEL		0x34
#define MCTC_REFOK		0x38
#define MCTC_MISSED(k)		(0x40 + 4 * (k))
#define MCTC_REFINFO		0x60
#define MCTC_REFFREQ		0x64
#define MCTC_DIVMASK		0x68
#define MCTC_PEROUT		0x6c
#define MCTC_PEROUT_T_LO		0x70	/* target; written while not armed or busy */
#define MCTC_PEROUT_T_HI		0x74
#define MCTC_PEROUT_W_LO		0x78	/* width; as the target */
#define MCTC_PEROUT_W_HI		0x7c
#define MCTC_DIV(n)		(0x80 + 4 * (n))

#define MCTC_ID_MAGIC		0x4d435443	/* "MCTC" */
#define MCTC_INFO_NCH		GENMASK(7, 0)
#define MCTC_INFO_FIFO_LOG2	GENMASK(15, 8)
#define MCTC_INFO_NREF		GENMASK(19, 16)
#define MCTC_STATUS_LOCKED	BIT(0)
#define MCTC_STATUS_SWITCHING	BIT(1)
#define MCTC_STATUS_SWITCH_FAIL	BIT(2)
#define MCTC_STATUS_LOCK_LOST	BIT(3)
#define MCTC_STATUS_CLKCUR	GENMASK(6, 4)
#define MCTC_STATUS_NOW_FAILED	BIT(7)
#define MCTC_STATUS_MEASURED	BIT(16)
#define MCTC_REFINFO_CHAN	GENMASK(4, 0)
#define MCTC_REFINFO_KIND	GENMASK(7, 6)
#define MCTC_REF_EXTERNAL	1
#define MCTC_REF_OSCILLATOR	2
#define MCTC_MAX_REFS		4	/* REFINFO has a byte for each */
#define MCTC_MAX_REF_RATE	1000	/* events a second on a reference channel */
#define MCTC_DIV_MAX		GENMASK(23, 0)
#define MCTC_NOW_NONE		U64_MAX	/* NOW_LO/HI when the snapshot failed */
#define MCTC_CTRL_IRQ_EN		BIT(0)
#define MCTC_CLEAR_ALL		BIT(0)
#define MCTC_PEROUT_ARM		BIT(0)
#define MCTC_PEROUT_EN		BIT(1)
#define MCTC_PEROUT_BUSY		BIT(2)	/* disarmed; the counter side has yet to follow */
#define MCTC_PEROUT_FIRED	BIT(3)	/* a pulse has begun since ARM was set */
#define MCTC_PEROUT_CHAN		GENMASK(12, 8)
#define MCTC_PEROUT_PRESENT	BIT(31)
#define MCTC_EVT_VALID		BIT(31)
#define MCTC_EVT_CHAN		GENMASK(7, 0)

#define MCTC_MAX_CHANNELS	32

/*
 * The counter counts quarter periods of a 400 MHz clock (FREQ reads
 * 1600000000). An event's timestamp is 16 to 17 counts after the edge reached
 * the channel's samplers: the last sampling instant before the edge, plus 17.
 * Take the 17 off.
 */
#define MCTC_EVT_DELAY		17

/*
 * The periodic output changes on the counter's clock, once in 4 counts: the
 * hardware ignores the low two bits of a target and of a width, and a pulse
 * is 4 clocks at least. The driver refuses a period below 1 ms (it arms each
 * edge from the interrupt of the one before) and a pulse or a gap below
 * 100 ns, and arms no edge less than 100 us ahead: one nearer is skipped.
 */
#define MCTC_PEROUT_GRID		4
#define MCTC_PEROUT_MIN_PERIOD	NSEC_PER_MSEC
#define MCTC_PEROUT_MAX_PERIOD_S	1000000
#define MCTC_PEROUT_MIN_WIDTH	100
#define MCTC_PEROUT_MARGIN	(100 * NSEC_PER_USEC)

/*
 * Nanoseconds = counts * mult >> MCTC_SHIFT. At 1.6 GHz, mult is 0.625 << 32,
 * and one step of mult is 0.37 ppb.
 */
#define MCTC_SHIFT		32

/* XGMAC registers used for the SMTG hub (see dwxgmac2.h, stmmac_mdio.c). */
#define XGMAC_VERSION		0x110
#define XGMAC_VERSION_SNPSVER	GENMASK(7, 0)
#define XGMAC_CORE_2_20		0x22
#define XGMAC_MDIO_ADDR		0x200
#define XGMAC_MDIO_ADDR_PA	GENMASK(20, 16)
#define XGMAC_MDIO_ADDR_REG	GENMASK(4, 0)
#define XGMAC_MDIO_DATA		0x204
#define XGMAC_MDIO_DATA_BUSY	BIT(22)
#define XGMAC_MDIO_DATA_CR	GENMASK(21, 19)
#define XGMAC_MDIO_DATA_CMD	GENMASK(17, 16)
#define XGMAC_MDIO_CMD_READ	3
#define XGMAC_MDIO_DATA_DATA	GENMASK(15, 0)
#define XGMAC_MDIO_C22P		0x220
#define XGMAC_GPIO_STATUS	0x27c
#define XGMAC_GPIO_GPO0		BIT(16)

/* SMTG hub registers, 16 bits each, lowest register lowest bits. */
#define SMTG_PORT		0x15
#define SMTG_SYS_COUNTER	0x0c	/* HPS system counter, 0x0c-0x0f */
#define SMTG_FABRIC_COUNTER	0x10	/* fabric (MCTC) counter, 0x10-0x13 */

static int clock = -1;
module_param(clock, int, 0444);
MODULE_PARM_DESC(clock,
	"Reference of the counter's clock, chosen at probe: -1 (default) the first oscillator input present, else 0; 0 the board's own oscillator; 1-4 a 10 MHz input (if it cannot be used: 0)");

static unsigned int ref_rate = 1;
module_param(ref_rate, uint, 0444);
MODULE_PARM_DESC(ref_rate,
	"Timestamps per second on a 10 MHz input's channel (it timestamps every Nth edge): 1 to 1000, dividing the input's frequency exactly; default 1");

struct mctc_hub {
	void __iomem *base;
	u32 mdio_cr;
	struct mutex lock;	/* one trigger and its readout at a time */
};

struct mctc {
	struct device *dev;
	void __iomem *base;
	unsigned int nch;
	unsigned int nref;	/* references besides 0; 0: no clock control */
	unsigned int fifo_depth;
	u32 internal;

	struct ptp_clock_info info;
	struct ptp_clock *ptp;

	/*
	 * lock protects the anchor and rate, the counter snapshot (NOW_LO then
	 * NOW_HI), the channel enables and the missed-edge bookkeeping. The
	 * interrupt handler takes it.
	 */
	spinlock_t lock;
	u64 anchor_cyc;
	u64 anchor_ns;
	u64 mult;
	u64 base_mult;
	u32 enabled;
	u8 missed[MCTC_MAX_CHANNELS];
	bool bad;		/* the counter's clock has failed */

	/*
	 * The periodic output, under lock. Rising edges are at start, or the
	 * first time after it that is phase past a multiple of the period,
	 * and every period from then on.
	 */
	int pout_ch;		/* its channel; -1: no output */
	bool pout_on;
	u64 pout_period;	/* ns */
	u64 pout_width;		/* ns */
	u64 pout_start;		/* ns: no edge before this */
	u64 pout_phase;		/* ns, below the period */
	u64 pout_next;		/* ns: the edge last armed; 0: none, or the time was stepped */
	u64 pout_cyc;		/* its target */
	u64 pout_margin;	/* MCTC_PEROUT_MARGIN in counts */

	struct delayed_work check;	/* the counter's clock, once a second */
	struct mctc_hub *hub;
};

static u32 mctc_read(struct mctc *mctc, unsigned int off)
{
	return readl(mctc->base + off);
}

/* The bridge posts writes: read back so that the write has landed. */
static void mctc_write(struct mctc *mctc, unsigned int off, u32 val)
{
	writel(val, mctc->base + off);
	readl(mctc->base + off);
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
	mctc->enabled = 0;
	mctc->pout_on = false;
	mctc_write(mctc, MCTC_ENABLE, 0);
	if (mctc->pout_ch >= 0)
		mctc_write(mctc, MCTC_PEROUT, 0);
}

/*
 * Called with mctc->lock held. The periodic output's channel is enabled while
 * the output is on, whether or not anyone has asked for its timestamps.
 */
static void mctc_write_enable(struct mctc *mctc)
{
	u32 en = mctc->enabled;

	if (mctc->pout_on)
		en |= BIT(mctc->pout_ch);
	mctc_write(mctc, MCTC_ENABLE, en);
}

/*
 * Called with mctc->lock held. Has the counter's clock failed? STATUS keeps a
 * lost lock until the next switch, and a failed snapshot until CLEAR, so this
 * sees a failure however brief, whenever it happened since probe.
 */
static bool mctc_failed(struct mctc *mctc)
{
	u32 st;

	if (mctc->bad)
		return true;
	st = mctc_read(mctc, MCTC_STATUS);
	if (!(st & MCTC_STATUS_LOCKED) ||
	    (mctc->nref && (st & MCTC_STATUS_LOCK_LOST)))
		mctc_mark_bad(mctc, "the counter PLL lost its lock");
	else if (st & MCTC_STATUS_NOW_FAILED)
		mctc_mark_bad(mctc, "no counter snapshot");
	return mctc->bad;
}

/*
 * Called with mctc->lock held. Returns MCTC_NOW_NONE if the counter's clock has
 * failed, now or before (the hardware returns all ones when it gives up on a
 * snapshot). STATUS is read after the snapshot, so that a failure before it
 * is seen.
 */
static u64 mctc_now(struct mctc *mctc, struct ptp_system_timestamp *sts)
{
	u32 lo, hi;
	u64 now;

	if (mctc->bad)
		return MCTC_NOW_NONE;

	ptp_read_system_prets(sts);
	lo = mctc_read(mctc, MCTC_NOW_LO);
	ptp_read_system_postts(sts);
	hi = mctc_read(mctc, MCTC_NOW_HI);

	now = (u64)hi << 32 | lo;
	if (now == MCTC_NOW_NONE)
		mctc_mark_bad(mctc, "no counter snapshot");
	if (mctc_failed(mctc))
		return MCTC_NOW_NONE;
	return now;
}

/* Called with mctc->lock held. The counter does not wrap (365 years). */
static u64 mctc_cyc2ns(struct mctc *mctc, u64 cyc)
{
	if (cyc >= mctc->anchor_cyc)
		return mctc->anchor_ns + mul_u64_u64_shr(cyc - mctc->anchor_cyc,
							mctc->mult, MCTC_SHIFT);

	return mctc->anchor_ns - mul_u64_u64_shr(mctc->anchor_cyc - cyc,
						mctc->mult, MCTC_SHIFT);
}

/*
 * Called with mctc->lock held. The count at which the clock reads ns, to the
 * nearest multiple of MCTC_PEROUT_GRID (fpga/lean/TsSpec/Target.lean: within
 * half the grid of the exact count, and never earlier for a later time). The
 * anchor's count is a counter snapshot, itself a multiple of the grid. False if
 * ns is before the anchor.
 */
static bool mctc_ns2cyc(struct mctc *mctc, u64 ns, u64 *cyc)
{
	u64 c;

	if (ns < mctc->anchor_ns)
		return false;
	c = mul_u64_u64_div_u64(ns - mctc->anchor_ns, 1ULL << MCTC_SHIFT,
				mctc->mult);
	*cyc = (mctc->anchor_cyc + c + MCTC_PEROUT_GRID / 2) &
	       ~(u64)(MCTC_PEROUT_GRID - 1);
	return true;
}

/*
 * Called with mctc->lock held, the output on, with a counter snapshot just
 * taken. Arm the next rising edge: the first one due MCTC_PEROUT_MARGIN or more
 * from now. An edge already armed is armed again from the clock's rate and
 * time as they now are, unless it is too near to cancel: then it stays, and
 * this is called again when it has begun. fired: called because an edge has
 * begun (so the next is a period later, or edges were skipped).
 */
static void mctc_pout_program(struct mctc *mctc, u64 now, bool fired)
{
	u64 now_ns, min_ns, next, cyc, width;
	u32 st;

	st = mctc_read(mctc, MCTC_PEROUT);
	if (st & MCTC_PEROUT_ARM) {
		if (mctc->pout_cyc < now + mctc->pout_margin)
			return;
		mctc_write(mctc, MCTC_PEROUT, MCTC_PEROUT_EN);
	}
	/*
	 * Not armed: once the counter side has followed, no pulse can begin,
	 * and the target can be written. (About 100 ns.)
	 */
	if (readl_poll_timeout_atomic(mctc->base + MCTC_PEROUT, st,
				      !(st & MCTC_PEROUT_BUSY), 1, 200)) {
		dev_warn_ratelimited(mctc->dev,
				     "periodic output: still busy (PEROUT %#x)\n", st);
		return;
	}

	now_ns = mctc_cyc2ns(mctc, now);
	min_ns = now_ns + MCTC_PEROUT_MARGIN;
	if (min_ns <= mctc->pout_start || min_ns <= mctc->pout_phase)
		next = max(mctc->pout_start, mctc->pout_phase);
	else
		next = mctc->pout_phase +
		       DIV64_U64_ROUND_UP(min_ns - mctc->pout_phase,
					  mctc->pout_period) * mctc->pout_period;
	if (fired && mctc->pout_next && next > mctc->pout_next + mctc->pout_period)
		dev_warn_ratelimited(mctc->dev,
				     "periodic output: %llu edges skipped\n",
				     div64_u64(next - mctc->pout_next,
					       mctc->pout_period) - 1);
	if (!mctc_ns2cyc(mctc, next, &cyc))
		return;
	width = mul_u64_u64_div_u64(mctc->pout_width, 1ULL << MCTC_SHIFT,
				    mctc->mult);
	width = (width + MCTC_PEROUT_GRID / 2) & ~(u64)(MCTC_PEROUT_GRID - 1);

	mctc_write(mctc, MCTC_PEROUT_T_LO, lower_32_bits(cyc));
	mctc_write(mctc, MCTC_PEROUT_T_HI, upper_32_bits(cyc));
	mctc_write(mctc, MCTC_PEROUT_W_LO, lower_32_bits(width));
	mctc_write(mctc, MCTC_PEROUT_W_HI, upper_32_bits(width));
	writel(MCTC_PEROUT_EN | MCTC_PEROUT_ARM, mctc->base + MCTC_PEROUT);
	st = mctc_read(mctc, MCTC_PEROUT);
	if (!(st & (MCTC_PEROUT_ARM | MCTC_PEROUT_FIRED)))
		dev_warn_ratelimited(mctc->dev,
				     "periodic output: not armed (PEROUT %#x)\n", st);
	mctc->pout_next = next;
	mctc->pout_cyc = cyc;
}

/*
 * Called with mctc->lock held: after the clock's rate or time has changed
 * (stepped: its time), with the counter snapshot the change was made at.
 */
static void mctc_pout_changed(struct mctc *mctc, u64 now, bool stepped)
{
	if (!mctc->pout_on)
		return;
	if (stepped)
		mctc->pout_next = 0;
	mctc_pout_program(mctc, now, false);
}

/*
 * Called with mctc->lock held: on an interrupt, and once a second. If the edge
 * that was armed has begun, arm the next. Going by the hardware's state, not
 * by the output's event, means that a lost event cannot stop the output.
 */
static void mctc_pout_service(struct mctc *mctc)
{
	u64 now;

	if (!mctc->pout_on || mctc->bad)
		return;
	if (mctc_read(mctc, MCTC_PEROUT) & MCTC_PEROUT_ARM)
		return;
	now = mctc_now(mctc, NULL);
	if (now == MCTC_NOW_NONE)
		return;
	mctc_pout_program(mctc, now, true);
}

static int mctc_adjfine(struct ptp_clock_info *info, long scaled_ppm)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned long flags;
	u64 now;

	/* Move the anchor to now, so that the new rate applies from now. */
	spin_lock_irqsave(&mctc->lock, flags);
	now = mctc_now(mctc, NULL);
	if (now == MCTC_NOW_NONE) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	mctc->anchor_ns = mctc_cyc2ns(mctc, now);
	mctc->anchor_cyc = now;
	mctc->mult = adjust_by_scaled_ppm(mctc->base_mult, scaled_ppm);
	mctc_pout_changed(mctc, now, false);
	spin_unlock_irqrestore(&mctc->lock, flags);

	return 0;
}

static int mctc_adjtime(struct ptp_clock_info *info, s64 delta)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned long flags;
	u64 now;

	spin_lock_irqsave(&mctc->lock, flags);
	if (mctc_failed(mctc)) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	mctc->anchor_ns += delta;
	if (mctc->pout_on) {
		now = mctc_now(mctc, NULL);
		if (now != MCTC_NOW_NONE)
			mctc_pout_changed(mctc, now, true);
	}
	spin_unlock_irqrestore(&mctc->lock, flags);

	return 0;
}

static int mctc_gettimex64(struct ptp_clock_info *info, struct timespec64 *ts,
			   struct ptp_system_timestamp *sts)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned long flags;
	u64 now, ns;

	spin_lock_irqsave(&mctc->lock, flags);
	now = mctc_now(mctc, sts);
	if (now == MCTC_NOW_NONE) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	ns = mctc_cyc2ns(mctc, now);
	spin_unlock_irqrestore(&mctc->lock, flags);

	*ts = ns_to_timespec64(ns);

	return 0;
}

static int mctc_settime64(struct ptp_clock_info *info,
			  const struct timespec64 *ts)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned long flags;
	u64 now;

	spin_lock_irqsave(&mctc->lock, flags);
	now = mctc_now(mctc, NULL);
	if (now == MCTC_NOW_NONE) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	mctc->anchor_cyc = now;
	mctc->anchor_ns = timespec64_to_ns(ts);
	mctc_pout_changed(mctc, now, true);
	spin_unlock_irqrestore(&mctc->lock, flags);

	return 0;
}

/* The core has checked the index and the flags, and that on and phase fit the period. */
static int mctc_pout_enable(struct mctc *mctc, struct ptp_perout_request *rq,
			    int on)
{
	u64 period = 0, width = 0, start = 0, phase = 0, now;
	unsigned long flags;

	if (on) {
		if (rq->period.sec < 0 ||
		    rq->period.sec > MCTC_PEROUT_MAX_PERIOD_S)
			return -ERANGE;
		period = rq->period.sec * NSEC_PER_SEC + rq->period.nsec;
		if (period < MCTC_PEROUT_MIN_PERIOD)
			return -ERANGE;
		if (rq->flags & PTP_PEROUT_DUTY_CYCLE)
			width = rq->on.sec * NSEC_PER_SEC + rq->on.nsec;
		else
			width = period / 2;
		if (width < MCTC_PEROUT_MIN_WIDTH ||
		    width > period - MCTC_PEROUT_MIN_WIDTH)
			return -ERANGE;
		if (rq->flags & PTP_PEROUT_PHASE) {
			phase = rq->phase.sec * NSEC_PER_SEC + rq->phase.nsec;
		} else {
			if (rq->start.sec < 0)
				return -ERANGE;
			start = rq->start.sec * NSEC_PER_SEC + rq->start.nsec;
			div64_u64_rem(start, period, &phase);
		}
	}

	spin_lock_irqsave(&mctc->lock, flags);
	if (!on) {
		mctc->pout_on = false;
		if (!mctc->bad) {
			mctc_write(mctc, MCTC_PEROUT, 0);
			mctc_write_enable(mctc);
		}
		spin_unlock_irqrestore(&mctc->lock, flags);
		return 0;
	}
	now = mctc_now(mctc, NULL);
	if (now == MCTC_NOW_NONE) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	mctc->pout_period = period;
	mctc->pout_width = width;
	mctc->pout_start = start;
	mctc->pout_phase = phase;
	mctc->pout_next = 0;
	if (!mctc->pout_on) {
		mctc->pout_on = true;
		mctc_write_enable(mctc);
		mctc_write(mctc, MCTC_PEROUT, MCTC_PEROUT_EN);
	}
	mctc_pout_program(mctc, now, false);
	spin_unlock_irqrestore(&mctc->lock, flags);

	return 0;
}

static int mctc_enable(struct ptp_clock_info *info,
		       struct ptp_clock_request *rq, int on)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	unsigned int ch;
	unsigned long flags;
	u32 missed;

	if (rq->type == PTP_CLK_REQ_PEROUT && mctc->pout_ch >= 0)
		return mctc_pout_enable(mctc, &rq->perout, on);
	if (rq->type != PTP_CLK_REQ_EXTTS)
		return -EOPNOTSUPP;

	/* The core has checked the index and the flags. */
	ch = rq->extts.index;

	spin_lock_irqsave(&mctc->lock, flags);
	if (on && mctc_failed(mctc)) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	if (on) {
		/* Count only the edges missed from now on. */
		missed = mctc_read(mctc, MCTC_MISSED(ch / 4));
		mctc->missed[ch] = missed >> (8 * (ch % 4));
		mctc->enabled |= BIT(ch);
	} else {
		mctc->enabled &= ~BIT(ch);
	}
	mctc_write_enable(mctc);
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
					     "channel %u: %u edges missed\n",
					     ch, n);
		}
	}
}

static irqreturn_t mctc_irq(int irq, void *data)
{
	struct ptp_clock_event event = { .type = PTP_CLOCK_EXTTS };
	struct mctc *mctc = data;
	irqreturn_t ret = IRQ_NONE;
	unsigned int i, ch;
	u32 evt, lo, hi;
	u64 cyc;

	spin_lock(&mctc->lock);

	/* Once per drain: on a failed clock the events are taken and dropped. */
	mctc_failed(mctc);

	/*
	 * The line is high while the FIFO holds an event, and goes low once
	 * EVT has been read with the FIFO empty. Bound the loop in case the
	 * bus returns nonsense.
	 */
	for (i = 0; i < 2 * mctc->fifo_depth; i++) {
		evt = mctc_read(mctc, MCTC_EVT);
		if (!(evt & MCTC_EVT_VALID))
			break;
		ret = IRQ_HANDLED;
		lo = mctc_read(mctc, MCTC_EVT_LO);
		hi = mctc_read(mctc, MCTC_EVT_HI);

		ch = FIELD_GET(MCTC_EVT_CHAN, evt);
		/* An event from a channel just disabled, or on a failed clock. */
		if (ch >= mctc->nch || !(mctc->enabled & BIT(ch)) || mctc->bad)
			continue;

		cyc = ((u64)hi << 32 | lo) - MCTC_EVT_DELAY;
		event.index = ch;
		event.timestamp = mctc_cyc2ns(mctc, cyc);
		ptp_clock_event(mctc->ptp, &event);
	}

	if (ret == IRQ_HANDLED) {
		mctc_check_missed(mctc);
		mctc_pout_service(mctc);
	}

	spin_unlock(&mctc->lock);

	return ret;
}

/* SMTG hub */

static int mctc_hub_mdio_wait(struct mctc_hub *hub)
{
	u32 val;

	return readl_poll_timeout(hub->base + XGMAC_MDIO_DATA, val,
				  !(val & XGMAC_MDIO_DATA_BUSY), 5, 10000);
}

static int mctc_hub_mdio_read(struct mctc_hub *hub, unsigned int reg)
{
	int ret;

	ret = mctc_hub_mdio_wait(hub);
	if (ret)
		return ret;

	writel(FIELD_PREP(XGMAC_MDIO_ADDR_PA, SMTG_PORT) |
	       FIELD_PREP(XGMAC_MDIO_ADDR_REG, reg),
	       hub->base + XGMAC_MDIO_ADDR);
	writel(FIELD_PREP(XGMAC_MDIO_DATA_CR, hub->mdio_cr) |
	       FIELD_PREP(XGMAC_MDIO_DATA_CMD, XGMAC_MDIO_CMD_READ) |
	       XGMAC_MDIO_DATA_BUSY,
	       hub->base + XGMAC_MDIO_DATA);

	ret = mctc_hub_mdio_wait(hub);
	if (ret)
		return ret;

	return FIELD_GET(XGMAC_MDIO_DATA_DATA,
			 readl(hub->base + XGMAC_MDIO_DATA));
}

/* Read a 64-bit capture: four 16-bit registers, lowest bits first. */
static int mctc_hub_read64(struct mctc_hub *hub, unsigned int first, u64 *val)
{
	int i, ret;

	*val = 0;
	for (i = 0; i < 4; i++) {
		ret = mctc_hub_mdio_read(hub, first + i);
		if (ret < 0)
			return ret;
		*val |= (u64)ret << (16 * i);
	}

	return 0;
}

static void mctc_hub_gpo0(struct mctc_hub *hub, bool high)
{
	u32 val;

	val = readl(hub->base + XGMAC_GPIO_STATUS);
	if (high)
		val |= XGMAC_GPIO_GPO0;
	else
		val &= ~XGMAC_GPIO_GPO0;
	writel(val, hub->base + XGMAC_GPIO_STATUS);
	readl(hub->base + XGMAC_GPIO_STATUS);
}

struct mctc_xtstamp {
	ktime_t device;
	struct system_counterval_t system;
};

/* Trigger the hub and read its captures. */
static int mctc_hub_capture(struct mctc *mctc, struct mctc_xtstamp *xt)
{
	struct mctc_hub *hub = mctc->hub;
	u64 sys0, sys1, sys_cap, mctc0, mctc1, mctc_cap;
	unsigned long flags;
	int ret;

	guard(mutex)(&hub->lock);

	mctc_hub_gpo0(hub, false);

	spin_lock_irqsave(&mctc->lock, flags);
	mctc0 = mctc_now(mctc, NULL);
	spin_unlock_irqrestore(&mctc->lock, flags);
	if (mctc0 == MCTC_NOW_NONE)
		return -EIO;
	sys0 = arch_timer_read_counter();

	/* The rising edge of GPO0 triggers the capture. */
	mctc_hub_gpo0(hub, true);
	udelay(1);

	sys1 = arch_timer_read_counter();
	spin_lock_irqsave(&mctc->lock, flags);
	mctc1 = mctc_now(mctc, NULL);
	spin_unlock_irqrestore(&mctc->lock, flags);
	if (mctc1 == MCTC_NOW_NONE) {
		mctc_hub_gpo0(hub, false);
		return -EIO;
	}

	ret = mctc_hub_read64(hub, SMTG_SYS_COUNTER, &sys_cap);
	if (!ret)
		ret = mctc_hub_read64(hub, SMTG_FABRIC_COUNTER, &mctc_cap);

	mctc_hub_gpo0(hub, false);

	if (ret) {
		dev_err_ratelimited(mctc->dev, "SMTG hub: MDIO read failed: %d\n",
				    ret);
		return ret;
	}

	/*
	 * Each capture must lie between readings of its own counter taken
	 * before and after the trigger; otherwise the hub did not capture on
	 * this trigger.
	 */
	if (sys_cap < sys0 || sys_cap > sys1 ||
	    mctc_cap < mctc0 || mctc_cap > mctc1) {
		dev_err_ratelimited(mctc->dev,
				    "SMTG hub: capture outside its bracket: system counter %llu not in [%llu, %llu] or MCTC %llu not in [%llu, %llu]\n",
				    sys_cap, sys0, sys1, mctc_cap, mctc0, mctc1);
		return -EIO;
	}

	/* The counter's clock may have failed since mctc1. */
	spin_lock_irqsave(&mctc->lock, flags);
	if (mctc_failed(mctc)) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	xt->device = ns_to_ktime(mctc_cyc2ns(mctc, mctc_cap));
	spin_unlock_irqrestore(&mctc->lock, flags);

	xt->system = (struct system_counterval_t) {
		.cycles = sys_cap,
		.cs_id = CSID_ARM_ARCH_COUNTER,
	};

	return 0;
}

static int mctc_xtstamp_get_time(ktime_t *device,
				 struct system_counterval_t *system, void *ctx)
{
	struct mctc_xtstamp *xt = ctx;

	*device = xt->device;
	*system = xt->system;

	return 0;
}

static int mctc_getcrosststamp(struct ptp_clock_info *info,
			       struct system_device_crosststamp *cts)
{
	struct mctc *mctc = container_of(info, struct mctc, info);
	struct system_time_snapshot snap;
	struct mctc_xtstamp xt;
	int ret;

	/*
	 * The MDIO reads take a few hundred microseconds, which is too long
	 * to do inside get_device_system_crosststamp(): a timekeeper update
	 * in that time would make it call back again, and trigger again. So
	 * capture first. If the timekeeper has started a new interval since
	 * the capture, the core interpolates back to it from the snapshot
	 * taken before the trigger.
	 */
	ktime_get_snapshot_id(cts->clock_id, &snap);

	ret = mctc_hub_capture(mctc, &xt);
	if (ret)
		return ret;

	return get_device_system_crosststamp(mctc_xtstamp_get_time, &xt, &snap,
					     cts);
}

static void mctc_hub_clk_put(void *data)
{
	struct clk *clk = data;

	clk_disable_unprepare(clk);
	clk_put(clk);
}

/* Take one of the MAC's clocks, so that clk_disable_unused leaves it on. */
static int mctc_hub_clk_get(struct device *dev, struct device_node *np,
			    const char *name)
{
	struct clk *clk;
	int ret;

	clk = of_clk_get_by_name(np, name);
	if (IS_ERR(clk))
		return dev_err_probe(dev, PTR_ERR(clk),
				     "SMTG MAC %pOF: no %s clock\n", np, name);
	ret = clk_prepare_enable(clk);
	if (ret) {
		clk_put(clk);
		return dev_err_probe(dev, ret,
				     "SMTG MAC %pOF: %s clock enable failed\n",
				     np, name);
	}

	return devm_add_action_or_reset(dev, mctc_hub_clk_put, clk);
}

static void mctc_hub_reset_put(void *data)
{
	struct reset_control *rst = data;

	reset_control_assert(rst);
	reset_control_put(rst);
}

static int mctc_hub_probe(struct mctc *mctc)
{
	struct device *dev = mctc->dev;
	struct device_node *np __free(device_node) =
		of_parse_phandle(dev->of_node, "jclark,smtg-mac", 0);
	struct reset_control *rst;
	struct mctc_hub *hub;
	struct resource res;
	u32 val;
	int ret;

	if (!np) {
		dev_info(dev, "no SMTG MAC: no cross timestamps\n");
		return 0;
	}

	/* An enabled MAC belongs to its own driver. */
	if (of_device_is_available(np))
		return dev_err_probe(dev, -EBUSY,
				     "SMTG MAC %pOF is enabled\n", np);

	hub = devm_kzalloc(dev, sizeof(*hub), GFP_KERNEL);
	if (!hub)
		return -ENOMEM;
	ret = devm_mutex_init(dev, &hub->lock);
	if (ret)
		return ret;

	ret = of_address_to_resource(np, 0, &res);
	if (ret)
		return dev_err_probe(dev, ret, "SMTG MAC %pOF: no registers\n",
				     np);
	hub->base = devm_ioremap_resource(dev, &res);
	if (IS_ERR(hub->base))
		return PTR_ERR(hub->base);

	val = 0;
	of_property_read_u32(np, "snps,clk-csr", &val);
	if (val > FIELD_MAX(XGMAC_MDIO_DATA_CR))
		return dev_err_probe(dev, -EINVAL,
				     "SMTG MAC %pOF: snps,clk-csr %u\n",
				     np, val);
	hub->mdio_cr = val;

	/* The clocks first, then out of reset. */
	ret = mctc_hub_clk_get(dev, np, "stmmaceth");
	if (ret)
		return ret;
	ret = mctc_hub_clk_get(dev, np, "ptp_ref");
	if (ret)
		return ret;

	rst = of_reset_control_array_get_exclusive(np);
	if (IS_ERR(rst))
		return dev_err_probe(dev, PTR_ERR(rst),
				     "SMTG MAC %pOF: no resets\n", np);
	ret = reset_control_deassert(rst);
	if (ret) {
		reset_control_put(rst);
		return dev_err_probe(dev, ret,
				     "SMTG MAC %pOF: reset release failed\n",
				     np);
	}
	ret = devm_add_action_or_reset(dev, mctc_hub_reset_put, rst);
	if (ret)
		return ret;
	fsleep(10000);

	/* Ports above 3 can be clause 22 ports from core 2.20 on. */
	val = readl(hub->base + XGMAC_VERSION);
	if (FIELD_GET(XGMAC_VERSION_SNPSVER, val) < XGMAC_CORE_2_20)
		return dev_err_probe(dev, -ENODEV,
				     "SMTG MAC %pOF: XGMAC version %#x\n",
				     np, val);
	val = readl(hub->base + XGMAC_MDIO_C22P);
	writel(val | BIT(SMTG_PORT), hub->base + XGMAC_MDIO_C22P);
	readl(hub->base + XGMAC_MDIO_C22P);

	mctc->hub = hub;
	mctc->info.getcrosststamp = mctc_getcrosststamp;
	dev_info(dev, "SMTG hub of %pOF: cross timestamps\n", np);

	return 0;
}

static const struct ptp_clock_info mctc_info = {
	.owner			= THIS_MODULE,
	.name			= "jclark MCTC",
	.max_adj		= 1000000,
	.supported_extts_flags	= PTP_RISING_EDGE | PTP_STRICT_FLAGS,
	.adjfine		= mctc_adjfine,
	.adjtime		= mctc_adjtime,
	.gettimex64		= mctc_gettimex64,
	.settime64		= mctc_settime64,
	.enable			= mctc_enable,
};

static void mctc_disable_channels(struct mctc *mctc)
{
	unsigned long flags;

	spin_lock_irqsave(&mctc->lock, flags);
	mctc->enabled = 0;
	mctc->pout_on = false;
	mctc_write(mctc, MCTC_ENABLE, 0);
	if (mctc->pout_ch >= 0)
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

static void mctc_irq_disable(void *data)
{
	struct mctc *mctc = data;

	mctc_write(mctc, MCTC_CTRL, 0);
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

/*
 * Ask for a switch of the counter clock and wait for it to end, leaving STATUS
 * in *st. SWITCHING is set as the write lands, so the poll cannot end early.
 */
static int mctc_switch(struct mctc *mctc, unsigned int ref, u32 *st)
{
	int ret;

	mctc_write(mctc, MCTC_CLKSEL, ref);
	/* Two attempts at most, each given up within about 11 ms. */
	ret = readl_poll_timeout(mctc->base + MCTC_STATUS, *st,
				 !(*st & MCTC_STATUS_SWITCHING), 1000, 200000);
	if (ret)
		dev_err(mctc->dev, "counter clock switch to reference %u did not end\n",
			ref);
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
static int mctc_clock_setup(struct mctc *mctc, unsigned int nref)
{
	struct device *dev = mctc->dev;
	u32 ok, refinfo, divmask, refhz, st;
	unsigned int k, cur, rate, want = 0;
	int ret;

	nref = min_t(unsigned int, nref, MCTC_MAX_REFS);

	/* The references are measured over two counts (about 21 ms) after the
	 * FPGA starts, and a switch left from before may still be under way.
	 */
	ret = readl_poll_timeout(mctc->base + MCTC_STATUS, st,
				 (st & MCTC_STATUS_MEASURED) &&
				 !(st & MCTC_STATUS_SWITCHING), 1000, 300000);
	if (ret)
		return dev_err_probe(dev, ret,
				     "clock controller not ready (STATUS %#x)\n", st);

	ok = mctc_read(mctc, MCTC_REFOK) & GENMASK(nref - 1, 0);
	refinfo = mctc_read(mctc, MCTC_REFINFO);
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
	if (FIELD_GET(MCTC_STATUS_CLKCUR, st) != want ||
	    !(st & MCTC_STATUS_LOCKED) || (st & MCTC_STATUS_LOCK_LOST)) {
		ret = mctc_switch(mctc, want, &st);
		if (ret)
			return ret;
		if ((st & MCTC_STATUS_SWITCH_FAIL) && want) {
			dev_warn(dev, "reference %u (%s) did not lock, using 0\n",
				 want, mctc_ref_kind(refinfo, want));
			/*
			 * Even if the counter is still on 0: a switch to it
			 * qualifies its lock afresh and clears LOCK_LOST.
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

	divmask = mctc_read(mctc, MCTC_DIVMASK);
	refhz = mctc_read(mctc, MCTC_REFFREQ);
	rate = ref_rate;
	if (!mctc_rate_ok(refhz, rate)) {
		dev_warn(dev, "ref_rate=%u: not 1 to %u dividing %u Hz; using 1\n",
			 rate, MCTC_MAX_REF_RATE, refhz);
		rate = 1;
	}
	if (!mctc_rate_ok(refhz, rate)) {
		dev_warn(dev, "REFFREQ %u Hz: dividers left as they are\n", refhz);
	} else {
		for (k = 1; k <= nref; k++) {
			unsigned int ch = FIELD_GET(MCTC_REFINFO_CHAN,
						    refinfo >> (8 * (k - 1)));

			if (ch < mctc->nch && (divmask & BIT(ch)))
				mctc_write(mctc, MCTC_DIV(ch), refhz / rate - 1);
		}
	}

	dev_info(dev, "counter clock on reference %u (%s); 10 MHz inputs present %#x\n",
		 cur, mctc_ref_kind(refinfo, cur), ok);
	return 0;
}

/* Once a second: has the counter's clock failed while nothing used it? */
static void mctc_check_work(struct work_struct *work)
{
	struct mctc *mctc = container_of(to_delayed_work(work), struct mctc, check);
	unsigned long flags;

	spin_lock_irqsave(&mctc->lock, flags);
	mctc_failed(mctc);
	mctc_pout_service(mctc);
	spin_unlock_irqrestore(&mctc->lock, flags);

	schedule_delayed_work(&mctc->check, HZ);
}

static void mctc_check_stop(void *data)
{
	struct mctc *mctc = data;

	cancel_delayed_work_sync(&mctc->check);
}

static int mctc_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	unsigned long flags;
	unsigned int irq;
	struct mctc *mctc;
	u32 val, freq;
	int ret;

	mctc = devm_kzalloc(dev, sizeof(*mctc), GFP_KERNEL);
	if (!mctc)
		return -ENOMEM;
	mctc->dev = dev;
	spin_lock_init(&mctc->lock);
	mctc->info = mctc_info;

	mctc->base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(mctc->base))
		return PTR_ERR(mctc->base);

	val = mctc_read(mctc, MCTC_ID);
	if (val != MCTC_ID_MAGIC)
		return dev_err_probe(dev, -ENODEV, "ID %#010x, not an MCTC\n",
				     val);

	val = mctc_read(mctc, MCTC_INFO);
	mctc->nch = FIELD_GET(MCTC_INFO_NCH, val);
	if (!mctc->nch || mctc->nch > MCTC_MAX_CHANNELS ||
	    FIELD_GET(MCTC_INFO_FIFO_LOG2, val) > 12)
		return dev_err_probe(dev, -ENODEV, "INFO %#010x\n", val);
	mctc->fifo_depth = 1U << FIELD_GET(MCTC_INFO_FIFO_LOG2, val);
	mctc->internal = mctc_read(mctc, MCTC_INTERNAL) & GENMASK(mctc->nch - 1, 0);

	freq = mctc_read(mctc, MCTC_FREQ);
	if (!freq)
		return dev_err_probe(dev, -ENODEV, "FREQ is 0\n");

	/* The periodic output, if there is one, and its channel. */
	mctc->pout_ch = -1;
	val = mctc_read(mctc, MCTC_PEROUT);
	if ((val & MCTC_PEROUT_PRESENT) &&
	    FIELD_GET(MCTC_PEROUT_CHAN, val) < mctc->nch) {
		mctc->pout_ch = FIELD_GET(MCTC_PEROUT_CHAN, val);
		mctc->pout_margin = div_u64((u64)freq * MCTC_PEROUT_MARGIN,
					    NSEC_PER_SEC);
		mctc->info.n_per_out = 1;
		mctc->info.supported_perout_flags = PTP_PEROUT_DUTY_CYCLE |
						    PTP_PEROUT_PHASE;
	}

	/* No interrupt, no channels and no output while the counter clock may switch. */
	mctc_write(mctc, MCTC_CTRL, 0);
	mctc_write(mctc, MCTC_ENABLE, 0);
	if (mctc->pout_ch >= 0)
		mctc_write(mctc, MCTC_PEROUT, 0);
	val = mctc_read(mctc, MCTC_INFO);
	mctc->nref = FIELD_GET(MCTC_INFO_NREF, val);
	if (mctc->nref) {
		ret = mctc_clock_setup(mctc, mctc->nref);
		if (ret)
			return ret;
	}

	/* A lock lost since the last switch would make mctc_failed() refuse. */
	ret = readl_poll_timeout(mctc->base + MCTC_STATUS, val,
				 (val & MCTC_STATUS_LOCKED) &&
				 !(mctc->nref && (val & MCTC_STATUS_LOCK_LOST)),
				 1000, 100000);
	if (ret)
		return dev_err_probe(dev, ret, "counter PLL not locked (STATUS %#x)\n",
				     val);

	/* Nothing in the FIFO; NOW_FAILED cleared. */
	mctc_write(mctc, MCTC_CLEAR, MCTC_CLEAR_ALL);

	mctc->base_mult = div_u64(((u64)NSEC_PER_SEC << MCTC_SHIFT) + freq / 2,
				  freq);
	mctc->mult = mctc->base_mult;
	spin_lock_irqsave(&mctc->lock, flags);
	mctc->anchor_cyc = mctc_now(mctc, NULL);
	spin_unlock_irqrestore(&mctc->lock, flags);
	if (mctc->anchor_cyc == MCTC_NOW_NONE)
		return dev_err_probe(dev, -EIO, "no counter snapshot\n");
	mctc->anchor_ns = ktime_get_real_ns();

	ret = mctc_hub_probe(mctc);
	if (ret)
		return ret;

	ret = platform_get_irq(pdev, 0);
	if (ret < 0)
		return ret;
	irq = ret;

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

	mctc_write(mctc, MCTC_CTRL, MCTC_CTRL_IRQ_EN);
	ret = devm_add_action_or_reset(dev, mctc_irq_disable, mctc);
	if (ret)
		return ret;

	/* Stopped before anything above is undone (devm runs in reverse). */
	INIT_DELAYED_WORK(&mctc->check, mctc_check_work);
	ret = devm_add_action_or_reset(dev, mctc_check_stop, mctc);
	if (ret)
		return ret;
	schedule_delayed_work(&mctc->check, HZ);

	dev_info(dev,
		 "ptp%d: %u channels (internal %#x), FIFO %u, %u Hz\n",
		 ptp_clock_index(mctc->ptp), mctc->nch, mctc->internal,
		 mctc->fifo_depth, freq);
	if (mctc->pout_ch >= 0)
		dev_info(dev, "periodic output, on channel %d\n", mctc->pout_ch);

	return 0;
}

static const struct of_device_id mctc_of_match[] = {
	{ .compatible = "jclark,mctc" },
	{ }
};
MODULE_DEVICE_TABLE(of, mctc_of_match);

static struct platform_driver mctc_driver = {
	.probe = mctc_probe,
	.driver = {
		.name = "ptp-jclark-mctc",
		.of_match_table = mctc_of_match,
	},
};
module_platform_driver(mctc_driver);

MODULE_DESCRIPTION("PTP clock for the multi-channel timestamping clock (MCTC)");
MODULE_LICENSE("GPL");
