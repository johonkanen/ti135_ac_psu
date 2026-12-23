/* On the card, as root: watches the Ethernet receive DMA and its ring of 512 descriptors, reading only, from CPU 3
 * (issues.md 13: "the receive DMA had stopped"). For $1 seconds (60) it prints
 *   STOP   the DMA found stopped: how many descriptors were completed then (512: the ring was full), how long until it
 *          ran again, how many were completed in the meantime at least and at most
 *   STALL  the driver took nothing out of a ring that was not empty for $2 ms (8) or more: how long, how full it got
 *   after each, what ran meanwhile: ms of CPU of psud's threads and ksoftirqd/0, with the CPU they were last on, and
 *   the ms they waited for one
 * and at the end how full the ring was, as a histogram. */
#define _GNU_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <sched.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

#define N 512
#define TASKS 24
static sigjmp_buf trap; static int no_invalidate; static volatile uint8_t other[1 << 18];
static void ill(int s) { siglongjmp(trap, s); }
static void fresh(void)                     /* the caches are not kept coherent with the DMA (the driver's macro) */
{
#ifdef __riscv
    if (!no_invalidate) { asm volatile(".word 0x500F" ::: "memory"); return; }
#endif
    for (unsigned i = 0; i < sizeof other; i += 64) (void)other[i];
}
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }

static struct { int pid, tid; char name[20]; double run, wait; } task[TASKS]; static int tasks;
static void add(int pid)
{
    char p[64]; DIR *d; struct dirent *e; FILE *f;
    snprintf(p, sizeof p, "/proc/%d/task", pid); if (!(d = opendir(p))) return;
    while ((e = readdir(d)) && tasks < TASKS) {
        if (e->d_name[0] == '.') continue;
        task[tasks].pid = pid; task[tasks].tid = atoi(e->d_name);
        snprintf(p, sizeof p, "/proc/%d/task/%s/comm", pid, e->d_name);
        if ((f = fopen(p, "r"))) { if (fscanf(f, "%19s", task[tasks].name) == 1) tasks++; fclose(f); }
    }
    closedir(d);
}
static void ran(int print)
{
    for (int i = 0; i < tasks; i++) {
        char p[80], b[400], st = '?'; double run = 0, wait = 0; int cpu = -1; FILE *f;
        snprintf(p, sizeof p, "/proc/%d/task/%d/schedstat", task[i].pid, task[i].tid);
        if ((f = fopen(p, "r"))) { if (fscanf(f, "%lf %lf", &run, &wait) != 2) run = 0; fclose(f); }
        if (print) {
            snprintf(p, sizeof p, "/proc/%d/task/%d/stat", task[i].pid, task[i].tid);
            if ((f = fopen(p, "r"))) {
                if (fgets(b, sizeof b, f)) { char *q = strrchr(b, ')'); int k = 2; if (q) { st = q[2]; for (q += 2; *q && k < 38; q++) if (*q == ' ') k++; cpu = atoi(q); } }
                fclose(f);
            }
            if (run - task[i].run > 5e5 || wait - task[i].wait > 5e5)
                printf("    %-16s cpu %d %c ran %.1f waited %.1f ms\n", task[i].name, cpu, st, (run - task[i].run) / 1e6, (wait - task[i].wait) / 1e6);
        }
        task[i].run = run; task[i].wait = wait;
    }
}
int main(int argc, char **argv)
{
    double seconds = argc > 1 ? atof(argv[1]) : 60, limit = argc > 2 ? atof(argv[2]) : 8, t0, moved, stopped = 0, t, snap = 0, slow = 0, last;
    int m = open("/dev/mem", O_RDONLY | O_SYNC), fill, ci, old = -1, low = 0, high = 0, peak = 0, first = 0, stops = 0, stalls = 0;
    long hist[9] = {0}, looks = 0; cpu_set_t c; DIR *d; struct dirent *e;
    CPU_ZERO(&c); CPU_SET(3, &c); sched_setaffinity(0, sizeof c, &c); setpriority(PRIO_PROCESS, 0, -15);
    signal(SIGILL, ill); if (sigsetjmp(trap, 1)) no_invalidate = 1;
    fresh();
    for (d = opendir("/proc"); d && (e = readdir(d));) {
        char p[64], n[20] = ""; FILE *f; snprintf(p, sizeof p, "/proc/%.10s/comm", e->d_name);
        if (e->d_name[0] > '0' && e->d_name[0] <= '9' && (f = fopen(p, "r"))) { if (fscanf(f, "%19s", n) != 1) n[0] = 0; fclose(f); }
        if (!strcmp(n, "psud") || !strcmp(n, "ksoftirqd/0")) add(atoi(e->d_name));
    }
    volatile uint32_t *r = mmap(0, 4096, PROT_READ, MAP_SHARED, m, 0xe8300000);
    if (r == MAP_FAILED) { perror("registers"); return 1; }
    uint32_t base = r[0x70 / 4] & ~0x7fffu;
    volatile uint32_t *ring = mmap(0, N * 64, PROT_READ, MAP_SHARED, m, base);
    if (ring == MAP_FAILED) { perror("ring"); return 1; }
    for (int i = 0; i < N; i++) if (ring[i * 16 + 6] != base + (i + 1) % N * 64) { printf("no ring at %08x (%d: %08x)\n", base, i, ring[i * 16 + 6]); return 1; }
    printf("ring at %08x, %d threads watched, cache %s\n", base, tasks, no_invalidate ? "evicted" : "invalidated"); fflush(stdout);
    t0 = moved = last = now(); ran(0);
    while ((t = now()) - t0 < seconds * 1e3) {
        int busy = r[0x2c / 4] & 1; uint8_t done[N];
        if (t - last > slow) slow = t - last;
        last = t;
        fresh(); for (fill = 0, high = high, first = -1, ci = 0; ci < N; ci++) fill += done[ci] = ring[ci * 16] >> 31;
        /* where the driver takes next: the first completed one after one that is not */
        for (ci = 0; ci < N; ci++) if (done[ci] && !done[(ci + N - 1) % N]) { first = ci; break; }
        if (fill == N) first = old;
        looks++; hist[fill == N ? 8 : fill / 64]++;
        if (!busy && !stopped) { stopped = t; low = high = fill; stops++; printf("%.1f STOP with %d of 512 completed, DMA at %d, driver at %d\n", t, fill, (r[0x70 / 4] - base) / 64, first); }
        if (stopped) {
            if (fill < low) low = fill;
            if (fill > high) high = fill;
            if (busy) { printf("%.1f   runs again after %.1f ms, completed %d..%d\n", t, t - stopped, low, high); stopped = 0; fflush(stdout); }
        }
        if (first != old || fill == 0) {
            if (t - moved >= limit && peak) { stalls++; printf("%.1f STALL %.1f ms, up to %d of 512 (of the last %.1f ms:)\n", t, t - moved, peak, t - snap); ran(1); snap = t; fflush(stdout); }
            moved = t; peak = 0; old = first;
        } else if (fill > peak) peak = fill;
        if (t - snap > 40 && t - moved < 1) { ran(0); snap = t; }
        usleep(150);
    }
    printf("%ld looks, longest gap %.1f ms, %d stops, %d stalls; completed 0-63 64- 128- .. 448- 512:", looks, slow, stops, stalls);
    for (int i = 0; i < 9; i++) printf(" %ld", hist[i]);
    puts(""); return 0;
}
