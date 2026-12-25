// SPDX-License-Identifier: GPL-2.0
/* The search for what brings on the CPU hang (issues.md 13): a core stands for good at the first store after a fence that
 * waits for its writes. One pattern of stores, fences and atomics at a time, over and over on the CPUs of `cpus`, with the
 * interrupts off for a ms at a time; a timer on another CPU (`watch`) looks whether they go on. A stop: a report on the
 * console, `hold` s later a panic, so that the card restarts; it keeps the console (ramoops) most times only, so read
 * /dev/kmsg over the network meanwhile. Without a stop insmod comes back after
 * `secs`, the counts in the kernel's log; then rmmod. (An error at the end instead would make BusyBox' insmod run it twice.)
 *
 *   insmod tz_pat.ko pat=1 secs=60; rmmod tz_pat
 *   pat 1  quiet, then a burst of 32 stores to lines of its own, the fence, a store
 *   pat 2  the burst to the same lines from all the CPUs
 *   pat 3  as 2, under a lock (half the times one for all, half one of its own), as an interrupt takes the timers' lock
 *   pat 4  as 1, and the timer set through the firmware (an ecall, a device write) between the burst and the fence
 *   pat 5  as 4, but an ecall that writes no device (the SBI version asked)
 *   pat 6  as 4, but `dev` device writes from here, no ecall: a PLIC source's priority, unused, its own value written back
 *   pat 7  as 4, but the firmware sends this CPU an interrupt of its own (another device register written by an ecall)
 *   pat 8  as 4, but the timer's compare register written from here, no ecall (only where the CPU lets Linux do so):
 *          how 0  low = ffffffff, high, low right after each other, as OpenSBI does    1  the same, `pause` turns of an
 *          empty loop between them    2  fence iorw,iorw between them    3  each read back    4  the low word only
 *          5  high, low    What Linux had set there is put back the same way at the end of each ms.
 *   pat 9  as 4, but an ecall that clears another interrupt in mip and writes no device (the old clear_ipi)
 *   pat 10 the stores of pat 8 (how), then the ecall of pat 9
 *   before, gap   turns of an empty loop right before and right after the ecall (pat 4)
 *   fence 0  fence w,w    1  fence rw,rw    2  fence rw,w    3  none
 *   mark 1   a store between the ecall or device writes and the fence, to see whether the CPU came back from them
 *   stores 0 without the 32 stores
 */
#include <linux/module.h>
#include <linux/kthread.h>
#include <linux/hrtimer.h>
#include <linux/delay.h>
#include <linux/slab.h>
#include <linux/spinlock.h>
#include <linux/timex.h>
#include <linux/io.h>
#include <linux/uaccess.h>

static uint pat = 1, secs = 60, cpus = 0xe, watch, fence, quiet = 4000, noise = 4, fake, mark, stores = 1, dev = 3, hold = 3, how, pause = 100, before, gap, clint = 0xf8b00000, plic = 0xf8c00000, source = 31;
module_param(pat, uint, 0444); module_param(secs, uint, 0444); module_param(mark, uint, 0444); module_param(stores, uint, 0444);
module_param(dev, uint, 0444); module_param(hold, uint, 0444); module_param(how, uint, 0444);
module_param(pause, uint, 0444); module_param(before, uint, 0444); module_param(gap, uint, 0444); module_param(clint, uint, 0444); module_param(plic, uint, 0444); module_param(source, uint, 0444); module_param(cpus, uint, 0444); module_param(watch, uint, 0444);
module_param(fence, uint, 0444); module_param(quiet, uint, 0444); /* the longest quiet, turns of an empty loop */
module_param(noise, uint, 0444); /* in 1 of so many rounds stores and loads over 64 kB instead of the quiet; 0: never */
module_param(fake, uint, 0444);  /* a check of the watcher: CPU `fake` stops by itself after 20000 rounds */

#define NOISE_WORDS 16384u
struct work {
	u32 start ____cacheline_aligned;	/* the round, stored before the burst */
	u32 burst[32] ____cacheline_aligned;
	u32 mark ____cacheline_aligned;		/* the round, stored before the fence (mark=1) */
	u32 after ____cacheline_aligned;	/* the round, stored after the fence */
	arch_spinlock_t own ____cacheline_aligned;
	u32 seen, still; struct task_struct *t; u32 *mem;
} ____cacheline_aligned;
static struct work *w;
static struct shared { u32 burst[32] ____cacheline_aligned; arch_spinlock_t all ____cacheline_aligned; } ____cacheline_aligned *sh;
static struct hrtimer look;
static bool stop, reported;
static u32 __iomem *timers;	/* the CLINT's compare registers, two words for each hart */
static void __iomem *prio; static u32 prio_value;

static __always_inline void set_timer(u64 at)
{
	register unsigned long a0 asm("a0") = (u32)at, a1 asm("a1") = at >> 32, a6 asm("a6") = 0, a7 asm("a7") = 0x54494D45;

	asm volatile("ecall" : "+r"(a0), "+r"(a1) : "r"(a6), "r"(a7) : "memory");
}
static __always_inline void ask_version(void)
{
	register unsigned long a0 asm("a0") = 0, a1 asm("a1") = 0, a6 asm("a6") = 0, a7 asm("a7") = 0x10;

	asm volatile("ecall" : "+r"(a0), "+r"(a1) : "r"(a6), "r"(a7) : "memory");
}
static __always_inline void ipi_self(int hart)
{
	register unsigned long a0 asm("a0") = 1ul << hart, a1 asm("a1") = 0, a6 asm("a6") = 0, a7 asm("a7") = 0x735049;

	asm volatile("ecall" : "+r"(a0), "+r"(a1) : "r"(a6), "r"(a7) : "memory");
}
static __always_inline void timer_direct(u32 __iomem *c, u64 at)
{
	u32 lo = at, hi = at >> 32, x, k;

#define PAUSE "mv %1, %6\n1: addi %1, %1, -1\nbnez %1, 1b\n"
#define DIRECT(a, b) asm volatile("sw %3, 0(%2)\n" a "sw %4, 4(%2)\n" a "sw %5, 0(%2)\n" b \
		: "=&r"(x), "=&r"(k) : "r"(c), "r"(-1), "r"(hi), "r"(lo), "r"(pause) : "memory")
	switch (how) {
	case 0: DIRECT("", ""); break;
	case 1: DIRECT(PAUSE, ""); break;
	case 2: DIRECT("fence iorw,iorw\n", ""); break;
	case 3: DIRECT("lw %0, 0(%2)\n", "lw %0, 0(%2)\n"); break;
	case 4: asm volatile("sw %1, 0(%0)" : : "r"(c), "r"(lo) : "memory"); break;
	case 5: asm volatile("sw %2, 4(%0)\nsw %1, 0(%0)" : : "r"(c), "r"(lo), "r"(hi) : "memory"); break;
	}
}
static __always_inline void burst(u32 *b, u32 v)
{
	asm volatile(".set i, 0\n.rept 32\nsw %1, i(%0)\n.set i, i + 4\n.endr" : : "r"(b), "r"(v) : "memory");
}
static __always_inline void fenced_store(u32 *p, u32 v)
{
	if (fence == 0)
		asm volatile("fence w,w\nsw %1, 0(%0)" : : "r"(p), "r"(v) : "memory");
	else if (fence == 1)
		asm volatile("fence rw,rw\nsw %1, 0(%0)" : : "r"(p), "r"(v) : "memory");
	else if (fence == 3)
		asm volatile("sw %1, 0(%0)" : : "r"(p), "r"(v) : "memory");
	else
		asm volatile("fence rw,w\nsw %1, 0(%0)" : : "r"(p), "r"(v) : "memory");
}

/* the interrupt between CPUs taken back: one of Linux' own may be lost, so the CPU sends itself one at the end of the ms */
static __always_inline void clear_ipi(void)
{
	register unsigned long a0 asm("a0") = 0, a1 asm("a1") = 0, a7 asm("a7") = 3;

	asm volatile("ecall" : "+r"(a0), "+r"(a1) : "r"(a7) : "memory");
}
static __always_inline void turns(u32 k)
{
	if (k)
		asm volatile("1: addi %0, %0, -1\nbnez %0, 1b" : "+r"(k));
}

static int run(void *arg)
{
	struct work *me = arg; int cpu = me - w, hart = cpuid_to_hartid_map(cpu); u32 n = 0, r = 0x9e3779b9u * (cpu + 1);

	while (!READ_ONCE(stop)) {
		unsigned long flags; u64 end, linux_at = 0; u32 __iomem *c = timers + 2 * hart;

		local_irq_save(flags);
		if (pat == 8 || pat == 10)
			linux_at = (u64)readl_relaxed(c + 1) << 32 | readl_relaxed(c);
		end = get_cycles64() + 200000;	/* 1 ms */
		do {
			arch_spinlock_t *l; u32 k;

			r ^= r << 13; r ^= r >> 17; r ^= r << 5; n++;
			if (noise && r % noise == 0) {
				for (k = 0; k < 32; k++) {
					u32 a = (r + k * 1031u) % NOISE_WORDS;

					if (k & 1) WRITE_ONCE(me->mem[a], r); else (void)READ_ONCE(me->mem[a]);
				}
			} else if (quiet) {
				k = (r >> 4) % quiet + 1;
				asm volatile("1: addi %0, %0, -1\nbnez %0, 1b" : "+r"(k));
			}
			if (fake == cpu && fake && n > 20000)
				for (;;) cpu_relax();
			WRITE_ONCE(me->start, n);
			switch (pat) {
			case 1:
				burst(me->burst, n); fenced_store(&me->after, n); break;
			case 2:
				burst(sh->burst, n << 2 | cpu); fenced_store(&me->after, n); break;
			case 3:
				l = r & 0x10000 ? &sh->all : &me->own;
				arch_spin_lock(l);
				burst(r & 0x20000 ? sh->burst : me->burst, n << 2 | cpu); fenced_store(&me->after, n);
				arch_spin_unlock(l); break;
			case 4: case 5: case 6: case 7: case 8: case 9: case 10:
				if (stores) burst(me->burst, n);
				if (pat == 4) { turns(before); set_timer(get_cycles64() + 400000); turns(gap); }
				else if (pat == 5) ask_version();
				else if (pat == 7) ipi_self(hart);
				else if (pat == 8) timer_direct(c, get_cycles64() + 400000);
				else if (pat == 9) clear_ipi();
				else if (pat == 10) { timer_direct(c, get_cycles64() + 400000); clear_ipi(); }
				else for (k = 0; k < dev; k++) writel_relaxed(prio_value, prio);
				if (mark) WRITE_ONCE(me->mark, n);
				fenced_store(&me->after, n); break;
			}
		} while (get_cycles64() < end);
		if (pat == 4)
			set_timer(get_cycles64());	/* an interrupt at once, in which Linux sets its own next time again */
		if (pat == 8 || pat == 10)
			timer_direct(c, linux_at);
		if (pat >= 9)
			ipi_self(hart);
		local_irq_restore(flags);
		cond_resched();
	}
	while (!kthread_should_stop())
		msleep(1);
	return 0;
}

static enum hrtimer_restart looking(struct hrtimer *t)
{
	int cpu; u32 stuck = 0; static u32 looks;

	looks++;
	for_each_online_cpu(cpu) {
		u32 a;

		if (!(cpus & BIT(cpu)) || READ_ONCE(stop)) continue;
		a = READ_ONCE(w[cpu].after);
		if (a != w[cpu].seen) { w[cpu].seen = a; w[cpu].still = 0; }
		else if (++w[cpu].still >= 10) stuck |= BIT(cpu);
		if (w[cpu].still == 2) pr_emerg("tz_pat: CPU %d has not moved for 0.2 s, look %u\n", cpu, looks);
	}
	if (stuck && !reported) {
		reported = true;
		pr_emerg("tz_pat: STOPPED pat %u how %u fence %u mark %u stores %u cpus %x after %u.%u s: CPUs %x\n", pat, how, fence, mark, stores, cpus, looks / 10, looks % 10, stuck);
		for_each_online_cpu(cpu) {
			struct work *x = &w[cpu]; int k, same = 0;

			if (!(cpus & BIT(cpu))) continue;
			for (k = 0; k < 32; k++) same += READ_ONCE(x->burst[k]) == READ_ONCE(x->burst[0]);
			pr_emerg("tz_pat: CPU %d start %u mark %u after %u burst first %u last %u (%d the same) lock %08x, still %u looks\n", cpu,
				 READ_ONCE(x->start), READ_ONCE(x->mark), READ_ONCE(x->after), READ_ONCE(x->burst[0]), READ_ONCE(x->burst[31]), same,
				 *(u32 *)&x->own, x->still);
		}
		pr_emerg("tz_pat: shared burst first %x last %x, lock %08x\n", READ_ONCE(sh->burst[0]), READ_ONCE(sh->burst[31]), *(u32 *)&sh->all);
		pr_emerg("tz_pat: END of the report\n");
	}
	if (reported && !hold--)
		panic("tz_pat: a CPU stands");
	hrtimer_forward_now(t, ms_to_ktime(100));
	return HRTIMER_RESTART;
}
static noinline bool may_write(u32 *p, u32 v)
{
	pagefault_disable();
	__put_kernel_nofault(p, &v, u32, closed);
	pagefault_enable();
	return true;
closed:
	pagefault_enable();
	return false;
}
/* does a store from here reach the timer? Its interrupt far away by the firmware, then at once by a store of our own: comes it? */
static void reaches(void *u)
{
	int k, hart = cpuid_to_hartid_map(smp_processor_id()); unsigned long flags; bool before, after = false;

	local_irq_save(flags);
	set_timer(get_cycles64() + 200000000);
	before = csr_read(CSR_IP) & IE_TIE;
	timer_direct(timers + 2 * hart, get_cycles64());
	for (k = 0; k < 2000 && !after; k++)
		after = csr_read(CSR_IP) & IE_TIE;
	set_timer(get_cycles64());
	local_irq_restore(flags);
	pr_info("tz_pat: hart %d: the timer's interrupt %d before, %d after a direct store (%d looks)\n", hart, before, after, k);
}
static void look_on(void *u) { hrtimer_start(&look, ms_to_ktime(100), HRTIMER_MODE_REL_PINNED_HARD); }

static int __init pat_init(void)
{
	int cpu, r = 0;

	if (pat < 1 || pat > 10 || how > 5 || !pause || (cpus & BIT(watch)) || !cpu_online(watch))
		return -EINVAL;
	w = kcalloc(nr_cpu_ids, sizeof(*w), GFP_KERNEL); sh = kzalloc(sizeof(*sh), GFP_KERNEL);
	if (pat == 6) {
		prio = ioremap(plic + 4 * source, 4);
		if (prio) prio_value = readl(prio);
	}
	if (pat == 8 || pat == 10) {
		u32 lo, hi; int hart = cpuid_to_hartid_map(__ffs(cpus));

		/* allowed? The high word read, and the same written again */
		timers = ioremap(clint + 0x4000, 0x20);
		if (!timers || copy_from_kernel_nofault(&hi, (void __force *)(timers + 2 * hart + 1), 4) ||
		    copy_from_kernel_nofault(&lo, (void __force *)(timers + 2 * hart), 4) ||
		    !may_write((u32 __force *)(timers + 2 * hart + 1), hi)) {
			pr_info("tz_pat: the timer's registers are closed to Linux here\n");
			if (timers) iounmap(timers);
			kfree(w); kfree(sh);
			return -EACCES;
		}
		pr_info("tz_pat: how %u pause %u, hart %d's compare register %08x%08x, the time %016llx\n", how, pause, hart, hi, lo, get_cycles64());
	}
	if (pat == 8 || pat == 10)
		smp_call_function_single(watch, reaches, NULL, 1);
	if (!w || !sh || (pat == 6 && !prio)) { kfree(w); kfree(sh); return -ENOMEM; }
	if (((unsigned long)w | (unsigned long)sh) & (L1_CACHE_BYTES - 1))
		pr_warn("tz_pat: not on the cache's lines: %px %px\n", w, sh);
	for_each_online_cpu(cpu) {
		if (!(cpus & BIT(cpu))) continue;
		w[cpu].mem = kcalloc(NOISE_WORDS, 4, GFP_KERNEL);
		w[cpu].t = w[cpu].mem ? kthread_create(run, &w[cpu], "tz_pat/%d", cpu) : ERR_PTR(-ENOMEM);
		if (IS_ERR(w[cpu].t)) { w[cpu].t = NULL; r = -ENOMEM; goto out; }
		kthread_bind(w[cpu].t, cpu);
	}
	if (pat == 6) pr_info("tz_pat: %u writes of %u to the priority of source %u\n", dev, prio_value, source);
	hold *= 10;	/* looks */
	if (before || gap) pr_info("tz_pat: before %u gap %u\n", before, gap);
	pr_info("tz_pat: pat %u fence %u cpus %x quiet %u noise %u, %u s\n", pat, fence, cpus, quiet, noise, secs);
	hrtimer_setup(&look, looking, CLOCK_MONOTONIC, HRTIMER_MODE_REL_PINNED_HARD);
	for_each_online_cpu(cpu) if (w[cpu].t) wake_up_process(w[cpu].t);
	smp_call_function_single(watch, look_on, NULL, 1);
	msleep(secs * 1000);
	WRITE_ONCE(stop, true);
	hrtimer_cancel(&look);
out:
	WRITE_ONCE(stop, true);
	for_each_online_cpu(cpu) {
		if (w[cpu].t) {
			wake_up_process(w[cpu].t); kthread_stop(w[cpu].t);
			pr_info("tz_pat: CPU %d %u rounds\n", cpu, w[cpu].after);
		}
		kfree(w[cpu].mem);
	}
	if (!r) pr_info("tz_pat: pat %u how %u fence %u DONE, no stop in %u s\n", pat, how, fence, secs);
	if (prio) iounmap(prio);
	if (timers) iounmap(timers);
	kfree(w); kfree(sh);
	return r;
}
static void __exit pat_exit(void) { }
module_init(pat_init);
module_exit(pat_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Tz100 diagnostic: patterns of stores, fences and atomics that may stop a core");
