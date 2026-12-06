// SPDX-License-Identifier: GPL-2.0-only
/*
 * PTP hardware clock for the time interval counter (TIC) in the FPGA fabric
 * of the Terasic DE25-Nano (Altera Agilex 5).
 *
 * The TIC is a free-running 64-bit counter, whose rate the FREQ register gives,
 * and a number of input channels. A rising edge on an enabled channel puts the
 * counter value and the channel number into a FIFO, and a level interrupt is
 * high while the FIFO holds an event. Each channel is an external timestamp
 * (extts) channel of the clock. There is no network interface.
 *
 * The time of the clock is kept in software as an anchor (a counter value and
 * the time at that value) and a rate, so settime, adjtime and adjfine never
 * change the counter itself. The conversion uses a 128-bit product, so it does
 * not overflow however long ago the anchor was set, and nothing has to read
 * the counter periodically.
 *
 * The counter's clock comes from a PLL whose reference the hardware can switch
 * (NREF in INFO): reference 0, the board's own oscillator, or a 10 MHz input
 * (a timing board's TCXO or SMA input). The driver chooses it once, at probe,
 * before the clock is registered (module parameter "clock"); the rate is the
 * same whatever the reference. Each 10 MHz input is also a channel with a
 * divider, which timestamps every Nth edge (module parameter "ref_rate").
 *
 * If the counter's clock fails after that (its PLL loses its lock, or a
 * counter snapshot does not come back: the hardware then gives up and reads
 * all ones), the clock is marked bad: its channels are disabled, its time
 * functions return -EIO and its events are dropped, until the driver is loaded
 * again. STATUS records both failures until the next switch or CLEAR, and is
 * checked on every use of the counter. A check once a second also catches a
 * failure while the clock is idle, and reports a lost lock of the PLL that
 * makes the Ethernet MACs' PTP clock.
 *
 * Cross timestamps (PTP_SYS_OFFSET_PRECISE) come from the SMTG hub of an HPS
 * Ethernet MAC (Synopsys XGMAC) that is otherwise unused. The fabric feeds the
 * TIC counter into the hubs' fabric counter input, and one trigger (the MAC's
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

/* TIC registers. Every access is one 32-bit read or write. */
#define TIC_ID			0x00
#define TIC_INFO		0x04
#define TIC_FREQ		0x08
#define TIC_STATUS		0x0c
#define TIC_CTRL		0x10
#define TIC_CLEAR		0x14
#define TIC_ENABLE		0x18
#define TIC_INTERNAL		0x1c
#define TIC_NOW_LO		0x20	/* reading takes a snapshot */
#define TIC_NOW_HI		0x24
#define TIC_EVT			0x28	/* reading pops an event */
#define TIC_EVT_LO		0x2c
#define TIC_EVT_HI		0x30
#define TIC_CLKSEL		0x34
#define TIC_REFOK		0x38
#define TIC_MACCLK		0x3c
#define TIC_MISSED(k)		(0x40 + 4 * (k))
#define TIC_REFINFO		0x60
#define TIC_REFFREQ		0x64
#define TIC_DIVMASK		0x68
#define TIC_DIV(n)		(0x80 + 4 * (n))

#define TIC_ID_MAGIC		0x54494300	/* "TIC\0" */
#define TIC_INFO_NCH		GENMASK(7, 0)
#define TIC_INFO_FIFO_LOG2	GENMASK(15, 8)
#define TIC_INFO_NREF		GENMASK(19, 16)
#define TIC_STATUS_LOCKED	BIT(0)
#define TIC_STATUS_SWITCHING	BIT(1)
#define TIC_STATUS_SWITCH_FAIL	BIT(2)
#define TIC_STATUS_LOCK_LOST	BIT(3)
#define TIC_STATUS_CLKCUR	GENMASK(6, 4)
#define TIC_STATUS_NOW_FAILED	BIT(7)
#define TIC_STATUS_MEASURED	BIT(16)
#define TIC_MACCLK_SRC		GENMASK(2, 0)
#define TIC_MACCLK_CHOSEN	BIT(8)
#define TIC_MACCLK_LOCKED	BIT(9)
#define TIC_MACCLK_LOST		BIT(10)
#define TIC_MACCLK_DEAD		BIT(11)
#define TIC_REFINFO_CHAN	GENMASK(4, 0)
#define TIC_REFINFO_KIND	GENMASK(7, 6)
#define TIC_REF_EXTERNAL	1
#define TIC_REF_OSCILLATOR	2
#define TIC_MAX_REFS		4	/* REFINFO has a byte for each */
#define TIC_MAX_REF_RATE	1000	/* events a second on a reference channel */
#define TIC_DIV_MAX		GENMASK(23, 0)
#define TIC_NOW_NONE		U64_MAX	/* NOW_LO/HI when the snapshot failed */
#define TIC_CTRL_IRQ_EN		BIT(0)
#define TIC_CLEAR_ALL		BIT(0)
#define TIC_EVT_VALID		BIT(31)
#define TIC_EVT_CHAN		GENMASK(7, 0)

#define TIC_MAX_CHANNELS	32

/*
 * The counter counts quarter periods of a 400 MHz clock (FREQ reads
 * 1600000000). An event's timestamp is 16 to 17 counts after the edge reached
 * the channel's samplers: the last sampling instant before the edge, plus 17.
 * Take the 17 off.
 */
#define TIC_EVT_DELAY		17

/*
 * Nanoseconds = counts * mult >> TIC_SHIFT. At 1.6 GHz, mult is 0.625 << 32,
 * and one step of mult is 0.37 ppb.
 */
#define TIC_SHIFT		32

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
#define SMTG_FABRIC_COUNTER	0x10	/* fabric (TIC) counter, 0x10-0x13 */

static int clock = -1;
module_param(clock, int, 0444);
MODULE_PARM_DESC(clock,
	"Reference of the counter's clock, chosen at probe: -1 (default) the first timing board oscillator (TCXO) present, else 0; 0 the board's own oscillator; 1-4 a 10 MHz input (if it cannot be used: 0)");

static unsigned int ref_rate = 1;
module_param(ref_rate, uint, 0444);
MODULE_PARM_DESC(ref_rate,
	"Timestamps per second on a 10 MHz input's channel (it timestamps every Nth edge): 1 to 1000, dividing the input's frequency exactly; default 1");

struct tic_hub {
	void __iomem *base;
	u32 mdio_cr;
	struct mutex lock;	/* one trigger and its readout at a time */
};

struct tic {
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
	u8 missed[TIC_MAX_CHANNELS];
	bool bad;		/* the counter's clock has failed */
	bool mac_lost_seen;
	bool mac_dead_seen;

	struct delayed_work check;	/* the PLLs' locks, once a second */
	struct tic_hub *hub;
};

static u32 tic_read(struct tic *tic, unsigned int off)
{
	return readl(tic->base + off);
}

/* The bridge posts writes: read back so that the write has landed. */
static void tic_write(struct tic *tic, unsigned int off, u32 val)
{
	writel(val, tic->base + off);
	readl(tic->base + off);
}

/*
 * Called with tic->lock held. The counter's time is lost for good: stop the
 * channels, so that they no longer interrupt, and refuse time from now on.
 */
static void tic_mark_bad(struct tic *tic, const char *why)
{
	if (tic->bad)
		return;
	dev_err(tic->dev, "counter clock failed (%s): time unavailable until the driver is loaded again\n",
		why);
	tic->bad = true;
	tic->enabled = 0;
	tic_write(tic, TIC_ENABLE, 0);
}

/*
 * Called with tic->lock held. Has the counter's clock failed? STATUS keeps a
 * lost lock until the next switch, and a failed snapshot until CLEAR, so this
 * sees a failure however brief, whenever it happened since probe.
 */
static bool tic_failed(struct tic *tic)
{
	u32 st;

	if (tic->bad)
		return true;
	st = tic_read(tic, TIC_STATUS);
	if (!(st & TIC_STATUS_LOCKED) ||
	    (tic->nref && (st & TIC_STATUS_LOCK_LOST)))
		tic_mark_bad(tic, "the counter PLL lost its lock");
	else if (st & TIC_STATUS_NOW_FAILED)
		tic_mark_bad(tic, "no counter snapshot");
	return tic->bad;
}

/*
 * Called with tic->lock held. Returns TIC_NOW_NONE if the counter's clock has
 * failed, now or before (the hardware returns all ones when it gives up on a
 * snapshot). STATUS is read after the snapshot, so that a failure before it
 * is seen.
 */
static u64 tic_now(struct tic *tic, struct ptp_system_timestamp *sts)
{
	u32 lo, hi;
	u64 now;

	if (tic->bad)
		return TIC_NOW_NONE;

	ptp_read_system_prets(sts);
	lo = tic_read(tic, TIC_NOW_LO);
	ptp_read_system_postts(sts);
	hi = tic_read(tic, TIC_NOW_HI);

	now = (u64)hi << 32 | lo;
	if (now == TIC_NOW_NONE)
		tic_mark_bad(tic, "no counter snapshot");
	if (tic_failed(tic))
		return TIC_NOW_NONE;
	return now;
}

/* Called with tic->lock held. The counter does not wrap (365 years). */
static u64 tic_cyc2ns(struct tic *tic, u64 cyc)
{
	if (cyc >= tic->anchor_cyc)
		return tic->anchor_ns + mul_u64_u64_shr(cyc - tic->anchor_cyc,
							tic->mult, TIC_SHIFT);

	return tic->anchor_ns - mul_u64_u64_shr(tic->anchor_cyc - cyc,
						tic->mult, TIC_SHIFT);
}

static int tic_adjfine(struct ptp_clock_info *info, long scaled_ppm)
{
	struct tic *tic = container_of(info, struct tic, info);
	unsigned long flags;
	u64 now;

	/* Move the anchor to now, so that the new rate applies from now. */
	spin_lock_irqsave(&tic->lock, flags);
	now = tic_now(tic, NULL);
	if (now == TIC_NOW_NONE) {
		spin_unlock_irqrestore(&tic->lock, flags);
		return -EIO;
	}
	tic->anchor_ns = tic_cyc2ns(tic, now);
	tic->anchor_cyc = now;
	tic->mult = adjust_by_scaled_ppm(tic->base_mult, scaled_ppm);
	spin_unlock_irqrestore(&tic->lock, flags);

	return 0;
}

static int tic_adjtime(struct ptp_clock_info *info, s64 delta)
{
	struct tic *tic = container_of(info, struct tic, info);
	unsigned long flags;

	spin_lock_irqsave(&tic->lock, flags);
	if (tic_failed(tic)) {
		spin_unlock_irqrestore(&tic->lock, flags);
		return -EIO;
	}
	tic->anchor_ns += delta;
	spin_unlock_irqrestore(&tic->lock, flags);

	return 0;
}

static int tic_gettimex64(struct ptp_clock_info *info, struct timespec64 *ts,
			  struct ptp_system_timestamp *sts)
{
	struct tic *tic = container_of(info, struct tic, info);
	unsigned long flags;
	u64 now, ns;

	spin_lock_irqsave(&tic->lock, flags);
	now = tic_now(tic, sts);
	if (now == TIC_NOW_NONE) {
		spin_unlock_irqrestore(&tic->lock, flags);
		return -EIO;
	}
	ns = tic_cyc2ns(tic, now);
	spin_unlock_irqrestore(&tic->lock, flags);

	*ts = ns_to_timespec64(ns);

	return 0;
}

static int tic_settime64(struct ptp_clock_info *info,
			 const struct timespec64 *ts)
{
	struct tic *tic = container_of(info, struct tic, info);
	unsigned long flags;
	u64 now;

	spin_lock_irqsave(&tic->lock, flags);
	now = tic_now(tic, NULL);
	if (now == TIC_NOW_NONE) {
		spin_unlock_irqrestore(&tic->lock, flags);
		return -EIO;
	}
	tic->anchor_cyc = now;
	tic->anchor_ns = timespec64_to_ns(ts);
	spin_unlock_irqrestore(&tic->lock, flags);

	return 0;
}

static int tic_enable(struct ptp_clock_info *info,
		      struct ptp_clock_request *rq, int on)
{
	struct tic *tic = container_of(info, struct tic, info);
	unsigned int ch;
	unsigned long flags;
	u32 missed;

	if (rq->type != PTP_CLK_REQ_EXTTS)
		return -EOPNOTSUPP;

	/* The core has checked the index and the flags. */
	ch = rq->extts.index;

	spin_lock_irqsave(&tic->lock, flags);
	if (on && tic_failed(tic)) {
		spin_unlock_irqrestore(&tic->lock, flags);
		return -EIO;
	}
	if (on) {
		/* Count only the edges missed from now on. */
		missed = tic_read(tic, TIC_MISSED(ch / 4));
		tic->missed[ch] = missed >> (8 * (ch % 4));
		tic->enabled |= BIT(ch);
	} else {
		tic->enabled &= ~BIT(ch);
	}
	tic_write(tic, TIC_ENABLE, tic->enabled);
	spin_unlock_irqrestore(&tic->lock, flags);

	return 0;
}

/* Called with tic->lock held. */
static void tic_check_missed(struct tic *tic)
{
	unsigned int k, i, ch;
	u32 val;
	u8 n;

	for (k = 0; k < DIV_ROUND_UP(tic->nch, 4); k++) {
		if (!(tic->enabled & (0xfu << (4 * k))))
			continue;
		val = tic_read(tic, TIC_MISSED(k));
		for (i = 0; i < 4; i++) {
			ch = 4 * k + i;
			if (!(tic->enabled & BIT(ch)))
				continue;
			/* The counts wrap at 256. */
			n = (u8)(val >> (8 * i)) - tic->missed[ch];
			if (!n)
				continue;
			tic->missed[ch] += n;
			dev_warn_ratelimited(tic->dev,
					     "channel %u: %u edges missed\n",
					     ch, n);
		}
	}
}

static irqreturn_t tic_irq(int irq, void *data)
{
	struct ptp_clock_event event = { .type = PTP_CLOCK_EXTTS };
	struct tic *tic = data;
	irqreturn_t ret = IRQ_NONE;
	unsigned int i, ch;
	u32 evt, lo, hi;
	u64 cyc;

	spin_lock(&tic->lock);

	/* Once per drain: on a failed clock the events are taken and dropped. */
	tic_failed(tic);

	/*
	 * The line is high while the FIFO holds an event, and goes low once
	 * EVT has been read with the FIFO empty. Bound the loop in case the
	 * bus returns nonsense.
	 */
	for (i = 0; i < 2 * tic->fifo_depth; i++) {
		evt = tic_read(tic, TIC_EVT);
		if (!(evt & TIC_EVT_VALID))
			break;
		ret = IRQ_HANDLED;
		lo = tic_read(tic, TIC_EVT_LO);
		hi = tic_read(tic, TIC_EVT_HI);

		ch = FIELD_GET(TIC_EVT_CHAN, evt);
		/* An event from a channel just disabled, or on a failed clock. */
		if (ch >= tic->nch || !(tic->enabled & BIT(ch)) || tic->bad)
			continue;

		cyc = ((u64)hi << 32 | lo) - TIC_EVT_DELAY;
		event.index = ch;
		event.timestamp = tic_cyc2ns(tic, cyc);
		ptp_clock_event(tic->ptp, &event);
	}

	if (ret == IRQ_HANDLED)
		tic_check_missed(tic);

	spin_unlock(&tic->lock);

	return ret;
}

/* SMTG hub */

static int tic_hub_mdio_wait(struct tic_hub *hub)
{
	u32 val;

	return readl_poll_timeout(hub->base + XGMAC_MDIO_DATA, val,
				  !(val & XGMAC_MDIO_DATA_BUSY), 5, 10000);
}

static int tic_hub_mdio_read(struct tic_hub *hub, unsigned int reg)
{
	int ret;

	ret = tic_hub_mdio_wait(hub);
	if (ret)
		return ret;

	writel(FIELD_PREP(XGMAC_MDIO_ADDR_PA, SMTG_PORT) |
	       FIELD_PREP(XGMAC_MDIO_ADDR_REG, reg),
	       hub->base + XGMAC_MDIO_ADDR);
	writel(FIELD_PREP(XGMAC_MDIO_DATA_CR, hub->mdio_cr) |
	       FIELD_PREP(XGMAC_MDIO_DATA_CMD, XGMAC_MDIO_CMD_READ) |
	       XGMAC_MDIO_DATA_BUSY,
	       hub->base + XGMAC_MDIO_DATA);

	ret = tic_hub_mdio_wait(hub);
	if (ret)
		return ret;

	return FIELD_GET(XGMAC_MDIO_DATA_DATA,
			 readl(hub->base + XGMAC_MDIO_DATA));
}

/* Read a 64-bit capture: four 16-bit registers, lowest bits first. */
static int tic_hub_read64(struct tic_hub *hub, unsigned int first, u64 *val)
{
	int i, ret;

	*val = 0;
	for (i = 0; i < 4; i++) {
		ret = tic_hub_mdio_read(hub, first + i);
		if (ret < 0)
			return ret;
		*val |= (u64)ret << (16 * i);
	}

	return 0;
}

static void tic_hub_gpo0(struct tic_hub *hub, bool high)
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

struct tic_xtstamp {
	ktime_t device;
	struct system_counterval_t system;
};

/* Trigger the hub and read its captures. */
static int tic_hub_capture(struct tic *tic, struct tic_xtstamp *xt)
{
	struct tic_hub *hub = tic->hub;
	u64 sys0, sys1, sys_cap, tic0, tic1, tic_cap;
	unsigned long flags;
	int ret;

	guard(mutex)(&hub->lock);

	tic_hub_gpo0(hub, false);

	spin_lock_irqsave(&tic->lock, flags);
	tic0 = tic_now(tic, NULL);
	spin_unlock_irqrestore(&tic->lock, flags);
	if (tic0 == TIC_NOW_NONE)
		return -EIO;
	sys0 = arch_timer_read_counter();

	/* The rising edge of GPO0 triggers the capture. */
	tic_hub_gpo0(hub, true);
	udelay(1);

	sys1 = arch_timer_read_counter();
	spin_lock_irqsave(&tic->lock, flags);
	tic1 = tic_now(tic, NULL);
	spin_unlock_irqrestore(&tic->lock, flags);
	if (tic1 == TIC_NOW_NONE) {
		tic_hub_gpo0(hub, false);
		return -EIO;
	}

	ret = tic_hub_read64(hub, SMTG_SYS_COUNTER, &sys_cap);
	if (!ret)
		ret = tic_hub_read64(hub, SMTG_FABRIC_COUNTER, &tic_cap);

	tic_hub_gpo0(hub, false);

	if (ret) {
		dev_err_ratelimited(tic->dev, "SMTG hub: MDIO read failed: %d\n",
				    ret);
		return ret;
	}

	/*
	 * Each capture must lie between readings of its own counter taken
	 * before and after the trigger; otherwise the hub did not capture on
	 * this trigger.
	 */
	if (sys_cap < sys0 || sys_cap > sys1 ||
	    tic_cap < tic0 || tic_cap > tic1) {
		dev_err_ratelimited(tic->dev,
				    "SMTG hub: capture outside its bracket: system counter %llu not in [%llu, %llu] or TIC %llu not in [%llu, %llu]\n",
				    sys_cap, sys0, sys1, tic_cap, tic0, tic1);
		return -EIO;
	}

	/* The counter's clock may have failed since tic1. */
	spin_lock_irqsave(&tic->lock, flags);
	if (tic_failed(tic)) {
		spin_unlock_irqrestore(&tic->lock, flags);
		return -EIO;
	}
	xt->device = ns_to_ktime(tic_cyc2ns(tic, tic_cap));
	spin_unlock_irqrestore(&tic->lock, flags);

	xt->system = (struct system_counterval_t) {
		.cycles = sys_cap,
		.cs_id = CSID_ARM_ARCH_COUNTER,
	};

	return 0;
}

static int tic_xtstamp_get_time(ktime_t *device,
				struct system_counterval_t *system, void *ctx)
{
	struct tic_xtstamp *xt = ctx;

	*device = xt->device;
	*system = xt->system;

	return 0;
}

static int tic_getcrosststamp(struct ptp_clock_info *info,
			      struct system_device_crosststamp *cts)
{
	struct tic *tic = container_of(info, struct tic, info);
	struct system_time_snapshot snap;
	struct tic_xtstamp xt;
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

	ret = tic_hub_capture(tic, &xt);
	if (ret)
		return ret;

	return get_device_system_crosststamp(tic_xtstamp_get_time, &xt, &snap,
					     cts);
}

static void tic_hub_clk_put(void *data)
{
	struct clk *clk = data;

	clk_disable_unprepare(clk);
	clk_put(clk);
}

/* Take one of the MAC's clocks, so that clk_disable_unused leaves it on. */
static int tic_hub_clk_get(struct device *dev, struct device_node *np,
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

	return devm_add_action_or_reset(dev, tic_hub_clk_put, clk);
}

static void tic_hub_reset_put(void *data)
{
	struct reset_control *rst = data;

	reset_control_assert(rst);
	reset_control_put(rst);
}

static int tic_hub_probe(struct tic *tic)
{
	struct device *dev = tic->dev;
	struct device_node *np __free(device_node) =
		of_parse_phandle(dev->of_node, "jclark,smtg-mac", 0);
	struct reset_control *rst;
	struct tic_hub *hub;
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
	ret = tic_hub_clk_get(dev, np, "stmmaceth");
	if (ret)
		return ret;
	ret = tic_hub_clk_get(dev, np, "ptp_ref");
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
	ret = devm_add_action_or_reset(dev, tic_hub_reset_put, rst);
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

	tic->hub = hub;
	tic->info.getcrosststamp = tic_getcrosststamp;
	dev_info(dev, "SMTG hub of %pOF: cross timestamps\n", np);

	return 0;
}

static const struct ptp_clock_info tic_info = {
	.owner			= THIS_MODULE,
	.name			= "DE25-Nano TIC",
	.max_adj		= 1000000,
	.supported_extts_flags	= PTP_RISING_EDGE | PTP_STRICT_FLAGS,
	.adjfine		= tic_adjfine,
	.adjtime		= tic_adjtime,
	.gettimex64		= tic_gettimex64,
	.settime64		= tic_settime64,
	.enable			= tic_enable,
};

static void tic_disable_channels(struct tic *tic)
{
	unsigned long flags;

	spin_lock_irqsave(&tic->lock, flags);
	tic->enabled = 0;
	tic_write(tic, TIC_ENABLE, 0);
	spin_unlock_irqrestore(&tic->lock, flags);
}

static void tic_ptp_unregister(void *data)
{
	struct tic *tic = data;

	ptp_clock_unregister(tic->ptp);
	/*
	 * Until ptp_clock_unregister() has removed the character device, an
	 * ioctl could still enable a channel, so disable them all after it.
	 */
	tic_disable_channels(tic);
}

static void tic_irq_disable(void *data)
{
	struct tic *tic = data;

	tic_write(tic, TIC_CTRL, 0);
}

static const char *tic_ref_kind(u32 refinfo, unsigned int k)
{
	if (!k)
		return "board oscillator";
	if (k > TIC_MAX_REFS)
		return "input";
	switch (FIELD_GET(TIC_REFINFO_KIND, refinfo >> (8 * (k - 1)))) {
	case TIC_REF_OSCILLATOR:
		return "timing board oscillator";
	case TIC_REF_EXTERNAL:
		return "external input";
	default:
		return "input";
	}
}

/*
 * Ask for a switch of the counter clock and wait for it to end, leaving STATUS
 * in *st. SWITCHING is set as the write lands, so the poll cannot end early.
 */
static int tic_switch(struct tic *tic, unsigned int ref, u32 *st)
{
	int ret;

	tic_write(tic, TIC_CLKSEL, ref);
	/* Two attempts at most, each given up within about 11 ms. */
	ret = readl_poll_timeout(tic->base + TIC_STATUS, *st,
				 !(*st & TIC_STATUS_SWITCHING), 1000, 200000);
	if (ret)
		dev_err(tic->dev, "counter clock switch to reference %u did not end\n",
			ref);
	return ret;
}

/* Can the reference channels' dividers give rate timestamps a second? */
static bool tic_rate_ok(u32 refhz, unsigned int rate)
{
	return rate && rate <= TIC_MAX_REF_RATE && refhz && !(refhz % rate) &&
	       refhz / rate - 1 <= TIC_DIV_MAX;
}

/*
 * Choose the counter's reference (before the counter is used: a switch stops
 * the counter clock and leaves the counter meaningless) and set the dividers
 * of the reference channels. If the reference asked for cannot be used, the
 * counter goes on reference 0, the board's own oscillator.
 */
static int tic_clock_setup(struct tic *tic, unsigned int nref)
{
	struct device *dev = tic->dev;
	u32 ok, refinfo, divmask, refhz, st, mac;
	unsigned int k, cur, rate, want = 0;
	int ret;

	nref = min_t(unsigned int, nref, TIC_MAX_REFS);

	/* The references are measured over two counts (about 21 ms) after the
	 * FPGA starts, and a switch left from before may still be under way.
	 */
	ret = readl_poll_timeout(tic->base + TIC_STATUS, st,
				 (st & TIC_STATUS_MEASURED) &&
				 !(st & TIC_STATUS_SWITCHING), 1000, 300000);
	if (ret)
		return dev_err_probe(dev, ret,
				     "clock controller not ready (STATUS %#x)\n", st);

	ok = tic_read(tic, TIC_REFOK) & GENMASK(nref - 1, 0);
	refinfo = tic_read(tic, TIC_REFINFO);
	if (clock == -1) {
		for (k = 1; k <= nref; k++)
			if ((ok & BIT(k - 1)) &&
			    FIELD_GET(TIC_REFINFO_KIND, refinfo >> (8 * (k - 1))) ==
				    TIC_REF_OSCILLATOR) {
				want = k;
				break;
			}
	} else if (clock < -1 || clock > (int)nref) {
		dev_warn(dev, "clock=%d: no such reference, using 0\n", clock);
	} else if (clock > 0 && !(ok & BIT(clock - 1))) {
		dev_warn(dev, "clock=%d: reference %d (%s) not present, using 0\n",
			 clock, clock, tic_ref_kind(refinfo, clock));
	} else {
		want = clock;
	}

	/* Switch unless already on it and locked. */
	if (FIELD_GET(TIC_STATUS_CLKCUR, st) != want ||
	    !(st & TIC_STATUS_LOCKED) || (st & TIC_STATUS_LOCK_LOST)) {
		ret = tic_switch(tic, want, &st);
		if (ret)
			return ret;
		if ((st & TIC_STATUS_SWITCH_FAIL) && want) {
			dev_warn(dev, "reference %u (%s) did not lock, using 0\n",
				 want, tic_ref_kind(refinfo, want));
			/*
			 * Even if the counter is still on 0: a switch to it
			 * qualifies its lock afresh and clears LOCK_LOST.
			 */
			want = 0;
			ret = tic_switch(tic, 0, &st);
			if (ret)
				return ret;
		}
		if (st & TIC_STATUS_SWITCH_FAIL)
			return dev_err_probe(dev, -EIO,
					     "counter PLL did not lock on the board oscillator (STATUS %#x)\n",
					     st);
	}
	cur = FIELD_GET(TIC_STATUS_CLKCUR, st);
	if (cur != want)
		return dev_err_probe(dev, -EIO,
				     "counter clock on reference %u, not %u\n",
				     cur, want);

	divmask = tic_read(tic, TIC_DIVMASK);
	refhz = tic_read(tic, TIC_REFFREQ);
	rate = ref_rate;
	if (!tic_rate_ok(refhz, rate)) {
		dev_warn(dev, "ref_rate=%u: not 1 to %u dividing %u Hz; using 1\n",
			 rate, TIC_MAX_REF_RATE, refhz);
		rate = 1;
	}
	if (!tic_rate_ok(refhz, rate)) {
		dev_warn(dev, "REFFREQ %u Hz: dividers left as they are\n", refhz);
	} else {
		for (k = 1; k <= nref; k++) {
			unsigned int ch = FIELD_GET(TIC_REFINFO_CHAN,
						    refinfo >> (8 * (k - 1)));

			if (ch < tic->nch && (divmask & BIT(ch)))
				tic_write(tic, TIC_DIV(ch), refhz / rate - 1);
		}
	}

	mac = tic_read(tic, TIC_MACCLK);
	dev_info(dev,
		 "counter clock on reference %u (%s); 10 MHz inputs present %#x; MAC PTP clock on reference %lu (%s)%s\n",
		 cur, tic_ref_kind(refinfo, cur), ok,
		 FIELD_GET(TIC_MACCLK_SRC, mac),
		 tic_ref_kind(refinfo, FIELD_GET(TIC_MACCLK_SRC, mac)),
		 (mac & TIC_MACCLK_DEAD) ? ", no reference locked" :
		 ((mac & TIC_MACCLK_CHOSEN) && (mac & TIC_MACCLK_LOCKED)) ?
			 "" : ", not locked");
	return 0;
}

/*
 * Once a second: has the counter's clock failed while nothing used it, and has
 * the PLL of the Ethernet MACs' PTP clock lost its lock or given up?
 */
static void tic_check_work(struct work_struct *work)
{
	struct tic *tic = container_of(to_delayed_work(work), struct tic, check);
	unsigned long flags;
	u32 mac;

	spin_lock_irqsave(&tic->lock, flags);
	tic_failed(tic);
	spin_unlock_irqrestore(&tic->lock, flags);

	/* MACCLK reads 0 without clock control. */
	mac = tic->nref ? tic_read(tic, TIC_MACCLK) : 0;
	if ((mac & TIC_MACCLK_LOST) && !tic->mac_lost_seen) {
		dev_warn(tic->dev, "the PLL of the Ethernet MACs' PTP clock (from the FPGA) lost its lock: a PHC on that clock is unreliable\n");
		tic->mac_lost_seen = true;
	}
	if ((mac & TIC_MACCLK_DEAD) && !tic->mac_dead_seen) {
		dev_warn(tic->dev, "the PLL of the Ethernet MACs' PTP clock (from the FPGA) locked on no reference\n");
		tic->mac_dead_seen = true;
	}
	schedule_delayed_work(&tic->check, HZ);
}

static void tic_check_stop(void *data)
{
	struct tic *tic = data;

	cancel_delayed_work_sync(&tic->check);
}

static int tic_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	unsigned long flags;
	unsigned int irq;
	struct tic *tic;
	u32 val, freq;
	int ret;

	tic = devm_kzalloc(dev, sizeof(*tic), GFP_KERNEL);
	if (!tic)
		return -ENOMEM;
	tic->dev = dev;
	spin_lock_init(&tic->lock);
	tic->info = tic_info;

	tic->base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(tic->base))
		return PTR_ERR(tic->base);

	val = tic_read(tic, TIC_ID);
	if (val != TIC_ID_MAGIC)
		return dev_err_probe(dev, -ENODEV, "ID %#010x, not a TIC\n",
				     val);

	val = tic_read(tic, TIC_INFO);
	tic->nch = FIELD_GET(TIC_INFO_NCH, val);
	if (!tic->nch || tic->nch > TIC_MAX_CHANNELS ||
	    FIELD_GET(TIC_INFO_FIFO_LOG2, val) > 12)
		return dev_err_probe(dev, -ENODEV, "INFO %#010x\n", val);
	tic->fifo_depth = 1U << FIELD_GET(TIC_INFO_FIFO_LOG2, val);
	tic->internal = tic_read(tic, TIC_INTERNAL) & GENMASK(tic->nch - 1, 0);

	freq = tic_read(tic, TIC_FREQ);
	if (!freq)
		return dev_err_probe(dev, -ENODEV, "FREQ is 0\n");

	/* No interrupt and no channels while the counter clock may switch. */
	tic_write(tic, TIC_CTRL, 0);
	tic_write(tic, TIC_ENABLE, 0);
	tic->nref = FIELD_GET(TIC_INFO_NREF, val);
	if (tic->nref) {
		ret = tic_clock_setup(tic, tic->nref);
		if (ret)
			return ret;
	}

	/* A lock lost since the last switch would make tic_failed() refuse. */
	ret = readl_poll_timeout(tic->base + TIC_STATUS, val,
				 (val & TIC_STATUS_LOCKED) &&
				 !(tic->nref && (val & TIC_STATUS_LOCK_LOST)),
				 1000, 100000);
	if (ret)
		return dev_err_probe(dev, ret, "counter PLL not locked (STATUS %#x)\n",
				     val);

	/* Nothing in the FIFO; NOW_FAILED cleared. */
	tic_write(tic, TIC_CLEAR, TIC_CLEAR_ALL);

	tic->base_mult = div_u64(((u64)NSEC_PER_SEC << TIC_SHIFT) + freq / 2,
				 freq);
	tic->mult = tic->base_mult;
	spin_lock_irqsave(&tic->lock, flags);
	tic->anchor_cyc = tic_now(tic, NULL);
	spin_unlock_irqrestore(&tic->lock, flags);
	if (tic->anchor_cyc == TIC_NOW_NONE)
		return dev_err_probe(dev, -EIO, "no counter snapshot\n");
	tic->anchor_ns = ktime_get_real_ns();

	ret = tic_hub_probe(tic);
	if (ret)
		return ret;

	ret = platform_get_irq(pdev, 0);
	if (ret < 0)
		return ret;
	irq = ret;

	tic->info.n_ext_ts = tic->nch;
	tic->ptp = ptp_clock_register(&tic->info, dev);
	if (IS_ERR(tic->ptp))
		return dev_err_probe(dev, PTR_ERR(tic->ptp),
				     "PTP clock register failed\n");
	if (!tic->ptp)
		return -ENODEV;
	ret = devm_add_action_or_reset(dev, tic_ptp_unregister, tic);
	if (ret)
		return ret;

	/*
	 * The handler uses tic->ptp. Requesting the interrupt after the clock
	 * is registered means that free_irq(), which waits for a running
	 * handler, comes before the clock is unregistered.
	 */
	ret = devm_request_irq(dev, irq, tic_irq, 0, dev_name(dev), tic);
	if (ret)
		return dev_err_probe(dev, ret, "request IRQ %u\n", irq);

	tic_write(tic, TIC_CTRL, TIC_CTRL_IRQ_EN);
	ret = devm_add_action_or_reset(dev, tic_irq_disable, tic);
	if (ret)
		return ret;

	/* Stopped before anything above is undone (devm runs in reverse). */
	INIT_DELAYED_WORK(&tic->check, tic_check_work);
	ret = devm_add_action_or_reset(dev, tic_check_stop, tic);
	if (ret)
		return ret;
	schedule_delayed_work(&tic->check, HZ);

	dev_info(dev,
		 "ptp%d: %u channels (internal %#x), FIFO %u, %u Hz\n",
		 ptp_clock_index(tic->ptp), tic->nch, tic->internal,
		 tic->fifo_depth, freq);

	return 0;
}

static const struct of_device_id tic_of_match[] = {
	{ .compatible = "jclark,de25-nano-tic" },
	{ }
};
MODULE_DEVICE_TABLE(of, tic_of_match);

static struct platform_driver tic_driver = {
	.probe = tic_probe,
	.driver = {
		.name = "ptp-de25-tic",
		.of_match_table = tic_of_match,
	},
};
module_platform_driver(tic_driver);

MODULE_DESCRIPTION("PTP clock for the DE25-Nano FPGA time interval counter");
MODULE_LICENSE("GPL");
