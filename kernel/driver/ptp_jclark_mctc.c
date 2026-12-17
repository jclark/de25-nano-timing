// SPDX-License-Identifier: GPL-2.0-only
/*
 * PTP hardware clock for the multi-channel timestamping clock (MCTC), a
 * register interface implemented in FPGA designs. The reference design is
 * for the Terasic DE25-Nano (Altera Agilex 5).
 *
 * The MCTC is a free-running 64-bit counter, whose rate the FREQ register gives,
 * and a number of input channels. An edge on an enabled channel (rising, or,
 * where the hardware can, falling or both: PTP_RISING_EDGE, PTP_FALLING_EDGE)
 * puts the counter value and the channel number into a FIFO, and a level interrupt is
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
#include <linux/ctype.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/kstrtox.h>
#include <linux/math64.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/platform_device.h>
#include <linux/ptp_clock_kernel.h>
#include <linux/reset.h>
#include <linux/spinlock.h>
#include <linux/sysfs.h>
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
#define MCTC_ENABLE		0x18	/* channels that timestamp rising edges */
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
#define MCTC_FALLING		0x3c	/* channels that timestamp falling edges */
#define MCTC_PEROUT		0x6c
#define MCTC_PEROUT_T_LO		0x70	/* target; written while not armed or busy */
#define MCTC_PEROUT_T_HI		0x74
#define MCTC_PEROUT_W_LO		0x78	/* width; as the target */
#define MCTC_PEROUT_W_HI		0x7c
#define MCTC_DIV(n)		(0x80 + 4 * (n))

#define MCTC_CAL			0xd4
#define MCTC_CAL_COUNT(k)	(0xd8 + 4 * (k))
#define MCTC_CAL_CHAN		GENMASK(4, 0)
#define MCTC_CAL_START		BIT(8)
#define MCTC_CAL_BUSY		BIT(9)
#define MCTC_CAL_DONE		BIT(10)
#define MCTC_CAL_BINS		GENMASK(19, 16)
#define MCTC_BINS		4
#define MCTC_MIN_EDGES		4096

#define MCTC_ID_MAGIC		0x4d435443	/* "MCTC" */
#define MCTC_INFO_NCH		GENMASK(7, 0)
#define MCTC_INFO_FIFO_LOG2	GENMASK(15, 8)
#define MCTC_INFO_NREF		GENMASK(19, 16)
#define MCTC_INFO_FALLING	BIT(20)	/* FALLING and EVT_FALLING exist */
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
#define MCTC_PEROUT_LEVEL	BIT(4)
#define MCTC_PEROUT_IE		BIT(5)	/* a pulse's beginning raises the interrupt */
/* A pulse has begun. A write of 1 clears it, and does nothing else. */
#define MCTC_PEROUT_PEND	BIT(6)
/* 0. Not 0: an older design, whose output was a channel and had no interrupt. */
#define MCTC_PEROUT_CHAN		GENMASK(12, 8)
#define MCTC_PEROUT_ZERO		(GENMASK(30, 24) | GENMASK(15, 13) | BIT(7))
/* What the driver writes while the output is on, besides ARM. */
#define MCTC_PEROUT_ON		(MCTC_PEROUT_EN | MCTC_PEROUT_IE)
#define MCTC_PEROUT_PRESENT	BIT(31)
#define MCTC_EVT_VALID		BIT(31)
#define MCTC_EVT_CHAN		GENMASK(7, 0)
#define MCTC_EVT_FALLING		BIT(8)	/* PTP's events do not say which edge */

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
 * (or a gap) is 4 clocks (MCTC_PEROUT_HW_MIN counts) at least. The driver
 * refuses a period below 1 ms (it arms each edge from the interrupt of the
 * one before) and a pulse or a gap below 100 ns or below MCTC_PEROUT_MIN_CYC
 * counts (twice the hardware's, so that rounding to the grid and the clock's
 * rate adjustment cannot take either below the hardware's), and arms no new
 * edge less than 100 us ahead: one nearer is skipped. An edge that was due,
 * and is still 20 us or more ahead, is armed (again). A period above
 * 1,000,000 s is refused too, so that the edge arithmetic has room.
 */
#define MCTC_PEROUT_GRID		4
#define MCTC_PEROUT_HW_MIN	(4 * MCTC_PEROUT_GRID)
#define MCTC_PEROUT_MIN_CYC	(2 * MCTC_PEROUT_HW_MIN)
#define MCTC_PEROUT_MIN_PERIOD	NSEC_PER_MSEC
#define MCTC_PEROUT_MAX_PERIOD	(1000000ULL * NSEC_PER_SEC)
#define MCTC_PEROUT_MIN_WIDTH	100
#define MCTC_PEROUT_MARGIN	(100 * NSEC_PER_USEC)
#define MCTC_PEROUT_REARM	(20 * NSEC_PER_USEC)

/*
 * Nanoseconds = counts * mult >> MCTC_SHIFT. At 1.6 GHz, mult is 0.625 << 32,
 * and one step of mult is 0.37 ppb.
 */
#define MCTC_SHIFT		32
#define MCTC_NS_Q32		(1LL << MCTC_SHIFT)
#define MCTC_PERIOD_Q32		(5 * MCTC_NS_Q32 / 2)	/* 2.5 ns */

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

struct mctc_channel {
	struct device_attribute attr;
	s64 bin_center_q32[MCTC_BINS];	/* ns from the start of the period */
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
	 * NOW_HI), the channel enables, the missed-edge bookkeeping, since[],
	 * ready, bin calibration and the periodic output. The interrupt handler takes it.
	 */
	spinlock_t lock;
	u64 anchor_cyc;
	u64 anchor_ns;
	u64 mult;
	u64 base_mult;
	u32 enabled;		/* channels on: rising | falling */
	u32 rising;		/* ENABLE */
	u32 falling;		/* FALLING */
	bool has_falling;	/* the hardware timestamps falling edges */
	u8 missed[MCTC_MAX_CHANNELS];
	u64 since[MCTC_MAX_CHANNELS];	/* count at which the channel was enabled */
	bool bad;		/* the counter's clock has failed */
	bool ready;		/* the interrupt is in place */
	u32 freq;		/* FREQ */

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

	u32 calibrating_bins;	/* mask, at most one channel */
	struct mctc_channel *channels;	/* NULL on cores without CAL */
	struct attribute_group bin_centers_group;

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

/* Called with mctc->lock held: the channels' edges to the hardware. */
static void mctc_write_edges(struct mctc *mctc)
{
	mctc_write(mctc, MCTC_ENABLE, mctc->rising);
	if (mctc->has_falling)
		mctc_write(mctc, MCTC_FALLING, mctc->falling);
}

/* Called with mctc->lock held. */
static void mctc_channels_off(struct mctc *mctc)
{
	mctc->enabled = 0;
	mctc->rising = 0;
	mctc->falling = 0;
	mctc_write_edges(mctc);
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
 * cyc is already corrected for MCTC_EVT_DELAY. Its low bits name the
 * interval starting at that sample, including bin 3 after a borrow.
 * Keep the fraction discarded by cyc2ns (signed, since an event may
 * precede the anchor), apply the same rate to the bin center and round
 * just once to the nanoseconds that PTP accepts.
 */
static u64 mctc_event_ns(struct mctc *mctc, unsigned int ch, u64 cyc)
{
	unsigned int bin;
	u64 ns, offset;
	s64 frac;

	if (!mctc->channels)
		return mctc_cyc2ns(mctc, cyc);

	bin = cyc & (MCTC_BINS - 1);
	cyc -= bin;
	ns = mctc_cyc2ns(mctc, cyc);
	if (cyc >= mctc->anchor_cyc)
		frac = lower_32_bits((cyc - mctc->anchor_cyc) * mctc->mult);
	else
		frac = -(s64)lower_32_bits((mctc->anchor_cyc - cyc) * mctc->mult);

	offset = mctc->channels[ch].bin_center_q32[bin];
	frac += mul_u64_u64_div_u64(offset, mctc->mult, mctc->base_mult);
	return ns + ((frac + (1LL << (MCTC_SHIFT - 1))) >> MCTC_SHIFT);
}

/*
 * Called with mctc->lock held. The count at which the clock reads ns, to the
 * nearest multiple of MCTC_PEROUT_GRID: within half the grid of the exact
 * count, and never earlier for a later time (the count is monotonic in ns,
 * and so is rounding it; the design's repository has a proof). The
 * anchor's count is a counter snapshot, itself a multiple of the grid. False if
 * ns is before the anchor, or too far ahead for the counter.
 */
static bool mctc_ns2cyc(struct mctc *mctc, u64 ns, u64 *cyc)
{
	u64 c;

	if (ns < mctc->anchor_ns)
		return false;
	/* The quotient must fit (some architectures' division traps). */
	if ((ns - mctc->anchor_ns) >> MCTC_SHIFT >= mctc->mult)
		return false;
	c = mul_u64_u64_div_u64(ns - mctc->anchor_ns, 1ULL << MCTC_SHIFT,
				mctc->mult);
	if (c >= U64_MAX - mctc->anchor_cyc - MCTC_PEROUT_GRID)
		return false;
	*cyc = (mctc->anchor_cyc + c + MCTC_PEROUT_GRID / 2) &
	       ~(u64)(MCTC_PEROUT_GRID - 1);
	return true;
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
	u64 c = mul_u64_u64_div_u64(ns, 1ULL << MCTC_SHIFT, mctc->mult);

	return (c + MCTC_PEROUT_GRID / 2) & ~(u64)(MCTC_PEROUT_GRID - 1);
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
	if (now == MCTC_NOW_NONE)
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
	if (low > now + MCTC_PEROUT_GRID)
		min_ns = max(min_ns, mctc_cyc2ns(mctc, low - MCTC_PEROUT_GRID));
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
	if (now == MCTC_NOW_NONE)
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
		if (now == MCTC_NOW_NONE)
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
		if (now == MCTC_NOW_NONE || mctc->pout_cyc > now)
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
	if (now == MCTC_NOW_NONE) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	mctc->anchor_ns = mctc_cyc2ns(mctc, now);
	mctc->anchor_cyc = now;
	mctc->mult = adjust_by_scaled_ppm(mctc->base_mult, scaled_ppm);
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
	if (now == MCTC_NOW_NONE) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	/* Refused before the output is touched; the time only goes on. */
	if (delta < 0 && mctc_cyc2ns(mctc, now) < -(u64)delta) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -ERANGE;
	}
	if (mctc->pout_on) {
		mctc_pout_step_begin(mctc);
		now = mctc_now(mctc, NULL);
		if (now == MCTC_NOW_NONE) {
			spin_unlock_irqrestore(&mctc->lock, flags);
			return -EIO;
		}
	}
	if (delta >= 0 || mctc->anchor_ns >= -(u64)delta) {
		/* Exact: the anchor's count stays. */
		mctc->anchor_ns += delta;
	} else {
		/* Move the anchor to now, so that it cannot go below 0. */
		mctc->anchor_ns = mctc_cyc2ns(mctc, now) + delta;
		mctc->anchor_cyc = now;
	}
	ret = mctc_pout_changed(mctc, now, true);
	spin_unlock_irqrestore(&mctc->lock, flags);

	return ret;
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
	int ret;

	spin_lock_irqsave(&mctc->lock, flags);
	mctc_pout_step_begin(mctc);
	now = mctc_now(mctc, NULL);
	if (now == MCTC_NOW_NONE) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	mctc->anchor_cyc = now;
	mctc->anchor_ns = timespec64_to_ns(ts);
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
		wcyc = mul_u64_u32_div(width, mctc->freq, NSEC_PER_SEC);
		pcyc = mul_u64_u32_div(period, mctc->freq, NSEC_PER_SEC);
		wcyc = (wcyc + MCTC_PEROUT_GRID / 2) & ~(u64)(MCTC_PEROUT_GRID - 1);
		pcyc &= ~(u64)(MCTC_PEROUT_GRID - 1);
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
	if (now == MCTC_NOW_NONE) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EIO;
	}
	/*
	 * Too far ahead for the counter: refused before the schedule that is
	 * running is touched. (A start already passed is not refused.)
	 */
	if (start && !mctc_ns2cyc(mctc, max(start, mctc->anchor_ns), &cyc)) {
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
	u32 missed;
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
	if ((edges & PTP_FALLING_EDGE) && !mctc->has_falling)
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
	if (on && (mctc->calibrating_bins & BIT(ch))) {
		spin_unlock_irqrestore(&mctc->lock, flags);
		return -EBUSY;
	}
	cur = (mctc->rising & BIT(ch) ? PTP_RISING_EDGE : 0) |
	      (mctc->falling & BIT(ch) ? PTP_FALLING_EDGE : 0);
	if (on && cur != edges) {
		/*
		 * Newly enabled, or for other edges. Count only the edges
		 * missed from now on, and report only the edges from now on:
		 * the channel may have events from an earlier enable still in
		 * the FIFO. The count is read first, so that an edge missed
		 * between the two is counted, not absorbed.
		 */
		missed = mctc_read(mctc, MCTC_MISSED(ch / 4));
		now = mctc_now(mctc, NULL);
		if (now == MCTC_NOW_NONE) {
			spin_unlock_irqrestore(&mctc->lock, flags);
			return -EIO;
		}
		mctc->since[ch] = now;
		mctc->missed[ch] = missed >> (8 * (ch % 4));
		mctc->enabled |= BIT(ch);
		mctc->rising &= ~BIT(ch);
		mctc->falling &= ~BIT(ch);
		if (edges & PTP_RISING_EDGE)
			mctc->rising |= BIT(ch);
		if (edges & PTP_FALLING_EDGE)
			mctc->falling |= BIT(ch);
	} else if (!on) {
		mctc->enabled &= ~BIT(ch);
		mctc->rising &= ~BIT(ch);
		mctc->falling &= ~BIT(ch);
	}
	mctc_write_edges(mctc);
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

static irqreturn_t mctc_irq(int irq, void *data)
{
	struct ptp_clock_event event = { .type = PTP_CLOCK_EXTTS };
	struct mctc *mctc = data;
	irqreturn_t ret = IRQ_NONE;
	bool events = false;
	unsigned int i, ch;
	u32 evt, lo, hi;
	u64 cyc;

	spin_lock(&mctc->lock);

	/* Once per drain: on a failed clock the events are taken and dropped. */
	mctc_failed(mctc);

	/*
	 * Arm the output's next edge before the drain as well as after it: a
	 * long drain must not delay it past the margin.
	 */
	if (mctc_pout_irq(mctc))
		ret = IRQ_HANDLED;

	/*
	 * The line is also high while the FIFO holds an event, until
	 * EVT has been read with the FIFO empty. Bound the loop in case the
	 * bus returns nonsense.
	 */
	for (i = 0; i < 2 * mctc->fifo_depth; i++) {
		evt = mctc_read(mctc, MCTC_EVT);
		if (!(evt & MCTC_EVT_VALID))
			break;
		events = true;
		lo = mctc_read(mctc, MCTC_EVT_LO);
		hi = mctc_read(mctc, MCTC_EVT_HI);

		ch = FIELD_GET(MCTC_EVT_CHAN, evt);
		/* An event from a channel just disabled, or on a failed clock. */
		if (ch >= mctc->nch || !(mctc->enabled & BIT(ch)) || mctc->bad)
			continue;

		cyc = ((u64)hi << 32 | lo) - MCTC_EVT_DELAY;
		if (cyc < mctc->since[ch])
			continue;
		event.index = ch;
		event.timestamp = mctc_event_ns(mctc, ch, cyc);
		ptp_clock_event(mctc->ptp, &event);
	}

	if (events) {
		ret = IRQ_HANDLED;
		mctc_pout_irq(mctc);
		mctc_check_missed(mctc);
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

/*
 * Each count measures a bin width. Calculate the centers from the cumulative
 * counts, rounding to the nearest unit of 2^-32 ns.
 */
static int mctc_bin_centers(s64 *centers, const u32 *counts)
{
	unsigned int k;
	u32 total = 0, sum = 0;

	for (k = 0; k < MCTC_BINS; k++) {
		if (!counts[k] || counts[k] > GENMASK(18, 0))
			return -EIO;
		total += counts[k];
	}
	if (total < MCTC_MIN_EDGES)
		return -EIO;

	for (k = 0; k < MCTC_BINS; k++) {
		u64 num = (u64)(2 * sum + counts[k]) * MCTC_PERIOD_Q32;

		centers[k] = DIV_ROUND_CLOSEST_ULL(num, 2 * total);
		if (centers[k] >= MCTC_PERIOD_Q32 || (k && centers[k] <= centers[k - 1]))
			return -EIO;
		sum += counts[k];
	}
	return 0;
}

/* At probe all channels are disabled and the PHC is not yet registered. */
static int mctc_calibrate_bins(struct mctc *mctc, unsigned int ch, bool probing)
{
	u32 counts[MCTC_BINS], st;
	s64 centers[MCTC_BINS];
	unsigned int k;
	int ret;

	/* Reserve this input under the same lock as extts enables. */
	scoped_guard(spinlock_irqsave, &mctc->lock) {
		if ((!probing && !mctc->ready) || mctc_failed(mctc))
			return -EIO;
		if (mctc->calibrating_bins || (mctc->enabled & BIT(ch)) ||
		    (mctc_read(mctc, MCTC_CAL) & MCTC_CAL_BUSY))
			return -EBUSY;
		writel(MCTC_CAL_START | ch, mctc->base + MCTC_CAL);
		st = mctc_read(mctc, MCTC_CAL);
		if (!(st & MCTC_CAL_BUSY) || FIELD_GET(MCTC_CAL_CHAN, st) != ch)
			return -EIO;
		mctc->calibrating_bins = BIT(ch);
	}

	/* The burst lasts about 656 us. Leave interrupts and other inputs live. */
	ret = readl_poll_timeout(mctc->base + MCTC_CAL, st,
				 !(st & MCTC_CAL_BUSY), 100, 20000);
	if (!ret && (!(st & MCTC_CAL_DONE) || FIELD_GET(MCTC_CAL_CHAN, st) != ch))
		ret = -EIO;
	if (!ret) {
		for (k = 0; k < MCTC_BINS; k++)
			counts[k] = mctc_read(mctc, MCTC_CAL_COUNT(k));
		ret = mctc_bin_centers(centers, counts);
	}

	guard(spinlock_irqsave)(&mctc->lock);
	mctc->calibrating_bins = 0;
	if ((!probing && !mctc->ready) || mctc_failed(mctc))
		return -EIO;
	if (!ret)
		memcpy(mctc->channels[ch].bin_center_q32, centers, sizeof(centers));
	return ret;
}

/* Ten decimal places suffice to round-trip every Q32 fraction. */
#define MCTC_DECIMALS		10
#define MCTC_SCALE		10000000000ULL

static s64 mctc_decimal_to_q32(s64 decimal)
{
	u64 mag = decimal < 0 ? -(u64)decimal : decimal;
	s64 q32 = mul_u64_add_u64_div_u64(mag, MCTC_NS_Q32, MCTC_SCALE / 2, MCTC_SCALE);

	return decimal < 0 ? -q32 : q32;
}

/* Parse one signed decimal in ns. Require digits on both sides of the point. */
static int mctc_parse_ns(const char **pos, s64 *value)
{
	const char *start = *pos, *p = start, *frac;
	char token[24];
	s64 decimal;

	if (*p == '+' || *p == '-')
		p++;
	if (!isdigit(*p))
		return -EINVAL;
	while (isdigit(*p))
		p++;
	if (*p++ != '.')
		return -EINVAL;
	frac = p;
	while (isdigit(*p))
		p++;
	if (p == frac || p - frac > MCTC_DECIMALS || p - start >= sizeof(token))
		return -EINVAL;
	memcpy(token, start, p - start);
	token[p - start] = '\0';
	if (kstrtodec64(token, MCTC_DECIMALS, &decimal))
		return -EINVAL;
	*value = mctc_decimal_to_q32(decimal);
	*pos = p;
	return 0;
}

static int mctc_parse_bin_centers(s64 *centers, const char *buf)
{
	unsigned int k;

	for (k = 0; k < MCTC_BINS; k++) {
		if (k) {
			if (*buf != ' ' && *buf != '\t')
				return -EINVAL;
			buf += strspn(buf, " \t");
		}
		if (*buf == '-' || mctc_parse_ns(&buf, &centers[k]) ||
		    centers[k] >= MCTC_PERIOD_Q32 || (k && centers[k] <= centers[k - 1]))
			return -EINVAL;
	}
	return sysfs_streq(buf, "") ? 0 : -EINVAL;
}

static int mctc_emit_ns(char *buf, int at, s64 value)
{
	u64 mag = value < 0 ? -(u64)value : value;
	u64 decimal, ns, frac;
	int len;

	/* Prefer the shorter spelling when it gives the same binary value. */
	decimal = mul_u64_add_u64_div_u64(mag, MCTC_SCALE / 10, MCTC_NS_Q32 / 2,
					   MCTC_NS_Q32) * 10;
	if (mctc_decimal_to_q32(decimal) != mag)
		decimal = mul_u64_add_u64_div_u64(mag, MCTC_SCALE, MCTC_NS_Q32 / 2,
						   MCTC_NS_Q32);
	ns = div64_u64_rem(decimal, MCTC_SCALE, &frac);
	len = sysfs_emit_at(buf, at, "%s%llu.%0*llu", value < 0 ? "-" : "",
			    ns, MCTC_DECIMALS, frac);
	while (len > 1 && buf[at + len - 1] == '0' && buf[at + len - 2] != '.')
		len--;
	return len;
}

static ssize_t bin_centers_show(struct device *dev, struct device_attribute *attr,
				char *buf)
{
	struct mctc_channel *chan = container_of(attr, struct mctc_channel, attr);
	struct mctc *mctc = dev_get_drvdata(dev);
	s64 centers[MCTC_BINS];
	unsigned int k;
	int len = 0;

	scoped_guard(spinlock_irqsave, &mctc->lock)
		memcpy(centers, chan->bin_center_q32, sizeof(centers));
	for (k = 0; k < MCTC_BINS; k++) {
		len += mctc_emit_ns(buf, len, centers[k]);
		len += sysfs_emit_at(buf, len, "%c", k + 1 == MCTC_BINS ? '\n' : ' ');
	}
	return len;
}

static ssize_t bin_centers_store(struct device *dev, struct device_attribute *attr,
				 const char *buf, size_t len)
{
	struct mctc_channel *chan = container_of(attr, struct mctc_channel, attr);
	struct mctc *mctc = dev_get_drvdata(dev);
	unsigned int ch = chan - mctc->channels;
	s64 centers[MCTC_BINS];
	int ret;

	if (memchr(buf, '\0', len))
		return -EINVAL;
	if (sysfs_streq(buf, "calibrate")) {
		ret = mctc_calibrate_bins(mctc, ch, false);
		if (ret)
			return ret;
		return len;
	}

	ret = mctc_parse_bin_centers(centers, buf);
	if (ret)
		return ret;
	guard(spinlock_irqsave)(&mctc->lock);
	if (mctc->calibrating_bins & BIT(ch))
		return -EBUSY;
	memcpy(chan->bin_center_q32, centers, sizeof(centers));
	return len;
}

static int mctc_bins_init(struct mctc *mctc, resource_size_t size)
{
	struct device *dev = mctc->dev;
	struct attribute **attrs;
	unsigned int ch, k, nbins;

	if (size < MCTC_CAL + sizeof(u32))
		return 0;
	nbins = FIELD_GET(MCTC_CAL_BINS, mctc_read(mctc, MCTC_CAL));
	if (!nbins)
		return 0;
	/* The event delay and periodic output grid assume four bins per clock. */
	if (nbins != MCTC_BINS || size < MCTC_CAL_COUNT(MCTC_BINS) ||
	    mctc->freq != MCTC_BINS * 400000000U)
		return dev_err_probe(dev, -EINVAL, "invalid CAL geometry (%u bins)\n", nbins);

	mctc->channels = devm_kcalloc(dev, mctc->nch, sizeof(*mctc->channels), GFP_KERNEL);
	attrs = devm_kcalloc(dev, mctc->nch + 1, sizeof(*attrs), GFP_KERNEL);
	if (!mctc->channels || !attrs)
		return -ENOMEM;

	for (ch = 0; ch < mctc->nch; ch++) {
		struct mctc_channel *chan = &mctc->channels[ch];
		struct device_attribute *attr = &chan->attr;

		for (k = 0; k < MCTC_BINS; k++)
			chan->bin_center_q32[k] = (2 * k + 1) * MCTC_PERIOD_Q32 / (2 * MCTC_BINS);
		sysfs_attr_init(&attr->attr);
		attr->attr.name = devm_kasprintf(dev, GFP_KERNEL, "channel%u", ch);
		if (!attr->attr.name)
			return -ENOMEM;
		attr->attr.mode = 0644;
		attr->show = bin_centers_show;
		attr->store = bin_centers_store;
		attrs[ch] = &attr->attr;
	}
	mctc->bin_centers_group.name = "bin_centers";
	mctc->bin_centers_group.attrs = attrs;
	return 0;
}

static int mctc_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	unsigned long flags;
	unsigned int irq;
	struct mctc *mctc;
	struct resource *res;
	u32 val, freq;
	bool pout;
	int ret;

	mctc = devm_kzalloc(dev, sizeof(*mctc), GFP_KERNEL);
	if (!mctc)
		return -ENOMEM;
	mctc->dev = dev;
	spin_lock_init(&mctc->lock);
	mctc->info = mctc_info;

	mctc->base = devm_platform_get_and_ioremap_resource(pdev, 0, &res);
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
	/* Falling edges, if the hardware has them. */
	if (val & MCTC_INFO_FALLING) {
		mctc->has_falling = true;
		mctc->info.supported_extts_flags |= PTP_FALLING_EDGE;
	}
	mctc->internal = mctc_read(mctc, MCTC_INTERNAL) & GENMASK(mctc->nch - 1, 0);

	freq = mctc_read(mctc, MCTC_FREQ);
	if (!freq)
		return dev_err_probe(dev, -ENODEV, "FREQ is 0\n");
	mctc->freq = freq;
	ret = mctc_bins_init(mctc, resource_size(res));
	if (ret)
		return ret;

	/*
	 * The periodic output, if there is one. An older design's, which was
	 * also a channel (and says which), has no interrupt of its own: it is
	 * turned off and not used.
	 */
	val = resource_size(res) > MCTC_PEROUT_W_HI ?
	      mctc_read(mctc, MCTC_PEROUT) : 0;
	pout = (val & MCTC_PEROUT_PRESENT) && !(val & MCTC_PEROUT_ZERO);
	if (pout && !FIELD_GET(MCTC_PEROUT_CHAN, val)) {
		mctc->has_pout = true;
		mctc->info.n_per_out = 1;
		mctc->info.supported_perout_flags = PTP_PEROUT_DUTY_CYCLE |
						    PTP_PEROUT_PHASE;
	}

	/* No interrupt, no channels and no output while the counter clock may switch. */
	mctc_write(mctc, MCTC_CTRL, 0);
	mctc_write_edges(mctc);
	if (pout)
		mctc_write(mctc, MCTC_PEROUT, 0);
	if ((val & MCTC_PEROUT_PRESENT) && !mctc->has_pout)
		dev_warn(dev, "PEROUT %#x: periodic output not used%s\n", val,
			 pout ? " (an older design's, without its own interrupt)" : "");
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

	/* One burst per channel before anyone can enable timestamping. */
	if (mctc->channels) {
		unsigned int ch;

		for (ch = 0; ch < mctc->nch; ch++) {
			ret = mctc_calibrate_bins(mctc, ch, true);
			if (mctc->bad)
				return -EIO;
			if (ret)
				dev_warn(dev, "channel %u bin calibration failed (%d), using equal bins\n",
					 ch, ret);
		}
	}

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
	spin_lock_irqsave(&mctc->lock, flags);
	mctc->ready = true;
	spin_unlock_irqrestore(&mctc->lock, flags);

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
		 mctc->fifo_depth, freq);
	if (mctc->has_pout)
		dev_info(dev, "one periodic output\n");
	platform_set_drvdata(pdev, mctc);
	if (mctc->channels)
		return devm_device_add_group(dev, &mctc->bin_centers_group);

	return 0;
}

/* Nothing may come out of the output, or interrupt, after this (kexec). */
static void mctc_shutdown(struct platform_device *pdev)
{
	struct mctc *mctc = platform_get_drvdata(pdev);

	if (!mctc)
		return;
	cancel_delayed_work_sync(&mctc->check);
	mctc_irq_disable(mctc);
	mctc_disable_channels(mctc);
}

static const struct of_device_id mctc_of_match[] = {
	{ .compatible = "jclark,mctc" },
	{ }
};
MODULE_DEVICE_TABLE(of, mctc_of_match);

static struct platform_driver mctc_driver = {
	.probe = mctc_probe,
	.shutdown = mctc_shutdown,
	.driver = {
		.name = "ptp-jclark-mctc",
		.of_match_table = mctc_of_match,
	},
};
module_platform_driver(mctc_driver);

MODULE_DESCRIPTION("PTP clock for the multi-channel timestamping clock (MCTC)");
MODULE_LICENSE("GPL");
