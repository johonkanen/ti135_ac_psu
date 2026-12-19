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
| 2026-12-15 evening, three in a row, off about 10 s each | e2972cd (image 24), a6275b0's Linux | started at the first try, all three (starts 294, 295, 296) |
| 2026-12-15 evening, off about 10 min | the same | hung on the eMMC once (kept log `start-000296`: the message at 11.4 and 21.6 s), then the golden image by the 30 s timer, start 297 under it, psud's switch, start 298 good. No slot try used |

Known:
- **The time off counts (2026-12-15 evening).** Hung starts by the time off: about 10 s, 1 of 5; 10 minutes or
  more, 2 of 2; not recorded, 1 of 1 (12-11). The user: a card unused for hours takes longer still to come up
  (more hung starts in a row, not counted yet). So the colder or the more discharged the card, the likelier the
  first eMMC start fails, and it works a minute later. Temperature and a rail that discharges slowly both fit;
  nothing separates them yet. Eight power-ons in all: few.
- Four of eight power-ons. Each time the card came back by itself: the application image's 30 s timer brings the
  golden image, a slot runs out of its three tries, the other slot starts and writes its own FPGA image.
- Not one FPGA image: 8c2af89 (every IP generated again by Efinity 2026.2) and e2972cd (the IPs of November)
  both hung, and both ran minutes later. I first blamed 8c2af89; the third power-on showed that wrong.
- The sequence at a power-on, corrected 2026-12-15 evening from the start counts: a good power-on is one Linux
  start, under the application image ("FPGA application image 24 loaded by U-Boot" in psud's log; the golden
  image configures first and U-Boot goes on to the application image without Linux in between). The hang is in
  that first Linux start. The path over Linux under the golden image and psud's "switching to application
  image" is the recovery after the 30 s timer, and Linux under the golden image has reached psud every time.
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
  From 49469a8 (patch 0019) the kept console takes every kernel message, not only the warnings of the quiet
  start: a start that hangs before init keeps its whole log, the eMMC's tuning map in it (checked on the card
  with a line written at console level 4; no hung start caught with it yet). **A start that reaches init keeps
  only what came after about 2 s**: `S01datalog` deletes the pstore files after copying them, and deleting the
  console's file empties the buffer of the running start too. To mend: leave the `rm -f /sys/fs/pstore/*` out
  (the buffer starts anew at every start anyway), build, install, restart twice and look for "Linux version" in
  the kept log.
- psud's log loses its end at a power cut: start 295's lines, read from the card a minute before the power went,
  were a run of zero bytes afterwards (2026-12-15). Not flushed to the eMMC. Do not count on `psud.log` for the
  last start before a power cycle; issue 22's settings file not written may be the same thing. Not looked into.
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

## Where we left off (2026-12-15 evening)

A series of power-ons with the user at the card (the table under B). Next, in this order:

1. Mend `S01datalog` (above) so that good starts keep their whole log too: then a good start's tuning map and a
   hung start's can be laid side by side.
2. A power-on after a night off, the user watching: how many hung starts before the good one, and the kept logs
   of each (now whole). Does the tuning map differ from `00011111` (shifts 3 to 7 of 0 to 7 pass, 5 chosen: the
   window reaches the top of the range, so where it ends above 7 is not seen), does tuning fail, or does the
   card stall before or after it?
3. The scope on the eMMC's supply and the 1.8 V rail over a 10 s and a 10 minute power-off: do the rails come
   down at all in 10 s?
4. More power-ons at times between 10 s and 10 min (1 min, 3 min) for where the rate changes.

The user's reading (2026-12-15): a warm card has other timing than a cold one, and that may be the whole of
it. For it: the stall begins right after tuning (the first "stuck" message at 11.4 s is a 10 s wait run out, so
it began near 1.4 s, and tuning ends at 1.33 s on a good start), and cold silicon is faster, which is where
hold and minimum delay failures show; the SPI flash, also through the fabric's pins, hung once on a cold card
too. To test it apart from the rails: cool the FPGA and the eMMC on a running card (freezer spray) and `reboot`
without a power cycle, or keep the card warm through a 10 minute power-off. And read the FPGA's timing at the
fast corner for the eMMC's and the flash's pins: are they constrained, and with what margin.

### The FPGA's timing for the eMMC's and the flash's pins, read 2026-12-15

From `fpga/tz100_soc/outflow_application` (the build of 2026-12-10; the card's e2972cd image is another build
of the same constraints) and the golden build beside it.

- **Inside the FPGA nothing is wrong.** One timing model (C4, typical process, 0 to 85 C, with its maximum and
  minimum delays). Every pin of the eMMC and of the flash has its register in the pad and is constrained
  (`tz100_soc.sdc` 166, 222 to 310). Core to pad registers: setup slack 0.63 ns at the least, hold 2.5 ns. All
  clocks meet setup and hold (hold 0.026 ns and more, after hold fixing). The place and route does not decide
  the timing at the pins, which fits the hangs on several builds.
- **The flash is not a timing matter.** It runs at 10 MHz at most from a 200 MHz clock; the pads' clock to out
  is 1.3 to 2.2 ns. Its one hang (0.289 s, 12-15) needs another explanation.
- **The eMMC's phase steps are 15 degrees, not the 45 the IP and the drivers count in.** Efinix's guide
  (`fpga/efinix_ess/docs/app/ug_emmc.md` 148): one step of the PLL's shift is half a period of the post-divided
  clock, so that clock must be 800 MHz (output dividers 4, as in `Ti375C529_devkit.peri.xml`). This card's
  `emmc_pll` has 2400 MHz and dividers 12 (`gen_peri.py` 120; c0215a6 went back to it because the build with
  dividers of 4 did not answer CMD1). So one step is 208 ps and:
  - the HS200 tuning looks at 0 to 1.46 ns of the 5 ns period, 8 points. `00011111`: fails to 0.42 ns, passes
    from 0.62 ns to the end of what it can see. The chosen point (5, 1.04 ns) is 0.4 to 0.6 ns above a failing
    edge. Where the window ends above is out of sight;
  - the eMMC's clock pin, which the driver shifts by "135 degrees" in HS200 (`EMMC_BASE_CLK_SHIFT_135`, 3
    steps), is shifted by 45 degrees: 0.625 ns where the IP means 1.875 ns. That shift is what gives the card
    its setup and hold on CMD and DAT: its hold time, if the clock pin rises on the edge the data changes on
    (assumed; the polarity of `emmc_clk_HI/LO` is inside the IP).
- **Against that margin:** the FPGA's own share of the path from the clock pin to the sampling register (clock
  networks, pad clock to out) spans 1.49 to 2.24 ns over the model's range, and JEDEC lets an HS200 device's
  output move by -0.35 to +1.55 ns with temperature after tuning (quoted from memory: check in JESD84-B51).
  A sampling point half a nanosecond from an edge does not cover either.
- Not explained by this: the stall begins within about 0.1 s of the tuning, too soon for a drift by warming. So
  either the map of a cold start is another one, or the fault is on the way out (CMD and DAT to the card, the
  clock pin's shift). The kept log of the next hung start (patch 0019) tells which.

### The eMMC fix prepared, not yet on the card (2026-12-15, the card off)

The controller's source is encrypted, so it cannot be run in a simulator here. In its place a model of the
timing at the pins from the reports' delays, `bringup/emmc_timing.py` (run it for the tables). It assumes the
clock pin rises on the edge CMD and DAT change on, so the clock pin's shift is the card's hold time; the
bring-up's "no hold time with the clock pin on clk_200m itself" fits that. What it says of the card as it is
(15 degree steps, clock shift 3, sampling point 5):

- hold on CMD and DAT 0.67 to 0.83 ns, where HS200 asks for 0.8 ns (setup 4.2 ns of 1.4 asked). Too little
  hold is what the bring-up saw as "CMD1 unanswered and writes left the card busy": the same symptom as A;
- the sampling point 0.42 ns above the failing edge, with at least 2 ns of window above it.

The change, in main and built, **not installed and not tried on a cold card**:

- kernel patch 0020: `hs200_clk_shift` (the clock pin's shift in HS200) and `tuning_partial_scan` (the map
  does not wrap around; a run of passes that reaches the map's end goes on beyond it, so the point furthest
  from a failing point seen is taken) as device tree properties; the map's line names the clock shift;
- `tz100_psu.dtsi`: `tuning_partial_scan` and `hs200_clk_shift = <4>`. By the model: hold 0.88 to 1.04 ns,
  the sampling point 7, 0.63 ns above the failing edge. Clock shift 5 would give hold 1.08 to 1.25 ns and
  0.42 ns; each step moves 0.2 ns from the one to the other, which is all that 15 degree steps leave.
- U-Boot's driver is as it was (its own shift of 3 steps where it uses HS200).

**The cold power-on of 2026-12-19** (the card off since 12-15; logs in
`bringup/measurements/2026-12-19_cold_start`, the first hung starts kept whole by patch 0019):

- Slot A (49469a8) under the application image hung at every try: `BOOT_A_LEFT=0`, slot A marked bad. The card
  came up on slot B (a6275b0) under the **golden** FPGA image; psud marked application image 24 failed ("the
  reload came back to the golden image"), so the card stays on the golden image until an application image is
  written again.
- The two hung starts kept (`start-000301`, `start-000302`) are alike: the tuning passes with the map
  `00111111` (a warm card: `00011111`; the failing edge one step, 0.2 ns, lower on the cold card), point 4
  chosen, the card found as HS200, its partition table and the root's superblock **read**, then "recovery
  required on readonly filesystem ... write access will be enabled during recovery" at 1.46 s and nothing
  more: the first **write** never ends, "stuck being busy" at 11.5 and 21.6 s.
- So the reads work and the write does not: the way out to the card (CMD and DAT, the clock pin's shift), not
  the sampling point. That is what the hold time model above expects, and it is what patch 0020's
  `hs200_clk_shift = <4>` changes.
- Under the golden image minutes later, with the same map `00111111` and point 4, slot B's writes work (root
  remounted read-write, /data's journal recovered). Hung starts under the application image and good ones
  under the golden image alternated within those minutes, so warming alone does not explain the difference:
  either the two images differ at the pins after all, or slot A's journal recovery is a harder first write
  than slot B's remount. Not settled.

**The fix build installed, 2026-12-19:** 4e42c37 in slot A, marked good (start 304), still under the golden FPGA
image ("application image 24 failed before"). The map with clock shift 4 is `00001111`, point 7 chosen, as the
model said; `storage_check` and 600 synced writes on both file systems without a fault. This says the change
does no harm on a card some minutes on; it is not yet a test of the hangs, which were under the application
image on a cold card. Next: the application image written again (it is marked failed), then cold power-ons.

On the card, in this order: (1) done 2026-12-19, above. Was: a cold power-on with the image that is on it now (49469a8), for the tuning map
of a hung start; (2) install the build with the change, read the map on a warm start (expected by the model:
`00001111`, point 7 chosen), run the storage test; (3) cold power-ons with it, counted as before. If the hangs
stay: clock shift 5, then the PLL at 800 MHz with dividers 4 (true 45 degree steps: hold 1.9 ns and the whole
period in the scan) and why CMD1 went unanswered with it on 12-04.

Before each power-on read the start count, `BOOT_x_LEFT` and the newest directory under `/data/log/starts`;
read `BOOT_x_LEFT` again only after "the booted slot is marked good" (it reads one less until then). After a
hang wait: the card comes back in about a minute by itself, and a second power cycle loses the kept log.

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

- The card (evening): `49469a8`'s Linux and psud in slot A with e2972cd's FPGA image (application image 24),
  marked good, start 301, `BOOT_ORDER=A B`, both slots with 3 tries; slot B holds a6275b0's Linux, good. The
  supply off.
- This checkout: `linux/output` is a build of the commit with patch 0020 and the eMMC's device tree change
  (later than the card's 49469a8; patches 0019 and 0020 were applied to its kernel tree by hand and the kernel
  built again, not from a clean tree). Its `update.raucb` is the one to install for step (2) above. **Its FPGA image is not a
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
