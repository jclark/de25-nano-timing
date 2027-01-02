// SPDX-License-Identifier: GPL-2.0-only
/* Execute the production driver with checked Linux services. */
#include "linux.h"
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>

static struct platform_device pdev;
static struct module test_module;
static struct module *owner;
static struct ptp_clock phc;
static struct device_node node;
static struct clk clocks[2];
static struct reset_control reset;
static struct resource mapping;
static struct mctc *driver;
static u32 reg[72], mac[160], bins, divs[32], hist[128];
#define REG(off) reg[(off)/4]
static unsigned char halves[128];
static s64 active[32][128], staged[128];
static unsigned command;
static unsigned step, inject, ncleanup, irq, group, mapped, posted, reads, writes;
static bool source_group, masked;
static unsigned diagnostics, events, pops, arms, attempts, changes, mdio, fail_mdio;
static unsigned mac_bytes, sys_delay, tick_delay;
static unsigned old_words[2];
static u64 previous[2];
static unsigned stuck, refuse_now, idle_delay;
static unsigned burst, interleave, stale, nohub, mac_enabled, wrong_div, reject_arm, nominal;
static u64 tick, sys, captured, system_cap, trigger, target, width;
static struct ptp_clock_event last;
static struct cleanup { void (*fn)(void *); void *ptr; } cleanup[128];

static int edge(unsigned ch, unsigned flags, int on);
static struct device *parent;
static const unsigned *pci_trace;
static bool card_alloc, vector, master, enabled;

static bool fail(void)
{
	assert(!locked);
	return ++step == inject;
}
static void push(void (*fn)(void *), void *p)
{
	assert(ncleanup < 128);
	cleanup[ncleanup++] = (struct cleanup){ fn, p };
}
static void unwind(void)
{
	while (ncleanup) {
		struct cleanup a = cleanup[--ncleanup];
		assert(!locked);
		a.fn(a.ptr);
	}
	assert(!locked && !mapped && !irq && !group && !phc.live && !posted);
	assert(!clocks[0].refs && !clocks[1].refs && !reset.refs && !node.refs);
	pdev.dev.data = driver = NULL;
}
int devm_add_action_or_reset(struct device *d, void (*fn)(void *), void *p)
{
	if (fail()) {
		fn(p);
		return -ENOMEM;
	}
	push(fn, p);
	return 0;
}
static void free_driver(void *p)
{
	assert(mapped && !phc.live && !irq && !driver->check.pending);
	free(p);
	driver = NULL;
}
void *devm_kcalloc(struct device *d, size_t n, size_t size, int f)
{
	if (fail()) return NULL;
	void *p = calloc(n, size);
	assert(p);
	if (card_alloc) {
		card_alloc = false;
		push(free, p);
	} else if (!driver) {
		assert(n == 1 && size == sizeof(*driver));
		driver = p;
		push(free_driver, p);
	} else {
		push(free, p);
	}
	return p;
}
char *devm_kasprintf(struct device *d, int f, const char *fmt, unsigned ch)
{
	char *s = devm_kcalloc(d, 1, 32, f);
	if (s) assert(snprintf(s, 32, fmt, ch) < 32);
	return s;
}
static void unmap(void *p)
{
	assert(!phc.live && !irq && !posted && !driver);
	mapped = 0;
}
void *devm_platform_get_and_ioremap_resource(struct platform_device *p, int i,
					     struct resource **res)
{
	if (fail()) return ERR_PTR(-ENOMEM);
	assert(!i);
	*res = &mapping;
	push(unmap, reg);
	mapped = 1;
	return reg;
}
static void remove_group(void *p)
{
	assert(driver->ready == !!REG(MCTC_CTRL));
	if (p == &mctc_source_group) {
		assert(source_group && !group);
		source_group = false;
		return;
	}
	assert(group);
	assert(p == &driver->channels[group - 1].group);
	group--;
}
int devm_device_add_group(struct device *d, const struct attribute_group *g)
{
	if (fail()) return -ENOMEM;
	assert(driver == d->data && driver->ready && group < driver->nch);
	if (g == &mctc_source_group) {
		assert(!group && !source_group && driver->has_skew && !g->name);
		source_group = true;
		push(remove_group, (void *)g);
		assert(g->attrs[0] == &dev_attr_skew_source.attr && !g->attrs[1]);
		return 0;
	}
	struct mctc_channel *c = &driver->channels[group];
	char name[32];
	snprintf(name, sizeof(name), "channel%u", group);
	assert(g == &c->group && !strcmp(g->name, name));
	assert(g->attrs[0] == &c->skew_attr.attr && !strcmp(g->attrs[0]->name, "skew"));
	unsigned next = 1;
	if (c->length) assert(g->attrs[next++] == &c->attr.attr);
	if (driver->measurement & BIT(group)) {
		assert(g->attrs[next++] == &c->prescaler_attr.attr);
		assert(!strcmp(c->prescaler_attr.attr.name, "prescaler"));
	}
	assert(!g->attrs[next]);
	if (c->length) assert(!strcmp(c->attr.attr.name, (char *)&REG(0xac)));
	group++;
	push(remove_group, (void *)g);
	return 0;
}
struct ptp_clock *ptp_clock_register(struct ptp_clock_info *i, struct device *d)
{
	if (fail()) return ERR_PTR(-ENOMEM);
	assert(!phc.live && !driver->ready && !REG(MCTC_CTRL));
	assert(i->owner == owner && !strcmp(i->name, "jclark MCTC"));
	assert(d == parent && d->data == driver);
	assert(i->n_ext_ts == driver->nch && i->max_adj == 1000000);
	phc.live = 1;
	/* The PTP callbacks can run as soon as the clock is published. */
	assert(edge(0, 2, 1) == -EAGAIN);
	return &phc;
}
void ptp_clock_unregister(struct ptp_clock *p)
{
	assert(p == &phc && p->live && !irq && !driver->ready && !driver->check.pending);
	assert(edge(0, 2, 1) == -EAGAIN);
	p->live = 0;
}
int platform_get_irq(struct platform_device *p, int index)
{
	assert(!index);
	return fail() ? -ENXIO : 12;
}
static void free_irq(void *p)
{
	assert(irq && phc.live && !REG(MCTC_CTRL) && !driver->ready && !driver->check.pending);
	assert(!driver->pout_on && !group && !source_group);
	assert(!driver->control || masked);
	/* A pending handler can finish while free_irq waits for it. */
	mctc_irq(12, driver);
	assert(!locked && !driver->pout_on && !REG(0x10));
	irq = 0;
}
int devm_request_irq(struct device *d, int n, irqreturn_t (*fn)(int, void *),
		     int flags, const char *name, void *p)
{
	if (fail()) return -ENOMEM;
	assert(n == 12 && !flags && p == driver && fn == mctc_irq && phc.live);
	irq = 1;
	push(free_irq, p);
	assert(fn(n, p) == IRQ_NONE); /* delivery before request returns */
	return 0;
}
void schedule_delayed_work(struct delayed_work *w, int delay)
{
	assert(!locked && irq && phc.live && !w->pending && delay == HZ);
	w->pending = 1;
}
void cancel_delayed_work_sync(struct delayed_work *w)
{
	assert(!locked);
	w->pending = 0;
}
void diagnostic(const char *fmt, ...) { diagnostics++; }
u64 ktime_get_real_ns(void) { return 1000000000; }
void ptp_clock_event(struct ptp_clock *p, struct ptp_clock_event *e)
{
	assert(locked && p == &phc && p->live && irq);
	assert(e->type == PTP_CLOCK_EXTTS && (unsigned)e->index < driver->nch);
	last = *e;
	events++;
}
bool sysfs_streq(const char *s, const char *t)
{
	size_t n = strlen(t);
	return !strncmp(s, t, n) && (!s[n] || !strcmp(s+n, "\n"));
}
int sysfs_emit_at(char *buf, int at, const char *fmt, ...)
{
	assert(!locked && at >= 0 && at < 4096);
	va_list args;
	va_start(args, fmt);
	int len = vsnprintf(buf + at, 4096 - at, fmt, args);
	va_end(args);
	assert(len > 0 && len < 4096-at);
	return len;
}
struct device_node *of_parse_phandle(struct device_node *n, const char *name, int i)
{
	assert(!strcmp(name, "jclark,smtg-mac") && !i);
	if (nohub) return NULL;
	node.refs++;
	return &node;
}
bool of_device_is_available(struct device_node *n) { return mac_enabled; }
int devm_mutex_init(struct device *d, struct mutex *m) { return fail() ? -ENOMEM : 0; }
int of_address_to_resource(struct device_node *n, int i, struct resource *res)
{
	res->size = mac_bytes;
	return fail() ? -EINVAL : 0;
}
void *devm_ioremap_resource(struct device *d, struct resource *res)
{
	return fail() ? ERR_PTR(-ENOMEM) : mac;
}
void of_property_read_u32(struct device_node *n, const char *name, u32 *v)
{
	assert(!strcmp(name, "snps,clk-csr"));
	*v = 3;
}
struct clk *of_clk_get_by_name(struct device_node *n, const char *name)
{
	if (fail()) return ERR_PTR(-ENOENT);
	unsigned i = !strcmp(name, "ptp_ref");
	assert(i || !strcmp(name, "stmmaceth"));
	assert(!clocks[i].refs++);
	return clocks+i;
}
int clk_prepare_enable(struct clk *c)
{
	if (fail()) return -EIO;
	assert(c->refs && !c->on++);
	return 0;
}
void clk_disable_unprepare(struct clk *c)
{
	assert(!phc.live && !reset.refs && c->on-- == 1);
}
void clk_put(struct clk *c) { assert(!c->on && c->refs-- == 1); }
struct reset_control *of_reset_control_array_get_exclusive(struct device_node *n)
{
	if (fail()) return ERR_PTR(-EBUSY);
	assert(clocks[0].on && clocks[1].on && !reset.refs++);
	return &reset;
}
int reset_control_assert(struct reset_control *r)
{
	assert(r->refs);
	if (fail())
		return -EIO;
	r->asserted = 1;
	return 0;
}
int reset_control_deassert(struct reset_control *r)
{
	assert(r->asserted);
	if (fail()) return -EIO;
	r->asserted = 0;
	return 0;
}
void reset_control_put(struct reset_control *r) { assert(r->refs-- == 1); }
void fsleep(unsigned n) { assert(n == 10000 && !locked); }

static int edge(unsigned ch, unsigned flags, int on)
{
	struct ptp_clock_request rq = { .type = PTP_CLK_REQ_EXTTS,
		.extts = { .index = ch, .flags = flags } };
	return driver->info.enable(&driver->info, &rq, on);
}
static void agree(void)
{
	assert(!locked && !posted);
	assert(driver->enabled == (driver->rising | driver->falling));
	assert(driver->rising == REG(0x18) && driver->falling == REG(0x3c));
	assert(!(driver->enabled & driver->calibrating));
}
static void apply(unsigned off, u32 v)
{
	u32 cal = REG(0x98), mask = cal & 512 ? ~(1U << (cal & 31)) : ~0U;
	unsigned k = REG(0x8c);
	switch (off) {
	case 0x108:
		assert(v <= 1 && (!driver || locked));
		if (v) assert(driver && driver->ready && !driver->bad && vector && master);
		masked = !v;
		break;
	case 0x10: assert(!v || irq); break;
	case 0x14:
		assert(!phc.live && !REG(0x18) && !REG(0x3c) && !REG(0x10) && v == 1);
		REG(12) &= ~0x288;
		return;
	case 0x18: case 0x3c:
		assert(!phc.live || locked);
		v &= mask;
		break;
	case 0x34:
		assert(!phc.live && !REG(0x18) && !REG(0x3c) && !REG(0x6c) && !(cal & 512));
		REG(12) = 0x101 | (v << 4);
		break;
	case 0x94:
		assert(REG(0x68) & BIT(k));
		assert(!phc.live || (locked && driver->cal_lock.held && !(driver->enabled & BIT(k))));
		divs[k] = v;
		return;
	case 0x8c:
		assert(v < (REG(4) & 255));
		memset(halves, 0, sizeof(halves));
		break;
	case 0xbc:
		assert(locked && driver->has_skew && !(cal & 512));
		assert(!((REG(0x18) | REG(0x3c)) & BIT(driver->nch - 1)));
		assert(v == 0 || v == 1 || v == 3);
		break;
	case 0x98:
		assert(!REG(0xbc));
		command = v & ~31u;
		assert(locked && (command == 256 || command == 2048 || command == 4096) && !(cal & 512) && !(driver->enabled & BIT(v & 31)));
		if (command == 4096) {
			assert((v & 31) == REG(0x8c));
			for (unsigned i = 0; i < bins; i++) assert(halves[i] == 3);
		}
		memset(halves, 0, sizeof(halves));
		v = (refuse_now ? 0 : 512) | (v & 31);
		break;
	case 0x9c: assert(!locked && v < bins && driver->cal_lock.held); break;
	case 0xa4: case 0xa8: {
		unsigned i = REG(0x9c);
		assert(driver->cal_lock.held && i < bins && !(cal & 512));
		halves[i] |= off == 0xa4 ? 1 : 2;
		staged[i] = off == 0xa4 ? ((u64)staged[i] & ~0xffffffffULL) | v :
					 ((u64)v << 32) | (u32)staged[i];
		break;
	}
	case 0x6c:
		if (v == 64) { REG(off) &= ~64; return; }
		if (v & 1) {
			assert(v == 35 && !(REG(off) & 5) && locked);
			target = ((u64)REG(0x74) << 32) | REG(0x70);
			width = ((u64)REG(0x7c) << 32) | REG(0x78);
			assert(target > tick && width >= 4 && target <= U64_MAX - width - 4);
			arms++;
			if (reject_arm) return;
		}
		break;
	case 0x70: case 0x74: case 0x78: case 0x7c:
		assert(locked && !(REG(0x6c) & 5));
		break;
	default: assert(false);
	}
	REG(off) = v;
}

static unsigned pending_value;
static bool in_mac(void *p)
{
	return (uintptr_t)p >= (uintptr_t)mac && (uintptr_t)p < (uintptr_t)(mac+160);
}
void writel(u32 v, void *p)
{
	assert(mapped && !posted);
	writes++;
	if (in_mac(p)) {
		unsigned off = (char *)p - (char *)mac;
		assert(!locked && clocks[0].on && clocks[1].on && !reset.asserted);
		if (off == 0x200 || off == 0x204)
			assert(!(mac[0x204/4] & BIT(22)));
		if (off == 0x27c && (v & 65536)) {
			assert(!(mac[off/4] & 65536));
			trigger++;
			previous[0] = system_cap;
			previous[1] = captured;
			captured = tick;
			system_cap = sys;
			if (stale == 5) {
				tick += 65536;
				captured = tick;
			}
		} else if (off == 0x204) {
			unsigned address = mac[0x200/4];
			assert((address >> 16) == 21 && v == 0x5b0000);
			unsigned n = (address & 31) - 12;
			static const unsigned order[] = { 15, 14, 13, 12, 19, 18, 17, 16 };
			assert(mac[0x27c/4] & 65536);
			assert((address & 31) == order[mdio++ % 8]);
			unsigned bank = n / 4;
			u64 value = bank ? captured : system_cap;
			if (3 - n % 4 < old_words[bank])
				value = previous[bank];
			if (stale == 1 && n < 4) value = 0;
			if (stale == 2 && n >= 4) value = U64_MAX;
			/* A bank switches from the previous tick before its last read. */
			if (stale == 3 && n < 4 && n != 0) value--;
			if (stale == 4 && n >= 4 && n != 4) value--;
			if (stale == 5 && n >= 4 && n != 4) value -= 65537;
			v = (value >> (16*(n % 4))) & 65535;
			if (mdio == fail_mdio) v = BIT(22);
		}
		mac[off/4] = v;
		return;
	}
	unsigned off = (char *)p - (char *)reg;
	assert(!(off % 4) && off && off < mapping.size && off < sizeof(reg));
	if (pci_trace) {
		assert(off == 0x108 && *pci_trace++ == 4096 + v);
	}
	posted = off;
	pending_value = v;
}

/* FPGA model for the two sampler formats exercised below. */
static bool complete(unsigned ch)
{
	u64 period = driver->base_mult, total = 0, sum = 0;
	if (command == 256) {
		for (unsigned i = 0; i < bins; i++) total += hist[i];
		if (total < 4096 || total >= 524288) return false;
	}
	for (unsigned i = 0; i < bins; i++) {
		if (command == 256) {
			u64 x = ((2*sum + hist[i])*period + total)/(2*total);
			staged[i] = x < period ? x : period-1;
			sum += hist[i];
		} else if (command == 2048) {
			staged[i] = ((2*i+1)*period + bins)/(2*bins);
		}
		if (!strcmp((char *)&REG(0xac), "bin_centers") &&
		    ((u64)staged[i] >= period || (i && staged[i] < staged[i-1])))
			return false;
	}
	memcpy(active[ch], staged, bins*sizeof(s64));
	return true;
}

static void finish_cal(void)
{
	unsigned ch = REG(0x98) & 31;
	assert(REG(0x98) & 512);
	REG(0x98) = (complete(ch) ? 1024 : 0) | ch;
}

u32 readl(void *p)
{
	assert(mapped);
	reads++;
	if (in_mac(p)) {
		assert(!locked && clocks[0].on && clocks[1].on && !reset.asserted);
		return *(u32 *)p;
	}
	unsigned off = (char *)p - (char *)reg;
	assert(!(off % 4) && off < mapping.size && off < sizeof(reg));
	if (pci_trace) {
		assert(*pci_trace++ == off);
		if (off == 0x108) {
			assert(posted == off && *pci_trace == 8192);
			pci_trace = NULL;
		}
	}
	if (posted) {
		assert(posted == 0x108 ? off == posted : off == 12 || ((posted == 0xbc || posted == 0x98 || posted == 0x6c) && posted == off));
		apply(posted, pending_value);
		posted = 0;
	}
	if (phc.live && off != 12 && off != 0x98 && off != 0xa4 && off != 0xa8)
		assert(locked);
	switch (off) {
	case 0x20:
		assert(locked);
		if (REG(0xbc) && idle_delay) {
			REG(12) |= BIT(7);
			REG(0xbc) = 0;
			return 0;
		}
		tick++;
		REG(0x24) = tick >> 32;
		return tick;
	case 0x28:
		assert(locked && irq);
		if (pops++ < burst) return REG(off);
		return 0;
	case 0x84:
		if (idle_delay) {
			idle_delay--;
			return 0;
		}
		return ~(REG(0x18) | REG(0x3c));
	case 0x90: return bins | ((REG(4) & BIT(22)) ? BIT(16) : 0);
	case 0x94: return divs[REG(0x8c)] ^ wrong_div;
	case 0x98:
		if (!locked && (REG(off) & 512)) {
			unsigned ch = REG(off) & 31;
			if (interleave) {
				assert(driver->calibrating == BIT(ch));
				struct device_attribute *skew = &driver->channels[ch].skew_attr;
				assert(skew->store(&pdev.dev, skew, "0.0", 3) == -EBUSY);
			}
			if (stuck && command == 256) return REG(off);
			finish_cal();
			if (interleave) {
				assert(edge(ch, 2, 1) == -EBUSY);
				assert(edge(ch ^ 1, 2, 1) == 0);
				assert(mctc_apply(driver, ch ^ 1, false, MCTC_CAL_START) == -EBUSY);
				agree();
				assert(driver->cal_lock.held); /* shutdown waits here */
			}
		}
		break;
	case 0xa4: case 0xa8:
		assert(!locked && driver->cal_lock.held);
		return (u64)active[REG(0x8c)][REG(0x9c)] >> (off == 0xa4 ? 0 : 32);
	}
	return REG(off);
}

void ktime_get_snapshot_id(int id, struct system_time_snapshot *snap)
{
	assert(!locked);
	attempts++;
	snap->id = id;
}
u64 arch_timer_read_counter(void) { return ++sys; }
void udelay(unsigned n)
{
	if (locked) {
		assert(n == 1 && driver->has_skew && !posted);
		return;
	}
	assert(n == 1);
	sys += sys_delay;
	tick += tick_delay;
	if (changes) {
		changes--;
		assert(!driver->info.adjtime(&driver->info, 10));
	}
}
int get_device_system_crosststamp(int (*fn)(ktime_t *, struct system_counterval_t *, void *),
				  void *ctx, struct system_time_snapshot *snap,
				  struct system_device_crosststamp *cts)
{
	assert(!locked && snap->id == cts->clock_id);
	assert(!fn(&cts->device, &cts->system, ctx));
	assert(cts->system.cs_id == CSID_ARM_ARCH_COUNTER && cts->system.cycles == system_cap);
	if (nominal)
		assert(cts->device == captured);
	else
		assert(cts->device == driver->anchor_ns + captured - driver->anchor_cyc);
	return 0;
}

static void init(unsigned nch, unsigned depth, unsigned b, unsigned caps)
{
	memset(reg, 0, sizeof(reg));
	memset(mac, 0, sizeof(mac));
	memset(divs, 0, sizeof(divs));
	reset.asserted = 0;
	step = inject = reads = writes = diagnostics = events = pops = arms = 0;
	trigger = attempts = changes = mdio = fail_mdio = 0;
	sys_delay = tick_delay = 0;
	old_words[0] = old_words[1] = 0;
	stuck = refuse_now = idle_delay = 0;
	burst = interleave = stale = nohub = mac_enabled = wrong_div = reject_arm = nominal = 0;
	owner = &platform_module;
	parent = &pdev.dev;
	clock = -1;
	ref_rate = 1;
	mapping.size = 256;
	mac_bytes = sizeof(mac);
	REG(0) = 0x4d435431;
	REG(0x80) = 2;
	memcpy(&REG(0xac), "bin_centers", 12);
	memset(active, 0, sizeof(active));
	REG(4) = nch | (depth << 8) | (caps << 20);
	REG(8) = 1000000000;
	REG(12) = 0x301;
	mac[0x110/4] = 0x22;
	sys = 0x1234567880000000ULL;
	tick = 0x100000010ULL;
	bins = b;
	for (unsigned i = 0; i < 128; i++) hist[i] = 4096;
}
static void name(const char *s)
{
	memset(&REG(0xac), 0, 16);
	memcpy(&REG(0xac), s, strlen(s));
}
static int probe(void) { return mctc_driver.probe(&pdev); }

/* A second attachment, independent of the Arm timer and module options. */
static unsigned masks, rearms;

static void set_enabled(struct mctc_irq_control *ctl, bool enable)
{
	assert(locked && ctl == driver->control && irq && phc.live && mapped);
	if (enable) {
		assert(masked && driver->ready && !driver->bad && REG(MCTC_CTRL) == 1);
		rearms++;
	} else {
		masks++;
	}
	masked = !enable;
}

static int capture_pair(struct mctc_capture *op, struct mctc *m, struct mctc_pair *pair)
{
	assert(!locked && op == m->capture && m == driver);
	assert(!mctc_read_tick(m, &captured));
	pair->tick = captured;
	system_cap = ++sys;
	pair->system = (struct system_counterval_t){ system_cap, CSID_ARM_ARCH_COUNTER };
	return 0;
}

static void providers(void)
{
	struct mctc_capture capture = { .read = capture_pair };
	struct mctc_irq_control ctl = { .set_enabled = set_enabled };
	const struct mctc_options options = { .owner = &test_module, .clock = 1, .ref_rate = 10 };
	struct device *dev = &pdev.dev;

	for (unsigned mode = 0; mode < 12; mode++) {
		bool controlled = mode & 1, precise = mode & 2, fault = mode & 4;

		init(2, 1, 0, 0);
		REG(4) |= 1 << 16;
		REG(0x60) = 0x40; /* present external reference, never auto-selected */
		REG(0x64) = 10000000;
		REG(0x38) = REG(0x68) = 1;
		masks = rearms = 0;
		masked = true;
		mapped = 1;
		push(unmap, reg);
		owner = options.owner;
		assert(!mctc_setup(dev, reg, sizeof(reg), &options));
		assert(REG(0x34) == 1 && divs[0] == 999999);
		assert(!mctc_register(dev, 12, precise ? &capture : NULL, controlled ? &ctl : NULL));
		/* The IRQ during request was masked until CTRL and ready were set. */
		assert(masks == controlled && rearms == controlled);
		struct ptp_clock_info *i = &driver->info;
		assert(!!i->getcrosststamp == precise && !!i->getcrosscycles == precise);
		if (precise) {
			struct system_device_crosststamp cts = {};
			assert(!i->getcrosststamp(i, &cts));
			nominal = 1;
			assert(!i->getcrosscycles(i, &cts));
		}
		assert(!edge(0, 2, 1));
		REG(0x28) = 0x80000000;
		REG(0x2c) = tick;
		REG(0x30) = tick >> 32;
		pops = 0;
		burst = 5; /* one event left after a bounded drain */
		assert(mctc_irq(12, driver) == IRQ_HANDLED && events == 4);
		assert(masks == 2 * controlled && rearms == masks);
		if (fault) REG(12) |= BIT(9);
		assert(mctc_irq(12, driver) == IRQ_HANDLED && events == 5 - fault);
		assert(masks == 3 * controlled && rearms == (3 - fault) * controlled);
		if (controlled) assert(masked == fault);
		if (mode & 8) {
			mctc_shutdown(dev);
			assert(masked);
		}
		unwind(); /* includes a final IRQ during free_irq */
		assert(masked && rearms == (3 - fault) * controlled);
	}
}

static void init_all(void)
{
	init(3, 6, 4, 15);
	REG(0x80) = 3;
	REG(0x1c) = BIT(2);
}

static void lifetime(void)
{
	init_all();
	assert(!probe());
	unsigned count = step;
	assert(!edge(0, 0, 1));
	agree();
	unwind();
	assert(!REG(0x18) && !REG(0x10));
	for (unsigned i = 1; i <= count; i++) {
		init_all();
		inject = i;
		assert(probe() < 0);
		unwind();
		assert(!REG(0x10));
	}
	printf("%u probe failure points, ", count);
}
static void discovery(void)
{
	for (unsigned i = 0; i < 25; i++) {
		init(1, 1, 1, 0);
		if (i >= 14) name("");
		switch (i) {
		case 0: mapping.size--; break;
		case 1: REG(0)++; break;
		case 2: REG(0x80) = 4; break;
		case 3: REG(4) = 256; break;
		case 4: REG(4) = 256 + 33; break;
		case 5: REG(4) = 1; break;
		case 6: REG(4) = 13*256+1; break;
		case 7: REG(4) |= 5 << 16; break;
		case 8: REG(8) = 999999; break;
		case 9: REG(8)++; break;
		case 10: REG(0x1c) = 2; break;
		case 11: bins = 0; REG(4) |= BIT(22); break;
		case 12: bins = 129; break;
		case 13: REG(0x68) = 2; break;
		case 14: break;
		case 15: name("skew"); break;
		case 16: memset(&REG(0xac), 'a', 16); break;
		case 17: REG(0xac) = '/'; break;
		case 18: REG(0xac) = 0x20; break;
		case 19: REG(0xac) = 0x7f; break;
		case 20: REG(0xac) = 0xe0; break;
		case 21: REG(0xac) = '.'; break;
		case 22: REG(0xac) = 0x612e62; break;
		case 23: REG(0xac) = 0x620061; break; /* "a", then more after its NUL */
		case 24: name("gain"); REG(0xb8) = 1U << 24; break;
		}
		assert(probe() < 0);
		assert(diagnostics); /* every refusal says why */
		if (i >= 14) assert(!REG(0x18) && !phc.live);
		if (i < 11) assert(!writes);
		if (i < 3) assert(reads == i);
		unwind();
	}
	init(1, 1, 1, 0);
	name("!A-~");
	assert(!probe());
	unwind();
	for (unsigned i = 1; i <= 128; i++) {
		init((i-1)%32+1, (i-1)%12+1, i, i%8);
		nohub = 1;
		assert(!probe());
		assert(!driver->capture && !driver->info.getcrosststamp && !driver->info.getcrosscycles);
		assert(driver->nch == (i-1)%32+1 && driver->fifo_depth == 2U << ((i-1)%12));
		assert(driver->channels[driver->nch-1].length == i);
		assert(driver->has_pout == !!(i & 2) && driver->has_falling == !!(i & 1));
		assert(edge(driver->nch-1, 4, 1) == (i%2 ? 0 : -EOPNOTSUPP));
		agree();
		unwind();
	}
	for (unsigned n = 1; n <= 4; n++) {
		for (unsigned mode = 0; mode < 4; mode++) {
			init(4, 2, 2, 1);
			REG(4) |= n << 16;
			REG(0x60) = 0x83828180 & (0xffffffffU >> (32-8*n));
			REG(0x64) = 10000000;
			REG(0x38) = BIT(n-1);
			REG(0x68) = 15;
			ref_rate = 1000;
			if (mode == 1) wrong_div = 1;
			if (mode == 2) REG(0x60) |= 31;
			if (mode == 3) REG(0x64) = 0;
			int ret = probe();
			if (mode) assert(ret < 0);
			else {
				assert(!ret && REG(0x34) == n);
				for (unsigned j = 0; j < 4; j++) assert(divs[j] == (j < n ? 9999 : 0));
			}
			unwind();
		}
	}
}
static void tables(void)
{
	init(2, 6, 128, 7);
	REG(8) = 1000000;
	assert(!probe());
	struct mctc_channel *c = driver->channels;
	struct device_attribute *a = &c->attr;
	char page[4096];
	s64 saved[128];
	memcpy(saved, active[0], sizeof(saved));
	int n = a->show(&pdev.dev, a, page);
	assert(n > 0 && n < 4096 && page[n-1] == '\n');
	memset(active[0], 0, sizeof(saved));
	assert(a->store(&pdev.dev, a, page, n) == n);
	assert(!memcmp(saved, active[0], sizeof(saved)));
	assert(!edge(0, 2, 1));
	assert(a->store(&pdev.dev, a, page, n) == -EBUSY);
	assert(!edge(0, 2, 0));
	page[2] = 0;
	assert(a->store(&pdev.dev, a, page, n) == -EINVAL);
	unwind();

	init(1, 6, 0, 0);
	assert(!probe() && !driver->channels[0].attrs[1]);
	unwind();

	/* A reload must discard custom values even if the burst fails. */
	init(1, 6, 1, 4);
	active[0][0] = 1;
	hist[0] = 0;
	assert(!probe() && active[0][0] == 1LL << 31);
	unwind();

	/* A calibration that never ends must not stop the probe, or leave
	 * another channel with the values of an earlier module. */
	init(3, 6, 1, 4);
	stuck = 1;
	active[0][0] = active[1][0] = active[2][0] = 1;
	assert(!probe() && driver->ready && phc.live && diagnostics >= 3);
	for (unsigned i = 0; i < 3; i++) assert(active[i][0] == 1LL << 31);
	assert(REG(0x98) == 512 && !driver->calibrating);
	assert(edge(0, 2, 1) == -EBUSY && !edge(1, 2, 1) && !edge(2, 2, 1));
	agree();
	unwind();

	init(2, 6, 3, 3);
	name("offsets");
	assert(!probe());
	c = driver->channels;
	a = &c->attr;
	assert(!strcmp(a->attr.name, "offsets") && active[0][1] == 1LL << 31);
	assert(a->store(&pdev.dev, a, "calibrate", 9) == -EOPNOTSUPP);
	const char *line = "-2147483648.0 -0.0000000002 2147483647.9999999998\n";
	n = strlen(line);
	assert(a->store(&pdev.dev, a, line, n) == n);
	assert(active[0][0] == S64_MIN && active[0][1] == -1 && active[0][2] == KTIME_MAX);
	assert(a->show(&pdev.dev, a, page) == n && !strcmp(line, page));
	assert(a->store(&pdev.dev, a, "default", 7) == 7);
	assert(active[0][1] == 1LL << 31);
	assert(a->store(&pdev.dev, a, page, n) == n && active[0][1] == -1);
	unwind();

	init(2, 6, 2, 7);
	assert(!probe());
	c = driver->channels;
	a = &c->attr;
	struct device_attribute *skew = &c->skew_attr;
	assert(group == 2 && !c->skew_q32);
	assert(skew->store(&pdev.dev, skew, "2.0", 3) == 3);
	assert(skew->store(&pdev.dev, skew, "default", 7) == 7 && !c->skew_q32);
	assert(skew->store(&pdev.dev, skew, "-1.375", 6) == 6);
	assert(skew->show(&pdev.dev, skew, page) == 7 && !strcmp(page, "-1.375\n"));
	assert(skew->store(&pdev.dev, skew, "1.0 2.0", 7) == -EINVAL);
	assert(skew->store(&pdev.dev, skew, "2147483648.0", 12) == -ERANGE);
	const char *bad[] = {"-0.1 0.5", "0.4 0.3", "0.4 1.0", "0.4", ".1 0.2",
			     "0.12345678901 0.8", "0.5 0.7 ", "0.5 0.7 0.9", "0.0 99999999999.0"};
	for (unsigned i = 0; i < sizeof(bad)/sizeof(*bad); i++)
		assert(a->store(&pdev.dev, a, bad[i], strlen(bad[i])) ==
		       (strstr(bad[i], "999") ? -ERANGE : -EINVAL));
	/* The FPGA can also refuse without ever showing BUSY. */
	s64 before = active[0][0];
	refuse_now = 1;
	assert(a->store(&pdev.dev, a, "0.4 0.3", 7) == -EINVAL);
	assert(a->store(&pdev.dev, a, "default", 7) == -EIO);
	refuse_now = 0;
	assert(active[0][0] == before && !driver->bad && !driver->calibrating);
	/* Linux cuts a write at one page. "0.12" became "0.1" here. */
	char big[4097];
	memset(big, '0', sizeof(big));
	memcpy(big + 4093, ".1", 3);
	assert(strlen(big) == 4095 && skew->store(&pdev.dev, skew, big, 4095) == 4095);
	assert(c->skew_q32 == 429496730 && skew->store(&pdev.dev, skew, "-1.375", 6) == 6);
	big[4093] = '0';
	memcpy(big + 4094, ".1", 3);
	assert(skew->store(&pdev.dev, skew, big, 4096) == -EINVAL);
	assert(c->skew_q32 == -(11LL << 29));
	memset(big, ' ', 4096);
	memcpy(big, "0.0", 3);
	memcpy(big + 4093, "0.1", 4);
	assert(a->store(&pdev.dev, a, big, 4096) == -EINVAL && active[0][0] == before);
	/* A channel just disabled takes a moment to become idle. */
	idle_delay = 1;
	assert(skew->store(&pdev.dev, skew, "-1.375", 6) == 6 && !idle_delay);
	idle_delay = 2;
	assert(skew->store(&pdev.dev, skew, "0.0", 3) == -ETIMEDOUT && !idle_delay);
	assert(c->skew_q32 == -(11LL << 29));
	assert(a->store(&pdev.dev, a, "0.0 0.5", 7) == 7);
	hist[0] = hist[1] = 0;
	assert(a->store(&pdev.dev, a, "calibrate", 9) == -EIO && !active[0][0]);
	hist[0] = 4096;
	interleave = 1;
	assert(a->store(&pdev.dev, a, "calibrate", 9) == 9 && active[0][0] == 1LL << 31);
	assert(c->skew_q32 == -(11LL << 29) && !c[1].skew_q32);
	assert(!edge(1, 2, 0));
	hist[1] = 4096;
	assert(a->store(&pdev.dev, a, "calibrate", 9) == 9);
	mctc_driver.shutdown(&pdev);
	assert(a->store(&pdev.dev, a, "default", 7) == -EIO);
	assert(active[0][0] == 1LL << 30 && !driver->ready && !driver->enabled);
	unwind();
}

static void late_completion(bool success)
{
	init(2, 6, 2, 7);
	REG(8) = 250000000; /* 4 ns ticks */
	assert(!probe());
	struct mctc_channel *c = driver->channels;
	struct device_attribute *a = &c[1].attr, *other = &c[0].attr;
	struct device_attribute *skew = &c[1].skew_attr, *ref = &c[0].skew_attr;
	char page[4096];
	assert(a->store(&pdev.dev, a, "0.5 1.75", 8) == 8);
	assert(skew->store(&pdev.dev, skew, "-1.375", 6) == 6);
	assert(ref->store(&pdev.dev, ref, "0.25", 4) == 4);

	/* Same proportions, just enough or too few edges to publish. */
	hist[0] = success ? 3072 : 1536;
	hist[1] = success ? 1024 : 512;
	stuck = interleave = 1;
	assert(a->store(&pdev.dev, a, "calibrate", 9) == -ETIMEDOUT);
	interleave = 0;
	assert(!driver->calibrating && !driver->cal_lock.held);
	assert(command == 256 && REG(0x98) == (512 | 1));
	unsigned before = writes;
	assert(edge(1, 2, 1) == -EBUSY);
	assert(skew->store(&pdev.dev, skew, "0.0", 3) == -EBUSY);
	assert(a->show(&pdev.dev, a, page) == -EBUSY);
	assert(other->show(&pdev.dev, other, page) == -EBUSY);
	assert(other->store(&pdev.dev, other, "calibrate", 9) == -EBUSY);
	assert(writes == before && !driver->enabled);
	assert(active[1][0] == 1LL << 31 && active[1][1] == 7LL << 30);
	agree();

	stuck = 0;
	finish_cal();
	assert(REG(0x98) == (success ? 1025 : 1));
	const char *row = success ? "1.5 3.5\n" : "0.5 1.75\n";
	assert(a->show(&pdev.dev, a, page) == (int)strlen(row) && !strcmp(page, row));
	assert(other->show(&pdev.dev, other, page) == 8 && !strcmp(page, "1.0 3.0\n"));
	assert(c[1].skew_q32 == -(11LL << 29) && c[0].skew_q32 == 1LL << 30);
	assert(!edge(1, 2, 1));
	assert(skew->store(&pdev.dev, skew, "0.0", 3) == -EBUSY);
	agree();

	/* Bin 1 one tick after enable, two ticks after probe. Both centres
	 * are exact Q16 fractions of 4 ns. Subtracting -1.375 ns gives
	 * 4.875 ns on success and 3.125 ns on failure, relative to the tick.
	 */
	tick++;
	REG(0x28) = 0x80010000 | (active[1][1] >> 18);
	REG(0x2c) = tick;
	REG(0x30) = tick >> 32;
	pops = 0;
	burst = 1;
	assert(mctc_irq(12, driver) == IRQ_HANDLED);
	assert(events == 1 && last.index == 1);
	assert(last.timestamp == (success ? 1000000013 : 1000000011));
#ifdef FRACTIONAL
	assert(last.timestamp_frac == (success ? -1 : 1) * (1 << 29));
#endif
	assert(!edge(1, 2, 0));
	agree();
	unwind();
}

static void service(void)
{
	for (unsigned depth = 1; depth <= 12; depth++) {
		init(32, depth, 2, 7);
		assert(!probe());
#ifdef FRACTIONAL
		assert(driver->info.supported_extts_flags & 32);
#else
		assert(!(driver->info.supported_extts_flags & 32));
#endif
		/* A 1.5 ns skew moves the 0.75 ns centre before the tick. */
		bool corrected = depth & 1;
		struct device_attribute *skew = &driver->channels[31].skew_attr;
		if (corrected) assert(skew->store(&pdev.dev, skew, "1.5", 3) == 3);
		for (unsigned i = 0; i < 32; i++) assert(!edge(i, 6, 1));
		agree();
		REG(0x28) = 0xc01fc000;
		REG(0x2c) = tick;
		REG(0x30) = tick >> 32;
		REG(0x5c) = 255U << 24;
		REG(0x88) = BIT(31);
		burst = 4096;
		pops = reads = writes = diagnostics = 0;
		assert(mctc_irq(12, driver) == IRQ_HANDLED);
		unsigned limit = min(2U << depth, 128U);
		assert(events == limit && pops == limit && !writes && reads == 19 + 4*limit);
		assert(diagnostics == 2 && driver->missed[31] == 255);
		assert(last.index == 31 && last.timestamp == (corrected ? 1000000031 : 1000000033));
#ifdef FRACTIONAL
		assert(last.timestamp_frac == (corrected ? 1 : -1) * (1 << 30));
#endif
		REG(12) |= 512;
		assert(mctc_irq(12, driver) == IRQ_HANDLED);
		assert(events == limit && driver->bad && !driver->enabled);
		assert(edge(1, 2, 1) == -EIO);
		agree();
		unwind();
	}
}
static void worker(void)
{
	struct delayed_work *w = &driver->check;
	assert(w->pending);
	w->pending = 0;
	w->work.fn(&w->work);
	assert(w->pending && !locked);
}
static void output(void)
{
	init(3, 6, 2, 7);
	assert(!probe());
	struct ptp_clock_info *i = &driver->info;
	struct ptp_clock_request r = { .type = PTP_CLK_REQ_PEROUT,
		.perout = { .period.nsec = 1000000, .flags = 6, .phase.nsec = 500000,
			     .on.nsec = 1000 } };
	struct timespec64 ts;
	struct ptp_system_timestamp sts = {};
	assert(!i->gettimex64(i, &ts, &sts) && ts.tv_sec == 1 && ts.tv_nsec == 1 && sts.stage == 2);
	assert(!i->enable(i, &r, 1));
	assert(arms == 1 && target == driver->anchor_cyc + 500000 && width == 1000);
	tick = target;
	u64 first = target;
	REG(0x6c) = 0x6a;
	assert(mctc_irq(12, driver) == IRQ_HANDLED);
	assert(arms == 2 && target == first+1000000);
	assert(!i->adjfine(i, 65536) && driver->mult == (1ULL << 32) + 4294);
	assert(!i->adjtime(i, -1000));
	assert(!i->settime64(i, &(struct timespec64){ 2, 17 }));
	assert(driver->generation == 3 && driver->pout_on);
	tick = target+1;
	worker();
	assert(target > tick);
	reject_arm = 1;
	REG(0x6c) = 0x22;
	worker();
	assert(!driver->pout_on && !REG(0x6c) && !driver->pout_err);
	reject_arm = 0;
	r.perout.flags = 0;
	assert(!i->enable(i, &r, 1));
	assert(!i->enable(i, &r, 0));
	r.perout.period.nsec--;
	assert(i->enable(i, &r, 1) == -ERANGE);
	r.perout.period.nsec++;
	assert(!i->enable(i, &r, 1));
	mctc_driver.shutdown(&pdev);
	assert(!REG(0x6c) && !REG(0x10) && !driver->check.pending);
	assert(i->enable(i, &r, 1) == -EAGAIN && edge(0, 2, 1) == -EAGAIN);
	assert(mctc_irq(12, driver) == IRQ_NONE);
	unwind();
}
/* Cycles at 2.5 ns per tick keep the nominal rate through every adjustment. */
static void cycles(void)
{
	init(2, 4, 1, 0);
	REG(8) = 400000000;
	assert(!probe());
	struct ptp_clock_info *i = &driver->info;
	struct timespec64 ts, time;
	struct ptp_system_timestamp sts = {};
	assert(driver->base_mult == 5ULL << 31);
	assert(!i->getcyclesx64(i, &ts, &sts) && sts.stage == 2);
	assert(timespec64_to_ns(&ts) == (s64)(tick * 5 / 2));
	assert(!i->adjfine(i, 65536) && !i->adjtime(i, -1000));
	assert(!i->settime64(i, &(struct timespec64){ 2, 17 }));
	assert(!i->gettimex64(i, &time, &sts));
	assert(!i->getcyclesx64(i, &ts, &sts));
	assert(timespec64_to_ns(&ts) == (s64)(tick * 5 / 2));
	assert(timespec64_to_ns(&time) < 3 * NSEC_PER_SEC);
	tick += 3;
	assert(!i->getcyclesx64(i, &ts, &sts));
	assert(timespec64_to_ns(&ts) == (s64)(tick * 5 / 2));
	REG(12) |= 512;
	assert(i->getcyclesx64(i, &ts, &sts) == -EIO && driver->bad);
	reads = 0;
	assert(i->getcyclesx64(i, &ts, &sts) == -EIO && !reads);
	assert(i->gettimex64(i, &ts, &sts) == -EIO && !reads);
	unwind();
}
#ifdef CONFIG_ARM_ARCH_TIMER
static void cross_reads(bool cycles, int expected, unsigned count, unsigned transfers)
{
	struct ptp_clock_info *info = &driver->info;
	struct system_device_crosststamp cts = { .clock_id = 2 };
	nominal = cycles;
	attempts = trigger = mdio = 0;
	int ret = cycles ? info->getcrosscycles(info, &cts) : info->getcrosststamp(info, &cts);
	assert(ret == expected && !locked);
	assert(attempts == count && trigger == count);
	assert(mdio == transfers && !(mac[0x27c/4] & 65536));
}

static void check_cross(bool cycles, int expected, unsigned count)
{
	cross_reads(cycles, expected, count, fail_mdio ? fail_mdio : 8*count);
}

static void cross_cases(bool cycles)
{
	for (unsigned mode = 0; mode < 6; mode++) {
		init(2, 4, 1, 0);
		assert(!probe());
		changes = mode <= 3 ? mode : 0;
		stale = mode >= 4 ? mode-3 : 0;
		int expected = stale ? -EIO : !cycles && changes == 3 ? -EAGAIN : 0;
		check_cross(cycles, expected, cycles ? 1 : min(changes+1, 3U));
		unwind();
	}
	/* The normal timer and NOW reads each advance by one. */
	for (unsigned bank = 0; bank < 2; bank++) {
		for (unsigned span = 65535; span <= 65536; span++) {
			init(2, 4, 1, 0);
			assert(!probe());
			if (bank) tick_delay = span - 1;
			else sys_delay = span - 1;
			check_cross(cycles, span == 65535 ? 0 : -EAGAIN, 1);
			unwind();
		}
		init(2, 4, 1, 0);
		assert(!probe());
		stale = 3 + bank;
		tick |= 65535;
		sys |= 65535;
		check_cross(cycles, -EIO, 1);
		unwind();
	}
	/* With a long pause before the trigger, the previous high words
	 * and the new low word can reconstruct the lower bound exactly.
	 */
	init(2, 4, 1, 0);
	assert(!probe());
	stale = 5;
	tick = 0x100000010ULL;
	check_cross(cycles, -EAGAIN, 1);
	unwind();
	for (unsigned n = 1; n <= 8; n++) {
		init(1, 1, 1, 0);
		assert(!probe());
		fail_mdio = n;
		check_cross(cycles, -ETIMEDOUT, 1);
		/* The abandoned transfer is still busy. No new MDIO command. */
		fail_mdio = 0;
		cross_reads(!cycles, -ETIMEDOUT, 1, 0);
		mac[0x204/4] = 0;
		check_cross(cycles, 0, 1);
		unwind();
	}
	/* The old trigger has published before the next readout. Vary
	 * where each bank changes to the new trigger across a carry. */
	for (unsigned bank = 0; bank < 2; bank++) {
		for (unsigned words = 0; words <= 4; words++) {
			init(1, 1, 1, 0);
			assert(!probe());
			sys = (sys & ~65535ULL) | 65532;
			tick = (tick & ~65535ULL) | 65532;
			fail_mdio = 1;
			check_cross(!cycles, -ETIMEDOUT, 1);
			fail_mdio = 0;
			mac[0x204/4] = 0;
			sys += 8;
			tick += 8;
			old_words[bank] = words;
			check_cross(cycles, words >= 3 ? -EIO : 0, 1);
			old_words[bank] = 0;
			check_cross(cycles, 0, 1);
			unwind();
		}
	}
}
#endif

static void cross(void)
{
#ifdef CONFIG_ARM_ARCH_TIMER
	cross_cases(false);
	cross_cases(true);
	init(1, 1, 1, 0);
	mac_bytes--;
	assert(probe() == -EINVAL);
	unwind();
	init(1, 1, 1, 0);
	mac_enabled = 1;
	assert(probe() == -EBUSY);
	unwind();
#endif
}

static void source(void)
{
	struct device_attribute *a = &dev_attr_skew_source;
	struct device *d = &pdev.dev;
	char buf[4096];

	for (int test = 0; test < 5; test++) {
		init(21, 6, 12, 15);
		REG(0x80) = 3;
		REG(0x1c) = BIT(20);
		REG(0xbc) = 1; /* stale output from a previous owner */
		assert(!probe() && !REG(0xbc));
		assert(a->store(d, a, "bad", 3) == -EINVAL);
		assert(a->store(d, a, "ring", 4) == 4);
		assert(a->show(d, a, buf) == 5 && !strcmp(buf, "ring\n"));
		assert(mctc_apply(driver, 0, false, MCTC_CAL_START) == -EBUSY);
		assert(!edge(20, 2, 1));
		assert(a->store(d, a, "off", 3) == -EBUSY && REG(0xbc) == 1);
		assert(!edge(20, 2, 0));
		idle_delay = 2;
		assert(a->store(d, a, "off", 3) == -ETIMEDOUT);
		assert(a->store(d, a, "off", 3) == 3 && !REG(0xbc));
		REG(0x98) = 512;
		assert(a->store(d, a, "ring", 4) == -EBUSY);
		REG(0x98) = 0;
		assert(a->store(d, a, "fixed\n", 6) == 6 && REG(0xbc) == 3);
		assert(!edge(20, 2, 1));
		if (test == 1) {
			mctc_driver.shutdown(&pdev);
			assert(!REG(0xbc) && a->store(d, a, "ring", 4) == -EIO);
		} else if (test == 2) {
			REG(12) |= 128;
			assert(a->store(d, a, "ring", 4) == -EIO && !REG(0xbc));
		} else if (test >= 3) {
			idle_delay = test == 3 ? 2 : 3;
			mctc_driver.shutdown(&pdev);
			assert(!REG(0xbc) && !!(REG(12) & BIT(7)) == (test == 4));
		}
		unwind();
		assert(!REG(0xbc));
	}
}

static void measurement(void)
{
	struct device *d = &pdev.dev;
	char buf[4096];

	init(2, 6, 14, 1);
	name("prescaler");
	REG(0x68) = 2;
	assert(probe() == -EINVAL);
	unwind();

	init(11, 6, 14, 11);
	REG(8) = 100000000;
	REG(0x80) = 3;
	REG(0x1c) = BIT(10);
	REG(0x68) = BIT(8) | BIT(9);
	assert(!probe() && driver->measurement == REG(0x68));
	assert(divs[8] == 9999999 && divs[9] == 9999999);
	struct device_attribute *a = &driver->channels[8].prescaler_attr;
	assert(a->show(d, a, buf) == 9 && !strcmp(buf, "10000000\n"));
	assert(!edge(0, 6, 1) && !edge(9, 2, 1));
	assert(edge(8, 6, 1) == -EOPNOTSUPP && edge(9, 4, 1) == -EOPNOTSUPP);
	assert(a->store(d, a, "0", 1) == -EINVAL);
	assert(a->store(d, a, "1\0x", 3) == -EINVAL);
	assert(a->store(d, a, "10000\n", 6) == 6);
	assert(a->show(d, a, buf) == 6 && !strcmp(buf, "10000\n"));
	assert(!edge(8, 2, 1));
	assert(a->store(d, a, "1", 1) == -EBUSY);
	assert(!edge(8, 2, 0));
	idle_delay = 2;
	assert(a->store(d, a, "1", 1) == -ETIMEDOUT);
	assert(divs[8] == 9999 && divs[9] == 9999999);
	assert(a->store(d, a, "1", 1) == 1 && !divs[8]);
	wrong_div = 1;
	assert(a->store(d, a, "10000000", 8) == -EIO);
	assert(driver->enabled == (BIT(0) | BIT(9)));
	agree();
	unwind();
}

#include "pci_host.h"

int main(void)
{
	measurement();
	pci_cases();
	source();
	providers();
	lifetime();
	discovery();
	tables();
	late_completion(true);
	late_completion(false);
	service();
	output();
	cycles();
	cross();
	puts("driver lifecycle and bus checks passed");
}
