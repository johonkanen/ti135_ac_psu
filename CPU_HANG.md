# The CPU hang, and how a fence in the firmware avoids it

Written 2026-12-26. The record of every run is in `issues.md` 13; this is the overview: what happens, what brings it on,
what was changed, how well that is tested and what is still open.

## In short

- **What happened:** one of the four CPU cores stopped for good, mostly under network load, sometimes on an idle card.
  The others soon waited for it, and the watchdog restarted the card.
- **What brings it on:** about 60 or more ordinary stores in a row, then a store to a device. The core can then stand for good
  at its next fence. The firmware's call that sets a core's timer does just this, and Linux makes that call in nearly every
  timer interrupt.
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

**The shortest code that stops a core** (2026-12-26, `bringup/cpu_hang_patterns/hang.S`, `hang_15`; the logs asm.txt and
count.txt): about 60 or more ordinary stores in a row, then one store to a device, then a fence and a store.

```asm
	# a0: 256 bytes of ordinary memory on a cache line    a1: the core's timer compare register, 0xf8b04000 + 8 * hart
	# a3: a time some ms ahead    a4: the round    a5: a word in another cache line
	.set	i, 0
	.rept	64
	sw	a4, 4*i(a0)		# 64 ordinary stores
	.set	i, i + 1
	.endr
	sw	a3, 0(a1)		# one to the device
	fence	w, w			# the core stands here for good
	sw	a4, 0(a5)
```

Over and over on three cores, the interrupts off for a ms at a time:

| Ordinary stores before the device's | Rounds until a core stood |
|---|---|
| 48 | none in 6 s, 0.8 million rounds a core |
| 60 | one core after 454,760, the others had not |
| 62 | 1044 to about 34,000 |
| **64** | **1 to 64** |
| 66 | none in 6 s, 0.8 million: not explained |
| 72 | 3 to 18 |
| 128 | 1 or 2 |
| 128, and no store to a device | none, 0.8 million |
| the device's store first, 64 or 128 ordinary ones after it | none, 0.8 million |

Loads between them change nothing, nor do two more stores to the device. The device was the timer's register in all of these;
another one has not been tried after so many stores.

**What fits this:** the public source keeps the kinds of the writes not yet confirmed in a list of **64** places (`history`,
`pendingMax`). It holds new stores back when the list is nearly full, but learns so one clock late. If a store to a device
gets in past the end, it overwrites the place of the oldest ordinary write. That one's confirmation is then counted as the
device's, and the count of the ordinary writes never comes back to zero, however long one waits. With one kind of store only
nothing goes wrong, as all places say the same.

The number and the need for both kinds agree with it. It is still not a proof: the core in the chip cannot be looked into, which
version Efinix hardened is not known, the overrun has not been shown in a simulation of the public source, and the 66 above
does not follow from it by itself.

**Why the firmware's call does it:** the trap and the nested functions store some 60 registers in a row, with only a few loads
between them, and then comes the timer.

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

- **The one before** is the one that matters by what is known now: the trap's stores are finished, and only some ten more
  come before the timer's, far from 60.
- **The one after** lets the timer's writes finish before the firmware goes on. That it was enough alone in the module's test
  is not explained.
 In the module's test either fence alone was enough;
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
2. **Other code with the same mix.** Any code that does some 60 stores in a row and then writes a device's register can hang a
   core, on the fixed boot code too. Linux' `writel` has a fence before its store, so it is safe by what is known.
   `writel_relaxed` has none, nor has psud, which writes the FPGA's registers through a mapping (`daemon/src/bus.rs`). To be
   looked through, and a fence put before the device's store where many stores may come before it.
3. **Yocto's build on the card.** Built and compared (2026-12-26, of 733f19a): its OpenSBI has the four fences in the same
   places and the same instructions as the installed one, but for the banner's version text ("v1.7" in place of "1.7" put
   together from two numbers) and the addresses that moved with it. Its U-Boot is the same version with the same
   configuration, by another build of the compiler and with another build date. Not yet run on the card: `boot_update.bin`
   with CRC-32 a35d63fe.
4. **Boot slot A** without the fences (above). It is written at the bench only.
5. **A report to Efinix**, with the code above. A program without Linux around it, and the overrun shown in a simulation of the
   public source, would make it stronger.
