// SPDX-License-Identifier: GPL-2.0-only
/* Agilex 5 timestamp hub on an otherwise unused Ethernet MAC. */
#include <linux/bitfield.h>
#include <linux/cleanup.h>
#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/reset.h>
#include <linux/timekeeping.h>
#include <clocksource/arm_arch_timer.h>
#include <linux/slab.h>

#include "mctc_capture.h"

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

struct mctc_hub {
	struct mctc_capture op;
	struct device *dev;
	void __iomem *base;
	u32 mdio_cr;
	struct mutex lock;	/* one trigger and its readout at a time */
};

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

/* Agilex 5 HPS TRM 5.1.7.15, steps 5 and 6. Read the low word last. */
static int mctc_hub_read64(struct mctc_hub *hub, unsigned int first, u64 *val)
{
	int i, ret;

	*val = 0;
	for (i = 3; i >= 0; i--) {
		ret = mctc_hub_mdio_read(hub, first + i);
		if (ret < 0)
			return ret;
		*val |= (u64)ret << (16 * i);
	}

	return 0;
}

/*
 * A previous snapshot predates the bracket. If a new snapshot becomes
 * visible part way through the reads, the low 16 bits are already new.
 * Only one value in a bracket shorter than 2^16 ticks can have those bits.
 */
static int mctc_hub_validate(u64 before, u64 value, u64 after)
{
	if (value < before || value > after)
		return -EIO;
	if (after - before >= BIT(16))
		return -EAGAIN;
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

/* Trigger the hub and read its captures. */
static int mctc_hub_capture(struct mctc_capture *op, struct mctc *mctc,
			    struct mctc_pair *pair)
{
	struct mctc_hub *hub = container_of(op, struct mctc_hub, op);
	u64 sys0, sys1, sys_cap, mctc0, mctc1, mctc_cap;
	int ret;

	guard(mutex)(&hub->lock);

	mctc_hub_gpo0(hub, false);

	if (mctc_read_tick(mctc, &mctc0))
		return -EIO;
	sys0 = arch_timer_read_counter();

	/*
	 * GPO0 triggers both counters. AUXTSTRIG reports the MAC's own
	 * snapshot FIFO, unused here. Allow time for sampling in the two
	 * clock domains. MDIO publication can lag behind sampling.
	 */
	mctc_hub_gpo0(hub, true);
	udelay(1);

	sys1 = arch_timer_read_counter();
	if (mctc_read_tick(mctc, &mctc1)) {
		mctc_hub_gpo0(hub, false);
		return -EIO;
	}

	ret = mctc_hub_read64(hub, SMTG_SYS_COUNTER, &sys_cap);
	if (!ret)
		ret = mctc_hub_read64(hub, SMTG_FABRIC_COUNTER, &mctc_cap);

	mctc_hub_gpo0(hub, false);

	if (ret) {
		dev_err_ratelimited(hub->dev, "SMTG hub: MDIO read failed: %d\n",
				    ret);
		return ret;
	}

	ret = mctc_hub_validate(sys0, sys_cap, sys1);
	if (!ret)
		ret = mctc_hub_validate(mctc0, mctc_cap, mctc1);
	if (ret == -EIO)
		dev_err_ratelimited(hub->dev,
				    "SMTG hub: capture outside its bracket: system counter %llu not in [%llu, %llu] or MCTC %llu not in [%llu, %llu]\n",
				    sys_cap, sys0, sys1, mctc_cap, mctc0, mctc1);
	if (ret)
		return ret;

	pair->tick = mctc_cap;
	pair->system = (struct system_counterval_t) {
		.cycles = sys_cap,
		.cs_id = CSID_ARM_ARCH_COUNTER,
	};

	return 0;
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

int mctc_smtg_probe(struct device *dev, struct mctc_capture **op)
{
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
	if (resource_size(&res) < XGMAC_GPIO_STATUS + sizeof(u32))
		return dev_err_probe(dev, -EINVAL, "SMTG MAC %pOF: short register mapping\n",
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
	/* The boot loader may have left the MAC running. */
	ret = reset_control_assert(rst);
	if (ret) {
		reset_control_put(rst);
		return dev_err_probe(dev, ret,
				     "SMTG MAC %pOF: reset assertion failed\n", np);
	}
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

	hub->dev = dev;
	hub->op.read = mctc_hub_capture;
	*op = &hub->op;
	dev_info(dev, "SMTG hub of %pOF: cross timestamps\n", np);

	return 0;
}
