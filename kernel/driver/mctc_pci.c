// SPDX-License-Identifier: GPL-2.0-only
/* MCTC BAR0 and one MSI vector. This endpoint has no DMA engine. */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/sizes.h>

#include "mctc_core.h"

#define MCTC_VENDOR	0x22c2
#define MCTC_DEVICE	0x4d43
#define MCTC_MSI_ID	0x100
#define MCTC_MSI_REV	0x104
#define MCTC_MSI_ARM	0x108
#define MCTC_IMAGE	0x110

static char *pci_bdf;
module_param(pci_bdf, charp, 0444);
MODULE_PARM_DESC(pci_bdf, "Full PCI domain:bus:slot.function of the verified MCTC image");

static char *image_id;
module_param(image_id, charp, 0444);
MODULE_PARM_DESC(image_id, "32 lowercase hexadecimal digits from the checked image manifest");

struct mctc_pci {
	struct mctc_irq_control control;
	struct pci_dev *pdev;
	void __iomem *base;
	u16 command;
};

static void mctc_pci_enable(struct mctc_irq_control *ctl, bool enable)
{
	struct mctc_pci *card = container_of(ctl, struct mctc_pci, control);

	writel(enable, card->base + MCTC_MSI_ARM);
	/* Flush before unlock. A pending level may already have consumed the arm. */
	readl(card->base + MCTC_MSI_ARM);
}

static void mctc_pci_vectors(void *data)
{
	struct pci_dev *pdev = data;

	pci_clear_master(pdev);
	pci_free_irq_vectors(pdev);
}

static void mctc_pci_disable(void *data)
{
	struct mctc_pci *card = data;

	pci_disable_device(card->pdev);
	/* pci_disable_device can leave memory decoding enabled. */
	if (!pci_dev_is_disconnected(card->pdev))
		pci_write_config_word(card->pdev, PCI_COMMAND, card->command);
}

static int mctc_pci_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
	const struct mctc_options options = { .owner = THIS_MODULE, .clock = 0, .ref_rate = 1 };
	struct device *dev = &pdev->dev;
	struct mctc_pci *card;
	void __iomem *base;
	char running[33];
	u32 version, word, any = 0;
	unsigned int i;
	int ret, irq;

	/* Also check dynamic IDs and driver_override. */
	if (!pci_bdf || strcmp(pci_bdf, pci_name(pdev)) ||
	    pdev->vendor != MCTC_VENDOR || pdev->device != MCTC_DEVICE ||
	    (pci_resource_flags(pdev, 0) & (IORESOURCE_TYPE_BITS | IORESOURCE_PREFETCH |
					   IORESOURCE_UNSET | IORESOURCE_DISABLED)) != IORESOURCE_MEM ||
	    !pci_resource_start(pdev, 0) || pci_resource_len(pdev, 0) != SZ_1M)
		return -ENODEV;

	card = devm_kzalloc(dev, sizeof(*card), GFP_KERNEL);
	if (!card)
		return -ENOMEM;
	card->pdev = pdev;
	if (pci_read_config_word(pdev, PCI_COMMAND, &card->command) ||
	    (card->command & PCI_COMMAND_MASTER))
		return -EBUSY;
	ret = pci_enable_device_mem(pdev);
	if (ret)
		return ret;
	ret = devm_add_action_or_reset(dev, mctc_pci_disable, card);
	if (ret)
		return ret;
	base = pcim_iomap_region(pdev, 0, "ptp-jclark-mctc");
	if (IS_ERR(base))
		return PTR_ERR(base);

	/* Validate both pages before even masking the interrupt. */
	if (readl(base) != 0x4d435431)
		return -ENODEV;
	version = readl(base + 0x80);
	if ((version != 2 && version != 3) ||
	    readl(base + MCTC_MSI_ID) != 0x4d534931 ||
	    readl(base + MCTC_MSI_REV) != 1)
		return -ENODEV;
	/* The same BDF can reappear with a different image after a reload. */
	for (i = 0; i < 4; i++) {
		word = readl(base + MCTC_IMAGE + 4 * i);
		any |= word;
		snprintf(running + 8 * i, 9, "%08x", word);
	}
	if (!any || !image_id || strcmp(image_id, running))
		return dev_err_probe(dev, -ENODEV, "unexpected image %s\n", running);
	card->base = base;
	card->control.set_enabled = mctc_pci_enable;
	mctc_pci_enable(&card->control, false);

	ret = mctc_setup(dev, base, 256, &options);
	if (ret)
		return ret;
	ret = pci_alloc_irq_vectors(pdev, 1, 1, PCI_IRQ_MSI);
	if (ret < 0)
		return ret;
	ret = devm_add_action_or_reset(dev, mctc_pci_vectors, pdev);
	if (ret)
		return ret;
	irq = pci_irq_vector(pdev, 0);
	if (irq < 0)
		return irq;
	pci_set_master(pdev);
	return mctc_register(dev, irq, NULL, &card->control);
}

static void mctc_pci_shutdown(struct pci_dev *pdev)
{
	mctc_shutdown(&pdev->dev);
	pci_clear_master(pdev);
}

/* No MODULE_DEVICE_TABLE until the development ID has an allocation. */
static const struct pci_device_id mctc_pci_ids[] = {
	{ PCI_DEVICE(MCTC_VENDOR, MCTC_DEVICE) },
	{}
};

static struct pci_driver mctc_pci_driver = {
	.name = "ptp-jclark-mctc",
	.id_table = mctc_pci_ids,
	.probe = mctc_pci_probe,
	.shutdown = mctc_pci_shutdown,
};
module_pci_driver(mctc_pci_driver);

MODULE_DESCRIPTION("PCI driver for the multi-channel timestamping clock (MCTC)");
MODULE_LICENSE("GPL");
