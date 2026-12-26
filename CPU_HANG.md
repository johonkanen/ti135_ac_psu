# The CPU hang, and how a fence in the firmware avoids it

Written 2026-12-26. The record of every run is in `issues.md` 13; this is the overview: what happens, what brings it on,
what was changed, how well that is tested and what is still open.

## In short

- **What happened:** one of the four CPU cores stopped for good, mostly under network load, sometimes on an idle card.
  The others soon waited for it, and the watchdog restarted the card.
- **What brings it on:** the firmware's call that sets a core's timer. Linux makes it in nearly every timer interrupt. The
  call mixes stores to ordinary memory with stores to the timer's registers. After it the core can stand for good at its
  next fence.
- **Where the fault is:** very likely in the processor's handling of its writes, not in Linux or the firmware. The same loads
  and stores done by a test program, without the firmware, stop a core as well.
- **The way around it:** two fence instructions in the firmware (OpenSBI), one before and one after that call. The fault
  is still in the chip; the fences keep this call from running into it.
- **The result:** the load that hung 7 of 7 times within 200 s runs without a hang (table below).

## Terms

| | |
|---|---|
| Core | one of the four hardened RISC-V CPUs in the Titanium Ti135, VexRiscv by Efinix's data sheet, at 800 MHz |
| Firmware | OpenSBI 1.7. It runs below Linux, in the CPU's machine mode, and does what Linux may not do itself |
| Ecall | the instruction by which Linux calls the firmware |
| Fence | an instruction that makes a core wait until its earlier reads or writes are done before it does later ones |
| Cached store | a write to ordinary memory, through the core's cache |
| Uncached store | a write to a device's register, here the timer's, past the cache |

## What it looked like

- The core that stopped first had, wherever it could be read, just been woken from idle by its timer interrupt.
- It stood at a fence that waits for earlier writes, or rather at the first store after it. All the stores before the fence
  had arrived in memory; the one after it never did.
- It then took no interrupt and answered no other core. The next core that needed an answer, mostly for a TLB flush, waited
  too. RCU reported the stall after 21 s and the watchdog restarted the card.

## How the cause was narrowed down

**Ruled out first**, each by a run that hung all the same: the Linux build (Buildroot's and Yocto's), psud, the FPGA's writing into
the memory, the Ethernet driver's cache flushes, the `wfi` instruction, a lower CPU clock (600 MHz instead of 800), two cores
instead of four, and timers that fire at different times. The supplies were checked by the schematic only, not measured.

**Then a test module** (`bringup/cpu_hang_patterns/tz_pat.c`) ran one pattern at a time, about 100,000 rounds a second on
each of three cores. The logs are in `bringup/measurements/2026-12-25_cpu_hang_patterns`.

| Pattern, each followed by a fence and a store | Result |
|---|---|
| 32 cached stores | no stop, 8 million rounds a core |
| an ecall that does nothing much; one that clears another interrupt; one that writes one device register | no stop |
| the timer's three register writes, done from Linux, in six ways | no stop, 2.4 to 2.8 million rounds |
| **the firmware's timer call** | **stops within about 0.1 s**, on one core alone too |
| the same with a pause after it | **stops**: waiting does not undo it |
| **the call's loads and stores copied into the module: no ecall, no firmware** | **stops after 2 to 137 rounds** |

**Last, the running firmware was changed in the card's RAM**, one step of the call at a time. The timer writes alone, the
interrupt bits alone and most combinations of them did not stop a core. The whole function did, after 81 to 5224 rounds. With
a fence before it, after it, or both, it did not.

## What goes wrong in the core

The firmware's call, step by step:

```
Linux:     ecall
firmware:  store about 32 registers to its stack              cached stores
           a few nested functions, each saving registers      cached stores and loads
           timer compare register: low = ffffffff             uncached store
                                   high                       uncached store
                                   low                        uncached store
           clear one interrupt bit, enable another
           load the registers back, return
Linux:     ...
           fence                                              <- the core waits here for good
           store                                              <- never happens
```

For a fence the core has to know whether its earlier writes are finished. The public source of VexRiscv
(`DataCache.scala`, `sync`) does it by counting: up for each write sent, down for each confirmed. A fence takes the count
and holds the next store back until it is zero. Cached and uncached writes are counted apart, and a confirmation does not say
which kind it is for: the core goes by the order in which the writes were sent.

**What fits the measurements:** in this call one confirmation is lost, or counted for the wrong kind of write. The count then
never comes back to zero, however long one waits, and the next fence that looks at it waits for ever.

This is an explanation, not a proof:
- The core inside the chip cannot be looked into, and which version Efinix hardened is not known.
- No fault was found in the public source by reading it.
- One result does not follow from it by itself: 32 cached stores followed by the three timer writes did not stop a core. So
  more is needed than the two kinds of write one after the other, perhaps the loads between them or the timing.

## The fix

`fence iorw,iorw` waits for all earlier reads and writes, to memory and to devices. OpenSBI now does one right before the
timer is set and one right after (`sbi_ecall_time.c`; the old form of the call in `sbi_ecall_legacy.c` likewise):

```c
	if (funcid == SBI_EXT_TIME_SET_TIMER) {
		mb();
		sbi_timer_event_start(...);
		mb();
	}
```

- **The one before** lets the registers' stores of the trap finish before the timer's registers are written.
- **The one after** lets the timer's writes finish before the firmware goes on with ordinary memory.

So the two kinds of write no longer overlap across the call's edges. In the module's test either fence alone was enough;
both are in, because that is what was tested under load, and they cost next to nothing: with both, the pattern ran as many
rounds as with a call that did nothing.

**Why not in Linux?** It was tried: a fence before the ecall does not help, because the firmware's own stores come after it. A
fence after the ecall is where the core stands. It has to be inside the firmware.

The patch is `linux/meta-tz100/recipes-bsp/opensbi/files/0004-lib-sbi-fences-around-set_timer.patch`, so every
boot code built from here on has it.

## How well it is tested

The full load: two network clients, five downs and ups of the network in each cycle of about two minutes, four cores at
800 MHz, and a module that adds 1000 timer interrupts a second on each core to bring the hang on sooner.

| | Time under load | Result |
|---|---|---|
| Without the fences | 46 to 200 s | **hung 7 of 7 times** |
| Fences in the RAM copy of the firmware | 11 min, 9.1 GB | no hang |
| The fences taken out again, without a restart | 80 s | hung (the seventh of the 7) |
| Fences in the RAM copy again | 30 min, 23.7 GB | no hang |
| **Fences in the installed boot code** | 30 min, 24.1 GB | no hang |

The timer call's pattern, which stopped three cores within about 0.1 s, runs 20 s on the installed boot code without a stop:
2.4 million rounds on each core.

## What is on the card

- **Boot slot B** (the one it starts from): OpenSBI with the fences and the same U-Boot as before, `boot_update.bin` with CRC-32
  4b5ff5df, installed over the network and confirmed on 2026-12-26. Built with Buildroot's compiler, which gives the earlier
  OpenSBI bit for bit without the patch; so the fences are the only change.
- **Boot slot A**, which only the golden FPGA image uses, is as it was, **without the fences**. A card that has fallen
  back to its golden image can still hang.

To see which boot code runs: `grep "boot code" /data/log/psud.log` on the card.

To go back: the earlier boot code is `linux/output/images/boot_update.bin` of the worktree `hs400` (CRC-32 05df05ec);
`curl --data-binary @boot_update.bin http://CARD/update` installs it. The hangs come back with it.

To test a card: `insmod tz_pat.ko pat=4 secs=20`. Without the fences a core stops within a second and the module restarts
the card; do it only with the power stage off.

## Still open

1. **Longer use.** The runs under load are minutes and hours are still to come, best with the card in its normal use.
2. **Other code with the same mix.** Any code that writes device registers among ordinary stores might run into the same
   fault. The timer call is by far the most frequent. Linux' drivers put a fence before most of their device writes, which
   may be why none was seen; that is a guess.
3. **Yocto's build on the card.** Built and compared (2026-12-26, of 733f19a): its OpenSBI has the four fences in the same
   places and the same instructions as the installed one, but for the banner's version text ("v1.7" in place of "1.7" put
   together from two numbers) and the addresses that moved with it. Its U-Boot is the same version with the same
   configuration, by another build of the compiler and with another build date. Not yet run on the card: `boot_update.bin`
   with CRC-32 a35d63fe.
4. **Boot slot A** without the fences (above). It is written at the bench only.
5. **A report to Efinix.** The copied loads and stores (`tz_pat.c`, pat 11) are the start of a small example without Linux.
   They should be cut down to the fewest that still stop a core.
