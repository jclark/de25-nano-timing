// SPDX-License-Identifier: GPL-2.0-only
/* Linux boundary for the production translation units. */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <ctype.h>
#include <linux/ptp_clock.h>
#undef PTP_TIMESTAMP_FRAC
#ifdef FRACTIONAL
#define PTP_TIMESTAMP_FRAC (1 << 5)
#endif
_Static_assert(sizeof(long) == 8 && sizeof(void *) == 8 && sizeof(int) == 4, "LP64 required");

typedef unsigned char u8;
typedef unsigned int u32;
typedef int s32;
typedef unsigned long long u64;
typedef long long s64;
typedef s64 ktime_t;
typedef long ssize_t;
typedef int irqreturn_t;
typedef int spinlock_t;
struct mutex { int held; };
#define __iomem
#define noinline_for_stack __attribute__((noinline))
#define BIT(i) (1UL << (i))
#define GENMASK(h,l) ((~0UL << (l)) & (~0UL >> (63-(h))))
#define FIELD_MAX(m) ((m) >> __builtin_ctzl(m))
#define FIELD_GET(m,v) (((m) & (v)) >> __builtin_ctzl(m))
#define FIELD_PREP(m,v) (((unsigned long)(v) << __builtin_ctzl(m)) & (m))
#define container_of(p,t,m) ((t *)((char *)(p) - offsetof(t,m)))
#define lower_32_bits(v) ((u32)(v))
#define upper_32_bits(v) ((u32)((v) >> 32))
#define U64_MAX (~0ULL)
#define KTIME_MAX ((s64)(U64_MAX >> 1))
#define S64_MIN (-KTIME_MAX - 1)
#define KTIME_SEC_MAX (KTIME_MAX/NSEC_PER_SEC)
#define NSEC_PER_SEC 1000000000L
#define NSEC_PER_MSEC 1000000L
#define NSEC_PER_USEC 1000L
#define max(x,y) ({ __typeof__(x) mx = (x); __typeof__(y) my = (y); mx > my ? mx : my; })
#define min(x,y) ((x) < (y) ? (x) : (y))
#define max_t(t,x,y) max((t)(x),(t)(y))
#define DIV_ROUND_UP(x,y) (((x)+(y)-1)/(y))
#define DIV_ROUND_CLOSEST_ULL(x,y) (((x)+(y)/2)/(y))
#define DIV64_U64_ROUND_UP(x,y) DIV_ROUND_UP(x,y)
#define div64_u64(x,y) ((x)/(y))
#define div_u64(x,y) ((x)/(y))
static u64 div64_u64_rem(u64 a, u64 b, u64 *p) { *p = a%b; return a/b; }
#define mul_u64_add_u64_div_u64(x,y,a,d) ((u64)(((unsigned __int128)(x)*(y)+(a))/(d)))
#define mul_u64_u64_div_u64(x,y,d) mul_u64_add_u64_div_u64(x,y,0,d)
#define mul_u64_u64_div_u64_roundup(x,y,d) mul_u64_add_u64_div_u64(x,y,(d)-1,d)
static u64 adjust_by_scaled_ppm(u64 x, long ppm)
{
	u64 diff = mul_u64_u64_div_u64(x, ppm < 0 ? -ppm : ppm, 65536000000ULL);
	return ppm < 0 ? x - diff : x + diff;
}

#define IRQ_NONE 0
#define IRQ_HANDLED 1
#define PTP_CLK_REQ_EXTTS 0
#define PTP_CLK_REQ_PEROUT 1
#define PTP_CLOCK_EXTTS 1
#define CSID_ARM_ARCH_COUNTER 1
#define HZ 250
#define PAGE_SIZE 4096UL
typedef u64 resource_size_t;
struct module { int refs; };
static struct module platform_module;
#define EXPORT_SYMBOL_GPL(sym)
#define GFP_KERNEL 0
#define MODULE_DESCRIPTION(x)
#define MODULE_LICENSE(x)
#define MODULE_DEVICE_TABLE(t,x)
#define MODULE_PARM_DESC(x,y)
#define module_param(x,y,z)
#define module_platform_driver(x)
struct timespec64 { s64 tv_sec; long tv_nsec; };
#define timespec64_valid_strict(t) ((u64)(t)->tv_sec < KTIME_SEC_MAX && (u64)(t)->tv_nsec < NSEC_PER_SEC)
#define timespec64_to_ns(t) ((t)->tv_sec * NSEC_PER_SEC + (t)->tv_nsec)
#ifdef __CPROVER__
static u64 converted;
#define ns_to_timespec64(n) (converted = (n), (struct timespec64){})
#else
#define ns_to_timespec64(n) ((struct timespec64){ (n)/NSEC_PER_SEC, (n)%NSEC_PER_SEC })
#endif
#define ns_to_ktime(n) ((ktime_t)(n))
struct system_counterval_t { u64 cycles; int cs_id; };
struct system_time_snapshot { int id; };
struct system_device_crosststamp { int clock_id; ktime_t device; struct system_counterval_t system; };
struct ptp_system_timestamp { int stage; };
struct ptp_clock { int live; };
struct ptp_clock_request {
	int type;
	union { struct ptp_extts_request extts; struct ptp_perout_request perout; };
};
struct ptp_clock_event {
	int type, index;
	u64 timestamp;
#ifdef PTP_TIMESTAMP_FRAC
	s32 timestamp_frac;
#endif
};
struct ptp_clock_info {
	struct module *owner;
	const char *name;
	int max_adj, n_ext_ts, n_per_out;
	unsigned supported_extts_flags, supported_perout_flags;
	int (*adjfine)(struct ptp_clock_info *, long);
	int (*adjtime)(struct ptp_clock_info *, s64);
	int (*settime64)(struct ptp_clock_info *, const struct timespec64 *);
	int (*gettimex64)(struct ptp_clock_info *, struct timespec64 *, struct ptp_system_timestamp *);
	int (*enable)(struct ptp_clock_info *, struct ptp_clock_request *, int);
	int (*getcrosststamp)(struct ptp_clock_info *, struct system_device_crosststamp *);
	int (*getcyclesx64)(struct ptp_clock_info *, struct timespec64 *, struct ptp_system_timestamp *);
	int (*getcrosscycles)(struct ptp_clock_info *, struct system_device_crosststamp *);
};

struct device_node { int refs; };
struct device { void *data; struct device_node *of_node; };
struct platform_device { struct device dev; };
struct resource { unsigned size; };
struct of_device_id { const char *compatible; };
struct platform_driver {
	int (*probe)(struct platform_device *);
	void (*shutdown)(struct platform_device *);
	struct { const char *name; const struct of_device_id *of_match_table; } driver;
};
struct attribute { const char *name; int mode; };
struct attribute_group { const char *name; struct attribute **attrs; };
struct device_attribute {
	struct attribute attr;
	ssize_t (*show)(struct device *, struct device_attribute *, char *);
	ssize_t (*store)(struct device *, struct device_attribute *, const char *, size_t);
};
struct work_struct { void (*fn)(struct work_struct *); };
struct delayed_work { struct work_struct work; int pending; };
struct clk { int refs, on; };
struct reset_control { int refs, asserted; };
#define to_delayed_work(w) container_of(w,struct delayed_work,work)
#define INIT_DELAYED_WORK(w,f) ((w)->work.fn = (f))
#define dev_set_drvdata(d,m) ((d)->data = (m))
#define dev_get_drvdata(d) ((d)->data)
#define resource_size(r) ((r)->size)
#define dev_name(dev) "mctc"
#define DEVICE_ATTR_RW(n) struct device_attribute dev_attr_##n = { { #n, 0644 }, n##_show, n##_store }
#define sysfs_emit(buf, ...) sysfs_emit_at(buf, 0, __VA_ARGS__)
#define sysfs_attr_init(a) ((void)(a))
#define IS_ERR(p) ((uintptr_t)(p) >= (uintptr_t)-4095L)
#define PTR_ERR(p) ((long)(p))
#define ERR_PTR(e) ((void *)(long)(e))

static int locked;
static void acquire(int *p) { assert(!locked && !*p); *p = locked = 1; }
static void release(int *p) { assert(locked && *p); *p = locked = 0; }
#define spin_lock_init(p) (*(p) = 0)
#define spin_lock(p) acquire(p)
#define spin_unlock(p) release(p)
#define spin_lock_irqsave(p,f) do { (f) = 0; spin_lock(p); } while (0)
#define spin_unlock_irqrestore(p,f) do { (void)(f); spin_unlock(p); } while (0)
#define take_spinlock_irqsave(p) (acquire(p), (p))
#define take_mutex(p) (assert(!locked && !(p)->held), (p)->held = 1, &(p)->held)
#ifdef __CPROVER__
/* CBMC ignores cleanup. Use normal loop exit for scoped guards.
 * Jobs with early returns must account for cleanup at the call boundary. */
#define guard(kind) int *guarded = take_##kind
#define scoped_guard(kind,p) for (int *g = take_##kind(p); g; release(g), g = NULL)
#define __free(kind)
#else
static void unlock_spinlock_irqsave(int **p) { release(*p); }
static void unlock_mutex(int **p) { assert(!locked && **p); **p = 0; }
static void put_node(struct device_node **p) { if (*p) (*p)->refs--; }
#define guard(kind) int *guarded __attribute__((cleanup(unlock_##kind))) = take_##kind
#define scoped_guard(kind,p) for (int once = 1; once; once = 0) for (int *g __attribute__((cleanup(unlock_##kind))) = take_##kind(p); once; once = 0)
#define __free(kind) __attribute__((cleanup(put_node)))
#endif

u32 readl(void *);
void writel(u32, void *);
#define poll_once(addr,val,cond) ({ (val) = readl(addr); (cond) ? 0 : -ETIMEDOUT; })
#ifdef __CPROVER__
#define poll_atomic poll_once
#else
/* A second read, so that a host case can delay the reply. */
#define poll_atomic(addr,val,cond) \
	({ int late = poll_once(addr,val,cond); late ? poll_once(addr,val,cond) : 0; })
#endif
#define readl_poll_timeout_atomic(addr,val,cond,d,t) \
	({ assert(locked && (d) && (t)); poll_atomic(addr,val,cond); })
#define readl_poll_timeout(addr,val,cond,d,t) \
	({ assert(!locked && (d) && (t)); poll_once(addr,val,cond); })
void diagnostic(const char *, ...) __attribute__((format(printf, 1, 2)));
#define dev_err(dev,...) ((void)(dev), diagnostic(__VA_ARGS__))
#define dev_warn dev_err
#define dev_info dev_err
#define dev_warn_ratelimited dev_err
#define dev_err_ratelimited dev_err
#define dev_err_probe(dev,e,...) ((void)(dev), diagnostic(__VA_ARGS__), (e))
#define ptp_read_system_prets(p) do { if (p) (p)->stage = 1; } while (0)
#define ptp_read_system_postts(p) do { if (p) (p)->stage = 2; } while (0)
void ptp_clock_event(struct ptp_clock *, struct ptp_clock_event *);
int get_device_system_crosststamp(int (*)(ktime_t *, struct system_counterval_t *, void *),
				  void *, struct system_time_snapshot *, struct system_device_crosststamp *);
void ktime_get_snapshot_id(int, struct system_time_snapshot *);
u64 ktime_get_real_ns(void);
#define ptp_clock_index(ptp) 0
struct ptp_clock *ptp_clock_register(struct ptp_clock_info *, struct device *);
void ptp_clock_unregister(struct ptp_clock *);
int platform_get_irq(struct platform_device *, int);
int devm_request_irq(struct device *, int, irqreturn_t (*)(int, void *), int, const char *, void *);
int devm_add_action_or_reset(struct device *, void (*)(void *), void *);
int devm_device_add_group(struct device *, const struct attribute_group *);
void schedule_delayed_work(struct delayed_work *, int);
void cancel_delayed_work_sync(struct delayed_work *);
void *devm_kcalloc(struct device *, size_t, size_t, int);
#define devm_kzalloc(d,n,f) devm_kcalloc(d,1,n,f)
char *devm_kasprintf(struct device *, int, const char *, unsigned);
void *devm_platform_get_and_ioremap_resource(struct platform_device *, int, struct resource **);
int sysfs_emit_at(char *, int, const char *, ...);
bool sysfs_streq(const char *, const char *);
u64 arch_timer_read_counter(void);
void udelay(unsigned);
void fsleep(unsigned);
void clk_disable_unprepare(struct clk *);
void clk_put(struct clk *);
int clk_prepare_enable(struct clk *);
struct clk *of_clk_get_by_name(struct device_node *, const char *);
int reset_control_assert(struct reset_control *);
int reset_control_deassert(struct reset_control *);
void reset_control_put(struct reset_control *);
struct reset_control *of_reset_control_array_get_exclusive(struct device_node *);
struct device_node *of_parse_phandle(struct device_node *, const char *, int);
bool of_device_is_available(struct device_node *);
int devm_mutex_init(struct device *, struct mutex *);
int of_address_to_resource(struct device_node *, int, struct resource *);
void *devm_ioremap_resource(struct device *, struct resource *);
void of_property_read_u32(struct device_node *, const char *, u32 *);

#ifdef __CPROVER__
struct mctc_irq_control;
static void set_enabled(struct mctc_irq_control *, bool);
#endif
#define KERNEL_VERSION(x,y,z) (((x) << 16) | ((y) << 8) | (z))
#define LINUX_VERSION_CODE KERNEL_VERSION(7,4,0)
#include "mctc_main.c"
#define THIS_MODULE (&platform_module)
#include "mctc_platform.c"
#ifdef CONFIG_ARM_ARCH_TIMER
#include "mctc_smtg.c"
#endif
