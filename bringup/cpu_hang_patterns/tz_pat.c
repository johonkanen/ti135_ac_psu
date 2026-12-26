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
 *   pat 11 the loads and stores of the firmware's call done from here, the trap's 32 registers and the functions' frames in
 *          a buffer, the three stores to the timer among them. how 0 only these  1 and `csrc sip`  2 `csrs sie`  3 both
 *   pat 12 the ecall that sets the timer, with the RUNNING firmware changed in the memory for the run (no flash; put back at
 *          the end, and gone with a restart): the one call of sbi_timer_event_start goes to code in the free space after
 *          the firmware's .text, and that does something else only for an ecall from here (a mark in a2), not for Linux' own.
 *          Only the card's OpenSBI 1.7 (Buildroot's and Yocto's have the same .text there); any other word: refused.
 *          how 0  the firmware's own function    1  it between two fence iorw,iorw    2  a fence before it    3  one after it
 *          4  nothing    5  csrc mip (STIP), csrs mie (MTIE)    6  csrc mip    7  csrs mie    8  the three stores
 *          9  stores, csrc mip    10  stores, csrs mie    11  stores, csrc mip, csrs mie (as the firmware, without its frames)
 *          12  csrc mip, csrs mie, stores    13  stores, fence iorw,iorw, csrc mip, csrs mie
 *   pat 13 no pattern: the firmware changed as for pat 12, how 1, 2 or 3, but for every such call, Linux' own too, until rmmod
 *   pat 14 hang.S: the same as plain assembly, how 0 to 9 the whole and parts of it, 10 to 23 so many
 *          stores before or behind one to the timer, the fence and the store after it included
 *   before, gap   turns of an empty loop right before and right after the ecall (pat 4)
 *   pre 1    pat 4 and 11: a fence iorw,iorw from here right before the ecall (before all the stores and loads of pat 11)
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
#include <asm/cacheflush.h>

static uint pat = 1, secs = 60, cpus = 0xe, watch, fence, quiet = 4000, noise = 4, fake, mark, stores = 1, dev = 3, hold = 3, how, pause = 100, before, gap, pre, clint = 0xf8b00000, plic = 0xf8c00000, source = 31;
module_param(pat, uint, 0444); module_param(secs, uint, 0444); module_param(mark, uint, 0444); module_param(stores, uint, 0444);
module_param(dev, uint, 0444); module_param(hold, uint, 0444); module_param(how, uint, 0444);
module_param(pause, uint, 0444); module_param(before, uint, 0444); module_param(gap, uint, 0444); module_param(pre, uint, 0444); module_param(clint, uint, 0444); module_param(plic, uint, 0444); module_param(source, uint, 0444); module_param(cpus, uint, 0444); module_param(watch, uint, 0444);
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
	u32 frame[128] ____cacheline_aligned;	/* pat 11, 14 */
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
/* pat 12: the ecall with the mark and the variant in a2 */
#define MARK 0x545a0000
static __always_inline void set_timer_how(u64 at)
{
	register unsigned long a0 asm("a0") = (u32)at, a1 asm("a1") = at >> 32, a2 asm("a2") = MARK | how, a6 asm("a6") = 0, a7 asm("a7") = 0x54494D45;

	asm volatile("ecall" : "+r"(a0), "+r"(a1) : "r"(a2), "r"(a6), "r"(a7) : "memory");
}
static __always_inline void timer_put(u32 __iomem *c, u64 at)
{
	asm volatile("sw %1, 0(%0)\nsw %2, 4(%0)\nsw %3, 0(%0)" : : "r"(c), "r"(-1), "r"((u32)(at >> 32)), "r"((u32)at) : "memory");
}
/* what stands in the firmware's free space for pat 12: a0, a1 the time, a2 the trap's registers, called from
 * sbi_ecall_time_handler in place of sbi_timer_event_start; M mode, its interrupts off */
#define FW 0x02000000
#define FW_START 0x7bd0		/* sbi_timer_event_start */
#define FW_CALL 0xcd48		/* the jal to it in sbi_ecall_time_handler */
#define FW_FREE 0x18c00		/* to 0x19000, zeros */
extern const u32 tz_cave[], tz_cave_all[], tz_cave_end[];	/* at tz_cave_all: the variant for a call without the mark, 0 */
asm(".pushsection .rodata\n.balign 4\n.option push\n.option norvc\n.option norelax\n"
    ".macro tzv n\nli t2, \\n\nbne t0, t2, 9f\n.endm\n"
    ".macro tz_stores\ncsrr t3, mhartid\nslli t3, t3, 3\nli t4, 0xf8b04000\nadd t3, t3, t4\nli t5, -1\nsw t5, 0(t3)\nsw a1, 4(t3)\nsw a0, 0(t3)\n.endm\n"
    ".macro tz_mip\nli a5, 32\ncsrc mip, a5\n.endm\n.macro tz_mie\nli a5, 128\ncsrs mie, a5\n.endm\n"
    ".macro tz_call\naddi sp, sp, -16\nsw ra, 12(sp)\nli t1, 0x02007bd0\njalr ra, 0(t1)\nlw ra, 12(sp)\naddi sp, sp, 16\n.endm\n"
    "tz_cave:\nlw t0, 48(a2)\nsrli t1, t0, 16\nli t2, 0x545a\nbeq t1, t2, 8f\ntz_cave_all: li t0, 0\nj 8f\n"
    "7: li t1, 0x02007bd0\njr t1\n"
    "8: andi t0, t0, 0xff\nbeqz t0, 7b\n"
    "tzv 1\nfence iorw, iorw\ntz_call\nfence iorw, iorw\nret\n9:\n"
    "tzv 2\nfence iorw, iorw\nli t1, 0x02007bd0\njr t1\n9:\n"
    "tzv 3\ntz_call\nfence iorw, iorw\nret\n9:\n"
    "tzv 4\nret\n9:\n"
    "tzv 5\ntz_mip\ntz_mie\nret\n9:\n"
    "tzv 6\ntz_mip\nret\n9:\n"
    "tzv 7\ntz_mie\nret\n9:\n"
    "tzv 8\ntz_stores\nret\n9:\n"
    "tzv 9\ntz_stores\ntz_mip\nret\n9:\n"
    "tzv 10\ntz_stores\ntz_mie\nret\n9:\n"
    "tzv 11\ntz_stores\ntz_mip\ntz_mie\nret\n9:\n"
    "tzv 12\ntz_mip\ntz_mie\ntz_stores\nret\n9:\n"
    "tzv 13\ntz_stores\nfence iorw, iorw\ntz_mip\ntz_mie\nret\n9:\n"
    "j 7b\n"
    "tz_cave_end:\n.option pop\n.popsection\n");

/* pat 14 */
asm(".include \"hang.S\"");
typedef void hang_fn(u32 *buffer, u32 __iomem *timer, u32 high, u32 low, u32 round, u32 *after);
hang_fn hang_0, hang_1, hang_2, hang_3, hang_4, hang_5, hang_6, hang_7, hang_8, hang_9, hang_10, hang_11,
	hang_12, hang_13, hang_14, hang_15, hang_16, hang_17, hang_18, hang_19, hang_20, hang_21, hang_22, hang_23, hang_24, hang_25;
static hang_fn * const hangs[] = { hang_0, hang_1, hang_2, hang_3, hang_4, hang_5, hang_6, hang_7, hang_8, hang_9, hang_10, hang_11,
	hang_12, hang_13, hang_14, hang_15, hang_16, hang_17, hang_18, hang_19, hang_20, hang_21, hang_22, hang_23, hang_24, hang_25 };

/* pat 11: the way of the firmware's call as its code has it (OpenSBI 1.7, _trap_handler to mtimer_time_wr32 and back) */
static __always_inline void as_firmware(u32 *f, u32 __iomem *c, u64 at)
{
	u32 x = at;

#define ST(a, n) ".set i, " #a "\n.rept " #n "\nsw %0, 4*i(%1)\n.set i, i + 1\n.endr\n"
#define LD(a, n) ".set i, " #a "\n.rept " #n "\nlw %0, 4*i(%1)\n.set i, i + 1\n.endr\n"
#define DOWN ST(0, 40) LD(35, 1) ST(40, 5) LD(16, 2) ST(45, 5) LD(10, 2) ST(50, 6) LD(54, 2) ST(56, 2) LD(5, 1) ST(58, 2) \
	"sw %3, 0(%2)\nsw %4, 4(%2)\nsw %5, 0(%2)\n" LD(58, 2) LD(56, 2)
#define UP LD(50, 4) LD(48, 2) LD(45, 3) LD(41, 2) LD(36, 4) LD(0, 34)
#define WAY(csr) asm volatile(DOWN csr UP : "+r"(x) : "r"(f), "r"(c), "r"(-1), "r"((u32)(at >> 32)), "r"((u32)at), "r"(32) : "memory")
	switch (how) {
	case 0: WAY(""); break;
	case 1: WAY("csrci sip, 2\n"); break;
	case 2: WAY("csrs sie, %6\n"); break;
	case 3: WAY("csrci sip, 2\ncsrs sie, %6\n"); break;
	}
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
		if (pat == 12) {
			/* far away for this ms. Had it come already, the firmware has its interrupt off (mie) and Linux has one waiting
			 * that `csrc mip` would lose: let Linux take it first. */
			timer_put(c, get_cycles64() + 400000);
			if (csr_read(CSR_IP) & IE_TIE) { local_irq_restore(flags); cond_resched(); continue; }
		}
		if (pat == 8 || pat == 10 || pat == 11 || pat == 14)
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
			case 14:
				if (stores) burst(me->burst, n);
				{ u64 at = get_cycles64() + 400000; hangs[how](me->frame, c, at >> 32, at, n, &me->after); }
				break;
			case 4: case 5: case 6: case 7: case 8: case 9: case 10: case 11: case 12:
				if (stores) burst(me->burst, n);
				if (pre && (pat == 4 || pat == 11)) asm volatile("fence iorw,iorw" : : : "memory");
				if (pat == 4) { turns(before); set_timer(get_cycles64() + 400000); turns(gap); }
				else if (pat == 5) ask_version();
				else if (pat == 7) ipi_self(hart);
				else if (pat == 8) timer_direct(c, get_cycles64() + 400000);
				else if (pat == 9) clear_ipi();
				else if (pat == 10) { timer_direct(c, get_cycles64() + 400000); clear_ipi(); }
				else if (pat == 11) as_firmware(me->frame, c, get_cycles64() + 400000);
				else if (pat == 12) set_timer_how(get_cycles64() + 400000);
				else for (k = 0; k < dev; k++) writel_relaxed(prio_value, prio);
				if (mark) WRITE_ONCE(me->mark, n);
				fenced_store(&me->after, n); break;
			}
		} while (get_cycles64() < end);
		if (pat == 4)
			set_timer(get_cycles64());	/* an interrupt at once, in which Linux sets its own next time again */
		if (pat == 8 || pat == 10)
			timer_direct(c, linux_at);
		if (pat == 11 || pat == 14)
			timer_put(c, linux_at);
		if (pat == 12 && (how == 6 || how == 9))
			set_timer(get_cycles64());	/* these clear Linux' interrupt and leave the firmware's off: a tick lost for good otherwise */
		else if (pat == 12)
			timer_put(c, get_cycles64());
		if (pat >= 9 && pat <= 11)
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
/* the running firmware changed for pat 12 */
static u32 *fw; static bool changed;
static int change(void)
{
	static const u32 known[][2] = { { FW_CALL, 0xe89fa0ef }, { FW_CALL - 8, 0x02862503 }, { FW_CALL - 4, 0x02c62583 }, { FW_START, 0xff010113 },
		{ 0x7c4c, 0x000780e7 }, { 0x7c54, 0x3447b073 }, { 0x7c5c, 0x3047a073 }, { 0x16e28, 0x00a6a023 }, { 0x16e30, 0x00c7a023 }, { 0x16e34, 0x00b6a023 } };
	u32 x, k, n = tz_cave_end - tz_cave, o = FW_FREE - FW_CALL;

	if (clint != 0xf8b00000 || n > 256) return -EINVAL;
	fw = memremap(FW, 0x19000, MEMREMAP_WB);
	if (!fw) return -ENOMEM;
	for (k = 0; k < ARRAY_SIZE(known); k++)
		if (copy_from_kernel_nofault(&x, fw + known[k][0] / 4, 4) || x != known[k][1]) {
			pr_info("tz_pat: not the firmware this knows, or closed to Linux (at %x)\n", FW + known[k][0]);
			return -EACCES;
		}
	for (k = 0; k < 256; k++)
		if (fw[FW_FREE / 4 + k]) { pr_info("tz_pat: the firmware's free space is not free\n"); return -EBUSY; }
	if (!may_write(fw + FW_FREE / 4, tz_cave[0])) { pr_info("tz_pat: the firmware cannot be written\n"); return -EACCES; }
	for (k = 0; k < n; k++) WRITE_ONCE(fw[FW_FREE / 4 + k], tz_cave[k]);
	if (pat == 13) WRITE_ONCE(fw[FW_FREE / 4 + (tz_cave_all - tz_cave)], tz_cave_all[0] | how << 20);	/* li t0, how */
	mb(); flush_icache_all();
	WRITE_ONCE(fw[FW_CALL / 4], (o >> 20 & 1) << 31 | (o >> 1 & 0x3ff) << 21 | (o >> 11 & 1) << 20 | (o >> 12 & 0xff) << 12 | 0xef);
	changed = true;
	mb(); flush_icache_all();
	pr_info("tz_pat: the running firmware changed in the memory, %u words, the call at %x is now %08x\n", n, FW + FW_CALL, fw[FW_CALL / 4]);
	return 0;
}
static void put_back(void)
{
	if (changed) {
		WRITE_ONCE(fw[FW_CALL / 4], 0xe89fa0ef);
		mb(); flush_icache_all();	/* done when each CPU has been out of the firmware */
		memset(fw + FW_FREE / 4, 0, 1024);
		mb(); flush_icache_all();
		pr_info("tz_pat: the firmware put back, the call is %08x\n", fw[FW_CALL / 4]);
	}
	if (fw) memunmap(fw);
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

	if (pat < 1 || pat > 14 || (pat == 13 && (how < 1 || how > 3)) || how > (pat == 12 ? 13 : pat == 11 ? 3 : pat == 14 ? ARRAY_SIZE(hangs) - 1 : 5) || !pause || (cpus & BIT(watch)) || !cpu_online(watch))
		return -EINVAL;
	if (pat == 13) {
		r = change();
		if (r) { put_back(); return r; }
		pr_info("tz_pat: every set_timer now has its fence, how %u (word %08x), until rmmod\n", how, fw[FW_FREE / 4 + (tz_cave_all - tz_cave)]);
		return 0;
	}
	w = kcalloc(nr_cpu_ids, sizeof(*w), GFP_KERNEL); sh = kzalloc(sizeof(*sh), GFP_KERNEL);
	if (pat == 6) {
		prio = ioremap(plic + 4 * source, 4);
		if (prio) prio_value = readl(prio);
	}
	if (pat == 8 || pat >= 10) {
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
	if (pat == 12 && (r = change())) { put_back(); iounmap(timers); kfree(w); kfree(sh); return r; }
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
	if (pre) pr_info("tz_pat: a fence before the ecall\n");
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
	put_back();
	if (!r) pr_info("tz_pat: pat %u how %u fence %u DONE, no stop in %u s\n", pat, how, fence, secs);
	if (prio) iounmap(prio);
	if (timers) iounmap(timers);
	kfree(w); kfree(sh);
	return r;
}
static void __exit pat_exit(void) { if (pat == 13) put_back(); }
module_init(pat_init);
module_exit(pat_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Tz100 diagnostic: patterns of stores, fences and atomics that may stop a core");
