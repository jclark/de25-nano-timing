// SPDX-License-Identifier: GPL-2.0-only
/* Platform attachment for the multi-channel timestamping clock. */
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>

#include "mctc_smtg.h"

static int clock = -1;
module_param(clock, int, 0444);
MODULE_PARM_DESC(clock,
	"Reference of the counter's clock, chosen at probe: -1 (default) the first oscillator input present, else 0; 0 the board's own oscillator; 1-4 a 10 MHz input (if it cannot be used: 0)");

static unsigned int ref_rate = 1;
module_param(ref_rate, uint, 0444);
MODULE_PARM_DESC(ref_rate,
	"Timestamps per second on a 10 MHz input's channel (it timestamps every Nth edge): 1 to 1000, dividing the input's frequency exactly; default 1");

static int mctc_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	const struct mctc_options options = {
		.owner = THIS_MODULE,
		.clock = clock,
		.ref_rate = ref_rate,
	};
	struct mctc_capture *capture = NULL;
	struct resource *res;
	void __iomem *base;
	int ret, irq;

	base = devm_platform_get_and_ioremap_resource(pdev, 0, &res);
	if (IS_ERR(base))
		return PTR_ERR(base);
	ret = mctc_setup(dev, base, resource_size(res), &options);
	if (ret)
		return ret;

	ret = mctc_smtg_probe(dev, &capture);
	if (ret)
		return ret;
	irq = platform_get_irq(pdev, 0);
	if (irq < 0)
		return irq;

	return mctc_register(dev, irq, capture, NULL);
}

static void mctc_platform_shutdown(struct platform_device *pdev)
{
	mctc_shutdown(&pdev->dev);
}

static const struct of_device_id mctc_of_match[] = {
	{ .compatible = "jclark,mctc" },
	{ }
};
MODULE_DEVICE_TABLE(of, mctc_of_match);

static struct platform_driver mctc_driver = {
	.probe = mctc_probe,
	.shutdown = mctc_platform_shutdown,
	.driver = {
		.name = "ptp-jclark-mctc",
		.of_match_table = mctc_of_match,
	},
};
module_platform_driver(mctc_driver);

MODULE_DESCRIPTION("Platform driver for the multi-channel timestamping clock (MCTC)");
MODULE_LICENSE("GPL");
