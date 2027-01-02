// SPDX-License-Identifier: GPL-2.0-only
/* PCI services for the same managed resource stack as the platform tests. */
#define PCI_TEST
enum decision {
	UNSUPPORTED, DISABLE, WAIT_READY, FAULT, BUSY, UNCHANGED, TIMEOUT, SNAPSHOT_FAULT, INSTALL
};
#include "contract.h"
_Static_assert(sizeof(pci_contract)/sizeof(pci_contract[0]) == 4096, "PCI cases");
typedef unsigned short u16;
#define IORESOURCE_TYPE_BITS 15
#define IORESOURCE_MEM 1
#define IORESOURCE_PREFETCH 16
#define IORESOURCE_UNSET 32
#define IORESOURCE_DISABLED 64
#define PCI_COMMAND 4
#define PCI_COMMAND_MASTER 4
#define PCI_IRQ_MSI 2
#define SZ_1M 1048576
#define PCI_DEVICE(v,d) .vendor = v, .device = d
#define module_pci_driver(d)
struct pci_dev {
	struct device dev;
	unsigned vendor, device, flags, start, size, cmd;
};
struct pci_device_id { unsigned vendor, device; };
struct pci_driver {
	const char *name;
	const struct pci_device_id *id_table;
	int (*probe)(struct pci_dev *, const struct pci_device_id *);
	void (*shutdown)(struct pci_dev *);
};
#define pci_name(d) "0000:01:00.0"
#define pci_resource_flags(d,i) ((d)->flags)
#define pci_resource_start(d,i) ((d)->start)
#define pci_resource_len(d,i) ((d)->size)
#define pci_dev_is_disconnected(d) false
static int pci_read_config_word(struct pci_dev *p, int i, u16 *v)
{
	assert(i == PCI_COMMAND && !enabled);
	*v = p->cmd;
	return fail();
}
static void pci_write_config_word(struct pci_dev *p, int i, u16 v)
{
	assert(i == PCI_COMMAND && !enabled);
	p->cmd = v;
}
static int pci_enable_device_mem(struct pci_dev *p)
{
	assert(!enabled && !(p->cmd & PCI_COMMAND_MASTER));
	if (fail()) return -EIO;
	p->cmd |= 2;
	enabled = true;
	return 0;
}
static void pci_disable_device(struct pci_dev *p)
{
	assert(enabled && !mapped && !master && !vector);
	enabled = false;
}
static void *pcim_iomap_region(struct pci_dev *p, int bar, const char *name)
{
	assert(enabled && !bar && !mapped);
	if (fail()) return ERR_PTR(-EBUSY);
	mapped = 1;
	push(unmap, reg);
	return reg;
}
static int pci_alloc_irq_vectors(struct pci_dev *p, int lo, int hi, int type)
{
	assert(mapped && masked && !posted && !vector && !master);
	assert(lo == 1 && hi == 1 && type == PCI_IRQ_MSI);
	if (fail()) return -ENOSPC;
	vector = true;
	return 1;
}
static int pci_irq_vector(struct pci_dev *p, int index)
{
	assert(!index && vector);
	return fail() ? -ENXIO : 12;
}
static void pci_set_master(struct pci_dev *p)
{
	assert(vector && !master && masked && !irq);
	master = true;
}
static void pci_clear_master(struct pci_dev *p)
{
	assert(masked && !posted && mapped && vector);
	master = false;
}
static void pci_free_irq_vectors(struct pci_dev *p)
{
	assert(!master && !irq && !phc.live && vector);
	vector = false;
}
#undef THIS_MODULE
#define THIS_MODULE (&test_module)
#include "mctc_pci.c"

static unsigned pci_case(unsigned n, unsigned failure, bool fault, unsigned mismatch)
{
	struct pci_dev card = {
		.vendor = 0x22c2, .device = n & 2 ? 0x4d43 : 0x1100,
		.flags = n & 4 ? IORESOURCE_MEM : IORESOURCE_MEM | IORESOURCE_PREFETCH,
		.start = n & 8, .size = n & 16 ? 1048576 : 4096, .cmd = n & 32 ? 0 : 4,
	};
	unsigned initial = card.cmd;
	init(8, 6, 14, 3);
	parent = &card.dev;
	owner = &test_module;
	mapping.size = sizeof(reg);
	REG(8) = 100000000;
	if (!(n & 64)) REG(0) = 0;
	REG(0x80) = n & 128 ? (n & 256 ? 3 : 2) : 4;
	REG(0x100) = n & 512 ? 0x4d534931 : 0;
	REG(0x104) = n & 1024 ? 1 : 2;
	image_id = "0123456789abcdef76543210fedcba98";
	REG(0x110) = 0x01234567;
	REG(0x114) = 0x89abcdef;
	REG(0x118) = 0x76543210;
	REG(0x11c) = 0xfedcba98;
	if (!(n & 2048)) REG(0x110 + 4*mismatch) ^= 1;
	pci_bdf = n & 1 ? pci_name(&card) : "0000:01:00.1";
	card_alloc = true;
	masked = false;
	inject = failure;
	pci_trace = pci_contract[n];
	int ret = mctc_pci_driver.probe(&card, mctc_pci_ids);
	bool ok = (n | 256) == 4095 && !failure;
	assert(!ret == ok);
	if (ok) {
		assert(!pci_trace && !masked && driver->ready && !driver->info.getcrosststamp);
		assert(!edge(0, 2, 1));
		REG(0x28) = 0x80000000;
		REG(0x2c) = tick;
		REG(0x30) = tick >> 32;
		pops = 0;
		burst = 129;
		assert(mctc_irq(12, driver) == IRQ_HANDLED && events == 128 && !masked);
		if (fault) REG(12) |= BIT(9);
		assert(mctc_irq(12, driver) == IRQ_HANDLED && events == 129 - fault);
		assert(masked == fault);
		if (!fault) mctc_pci_driver.shutdown(&card);
		assert(masked);
	} else if (!failure) {
		assert(pci_trace && *pci_trace == 8192 && !writes);
	}
	unsigned count = step;
	pci_trace = NULL;
	card_alloc = false;
	unwind();
	assert(!enabled && !vector && !master && card.cmd == initial);
	return count;
}

static void pci_cases(void)
{
	for (unsigned n = 0; n < 4096; n++) pci_case(n, 0, false, 0);
	for (unsigned j = 1; j < 4; j++) pci_case(2047, 0, false, j);
	unsigned total = pci_case(4095, 0, true, 0);
	for (unsigned i = 1; i <= total; i++) pci_case(4095, i, false, 0);
}
