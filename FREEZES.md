# The card's freezes: what is known, what is not, where to start

Written 2026-12-15 for whoever takes this up next. It gathers what `issues.md` holds in entries 7, 12, 13, 19,
22, 25 and 27 (the entries stay the record of each event; this is the overview and the plan). `issues.md` 28
points here.

The card is the first Tz100 card (Ti135N484C4: a hard RISC-V SoC with FPGA fabric, LPDDR4, an eMMC, a SPI flash,
gigabit Ethernet), Linux 7.3.8, psud (`daemon/`) as its one application. It is reached over the network only:
no JTAG and no serial console are connected, and the face panel's LCD shows the console's text until psud draws
its screen.

## The three open problems

They may be one problem or three. Nothing below proves a common cause.

### A. The eMMC stalls ("mmc0: Card stuck being busy! __mmc_poll_for_busy")

Linux waits for the eMMC and everything that needs the disk stops: psud's port refuses, SSH closes at once,
pings are still answered, the panel stands still (psud draws it).

| When | Build | What happened | Evidence |
|---|---|---|---|
| 2026-12-06 night | Linux 6.6 | a hang, "Card stuck being busy" | next.md, one line; little kept |
| 2026-12-06 | Linux 6.6 | userspace stuck after a 200 ns burst with the input at 91 V (issue 19) | no kernel messages kept |
| 2026-12-08 | 260ce4b, Linux 6.6 | userspace froze right after a /ws config message, the bridges idle, the gate supplies on (issue 22) | the settings file not written, the journal recovered at the next start, the kernel's messages lost with the power cycle |
| 2026-12-10 | Linux 6.6 | "Card stuck being busy" on /data during an upload (issue 25) | kernel message |
| 2026-12-11 | 8c2af89, Linux 7.3.8 | the first start of the application image after a power-on did not reach the root (issue 27) | kept log: the message at 11.5 and 21.6 s |
| 2026-12-15, third power-on | e2972cd's FPGA image, Linux 7.3.8 | the same | kept log `start-000289`: the message at 11.4 and 21.5 s |

Known:
- On both kernels (6.6.110 and 7.3.8) and on at least three FPGA builds, so neither a kernel version nor one
  place and route by itself.
- Not reproduced on demand: 3000 synced writes on both file systems at idle, 12,000 with the gate supplies on,
  the same /ws config message again (issue 22).
- The eMMC runs HS200 with tuning values 3..7 passing and 5 chosen (`issues.md`, Proven). The host is Efinix's
  emmc_host_controller v1.3 (efinix_ess 97dbe2e), the driver efx_emmc with this repository's patches 0014 and
  0017 for 7.3, and earlier ones for PIO writes and a tuning fallback (`linux/br2-tz100/board/tz100_psu/linux/patches`,
  the device tree's `emmc0` in `tz100_psu.dtsi`). A worktree `/home/jari/dev/hs400` (branch hs400) exists but
  holds nothing yet: no commit past c164a29, no changed file (2026-12-15).
- U-Boot's eMMC writes were not trusted with the old controller (issue 6).

### B. The first start of the application image after a power-on hangs

| Power-on | Image in the flash | Result |
|---|---|---|
| 2026-12-11 | 8c2af89 (image 19) | hung on the eMMC (above) |
| 2026-12-15, first (the card off since 12-10) | 8c2af89 (image 21) | hung at 0.289 s, right after the SPI's "IRQ index 0 not found": on a good start the next line, 5 ms later, is the SPI flash found and its partitions. Photo and log: `bringup/measurements/2026-12-15_cold_start` |
| 2026-12-15, second (off for seconds, after a network drop) | e2972cd (image 22) | started at the first try |
| 2026-12-15, third (off for seconds, after a network drop) | e2972cd (image 22) | hung on the eMMC, slot B's tries used up, slot A started |

Known:
- Three of four power-ons. Each time the card came back by itself: the application image's 30 s timer brings the
  golden image, a slot runs out of its three tries, the other slot starts and writes its own FPGA image.
- Not one FPGA image: 8c2af89 (every IP generated again by Efinity 2026.2) and e2972cd (the IPs of November)
  both hung, and both ran minutes later. I first blamed 8c2af89; the third power-on showed that wrong.
- The sequence at a power-on: the golden image configures, U-Boot loads Linux from the eMMC, psud asks for the
  application image, the FPGA reconfigures, U-Boot and Linux start again under it. The hangs are in that second
  start. Under the golden image the same Linux reaches psud every time.
- Two different devices hang, the eMMC and the SPI flash, in the same situation. Both are driven through the
  fabric's pins of the same FPGA. That points at something they share early after a power-on (a rail, a bank's
  I/O voltage, a clock, a reset) more than at one driver. This is a guess; nothing measured supports it yet.
- Not recorded for any of the four: how long the card was off, its temperature, the supply's rise.
- The hangs under A at run time (12-06, 12-08, 12-10) were not after a power-on, so B does not explain A.

### C. The card leaves the network (issue 13)

psud and the panel go on, the link stays up (LED blinking, "link up" on the panel), but no ping and no ARP are
answered: the MAC's receive side has stopped. Seven times since 12-06. Earlier ones came back by themselves
after 2 to 10 minutes (once with the driver's "the receive DMA had stopped: ring armed again", patch 0006's
watchdog); the two of 2026-12-15 did not within 15 minutes and were ended by a power cycle, the cable out and in
changed nothing. Several began as a client opened /ws or the stream (a heavy transmit burst); the last began
with the card idle and no client connected. The MAC's in-errors counter rises slowly at idle.

Not a Linux freeze, but from the PC it looks like one, and it is why a run of the power stage must not depend
on the network: psud now stops the supply 3 s after the last message from a page or a script and logs it
(19ac84d, checked on the card).

## Explained and closed (do not chase these again)

- Issue 7: the bench supply's current limit froze the card at its peak draw. `stress-ng --vm 4 --vm-bytes 150M
  --verify -t 300` shows it within minutes if it comes back.
- Issue 12: a fabric master (the measurement log's ring writer) kept writing the SoC's memory through a reset.
  Fixed in 5173227.
- Issue 25: the watchdog daemon fed the watchdog too close to its pretimeout. Fixed 2026-12-10.

## What the card keeps for you

- `/data/log/psud.log`: psud's log over all starts, with "==== start N ====" lines. Only starts in which psud
  ran are counted, so a hung start has no number of its own.
- `/data/log/starts/start-000N/`: the kernel's messages kept from before a reset (pstore's ramoops, copied by
  `S01datalog`). They survive a reset and the watchdog, not a power cycle. `/system` shows the last ones as
  `earlier_starts`.
- The watchdog daemon runs `/usr/sbin/storage_check` (a synced write on both file systems, 20 s to do it): a
  stalled eMMC restarts the card about 90 s later with the kernel's messages kept. `/tmp/storage_check_fail`
  makes it fail, to try the path.
- U-Boot's environment (`fw_printenv`): `BOOT_A_LEFT`, `BOOT_B_LEFT`, `BOOT_ORDER`. `rauc status` for the slots.
- What U-Boot and the boot loader print is not kept anywhere; the LCD shows it while it happens.
- If the card freezes: wait two minutes before a power cycle (the watchdog may still restart it and keep the
  messages), then read the newest directory under `/data/log/starts`.

## Tools

- `bringup/find_card.sh` (the card's address; its DHCP lease changes), `bringup/card.sh 'command'` (root over
  SSH), `CARD=address` to skip the search.
- `curl http://ADDRESS/system`: build, uptime, start count, psud's log, the kept starts.
- An install: `curl --data-binary @linux/output/images/update.raucb http://ADDRESS/update`, then poll
  `find_card.sh` and `/system`.
- The skill `adp3450-scope`: the bench's oscilloscope (ADP3450) from WSL. CH1 was on the card's 5 V input.
- `bringup/bench/`: the power stage's scripts (not needed for this work).

## Where I would start

1. **B first: it repeats three times in four.** Several power-ons on one image, with the user at the card, the
   time off noted each time (seconds, a minute, ten minutes, a night) and the hung starts counted from the
   tries (`BOOT_x_LEFT` before and after) and the kept logs. This says whether the time off matters, and gives
   a rate to test a fix against.
2. **The scope on a power-on:** the 5 V input, the 3.3 V and 1.8 V rails and the eMMC's supply through the first
   two configurations (golden, then application). A rail still rising or dipping at the second configuration
   would explain two devices failing together.
3. **What differs between the first and the second start.** Under the golden image Linux always starts; under
   the application image right afterwards it sometimes does not. Compare what each image and each start does
   to the eMMC and the flash: the eMMC's reset and its state across an FPGA reconfiguration (it is not power
   cycled; the host controller is), the HS200 tuning done again or reused, the flash left in a mode by psud's
   write of the application image a few seconds earlier.
4. **A: catch one at run time.** With `card.sh 'dmesg -w'` open on the PC during bench work the kernel's
   messages of a stall are kept even through a power cycle. Then: is the tuning window (3..7 of how many) wide
   enough, does HS200 at a lower clock or high speed mode make the stalls go away (a test, not a fix).
5. **C separately:** the receive path of the MAC. What patch 0006's watchdog sees when the receive side stands
   (it looks at "busy" only, and the DMA stayed busy on 12-10), what the MAC counts as in-errors, and whether a
   stopped receive ring can be re-armed from the driver without a link change.

## The state of things on 2026-12-15

- The card: `a6275b0`'s Linux and psud in slot B with e2972cd's FPGA image (application image 24), confirmed;
  slot A holds 8c2af89's Linux and FPGA image, good. The supply off.
- This checkout: `linux/output` is a full build of a6275b0 with Buildroot 2026.11. **Its FPGA image is not a
  build of this tree**: `fpga/tz100_soc/images/application_update.bin` is e2972cd's image copied from the card
  (crc32 55d82633); the tree's previous one is beside it as `application_update.bin.c164a29`. A build of the
  FPGA here (`fpga/tz100_soc/build.sh compile`, then `images`) replaces it. `linux/output_buildroot_2025_02`
  is the old build tree, to delete.
- The branch `kernel_update` (worktree `/home/jari/dev/kernel_update`) has one commit not on main, e18e931, its
  own issues.md entry 27 for the power-on of 12-11; main's entry 27 tells of it.

## Rules of this bench

- The card is written over the network only. The golden FPGA image and the boot code are not written unless
  the user asks.
- The power stage runs only with the user at the bench and when the user asks for the run. A power cycle is
  the user's to do.
- Commit before building what goes on a card (the images carry the commit's hash); commit and push to origin
  main; do not commit the untracked `fpga/source/hVHDL_microprogram_processor`.
- After an install or a restart, find the card again with `find_card.sh`: its address changes.
