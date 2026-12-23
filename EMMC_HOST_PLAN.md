# An eMMC host of our own, with HS400: plan

Written 2026-12-17. The host is built and simulated through its registers, HS400 with the strobe included, and
an application image with both hosts builds in Efinity with its timing met ("What is built" and "In the FPGA"
below). Linux's and U-Boot's glue are written ("Linux's glue", "U-Boot's glue"). The card runs on it, in HS400,
from U-Boot on, since 2026-12-20, cold starts too; warm is left to try. `issues.md` has the card's state, `BRINGUP.md` step 6 the eMMC as it runs now (Efinix's
controller, HS200).

"Driver" is taken here as the whole of it: the host controller in the FPGA and the software that drives it.
A driver alone cannot do it: Efinix's controller is encrypted, has no data strobe input and samples HS400's
2.5 ns bits with a PLL phase in steps of 625 ps (the check of 2026-12-10: reads worked at hand-set phases,
writes corrupted blocks; Efinix's own range for HS400 is -10 to 60 C).

## Where it stands

- The card is ready for HS400: `emmc_ds` goes to ball B2 (`GPIOB_P_21_CLK7_P`, a global clock pin of bank 4A),
  delay-matched with CLK, CMD and DAT0-7 (348.5 ps each), 47 k pull-down. No design uses the pin yet.
- The eMMC (KIOXIA THGAMVG7T13BAIL, eMMC 5.1) entered HS400 in the trial of 12-03. It has the enhanced strobe:
  EXT_CSD 184 reads 1 (read on the card 2026-12-19 with CMD8 through the block device's ioctl; also 192 = 8,
  eMMC 5.1, and 196 = 0x57: 26 and 52 MHz, HS200 and HS400 at 1.8 V).
- HS200 with Efinix's controller reads 127 MB/s (1 MiB requests) and 152 MB/s (4 MiB), the processors nearly
  idle; U-Boot reads 13 MB/s (its driver moves the data by PIO).
- The platform has the two ports a host needs: slot 4 of the SoC's AXI switch (0xe9300000, registers) and
  port 1 of the DDR's master interconnect (128 bit, the data); PLIC 21.

## HS400 by the PLL's clock, not by the strobe (2026-12-20)

**This is how the host is now.** What follows in this file was written while the card's data strobe clocked the
pins' registers in HS400; where it says so (the strobe's receiver, the clock multiplexer and its pump, the
enhanced strobe, the strobe a clock late, no holding of the card's clock, the window by rebuilding) it tells
how this was come to, not what is built.

- The pins' input registers run on the PLL's tuned receive clock (`clk_200m_cal`) in every mode. HS400 is two
  bytes a clock from the registers' two edges (`emmc_sampler`'s `dat` and `dat_late`), by that same clock.
  `emmc_strobe_in`, `emmc_rx_clock`, the dynamic clock multiplexer and the late-strobe handling are gone, and
  with them the two things the strobe's way cost: the card's clock is held again when the buffer fills, and
  nothing depends on a routing delay.
- **Why:** as the registers' clock the strobe came through the fabric, the clock multiplexer and the clock
  network 5.4 to 6.1 ns after the lines, more than a period, and its window was about 1 ns, known only by
  building again (2.48 to 3.82 ns of fabric way and longer: read errors; 1.0 to 2.82 ns: right). Taken by the
  tuned clock the same data reads right at **10 of the 12 phase steps of a half period** (208 ps each: 2.1 of
  2.5 ns), found on the card in seconds (the scan by hand, branch `hs400_eye`), at the same rate.
- **The tuning (Linux, `sdhci-tz100`):** HS400 as HS200, by reading: the EXT_CSD at each of the sixteen
  receive points (eight PLL steps, the registers' rising or falling edge as the one for a clock's first
  half), the point taken that is farthest around the period from one that fails (the points are not all of
  the period: the steps reach a third of it, twice), then the receive latency by the hold test. The core
  asks for it after the switch to HS400 and whenever it tunes anew (`execute_hs400_tuning`). A read that
  failed is followed by a wait: the card may still be sending the block the host gave up. No enhanced
  strobe (the capability is taken off).
- **The strobe is the phase's reference** (after the first runs by reading; the next day's work). Its pin has
  input registers like the lines', on a clock of their own: the probe, the PLL's output 4, of the same rate,
  with its own phase (vendor register 0x110; a write steps that output only). The host counts how the probe's
  edges find the strobe (0x10C, and by windows of 4096 of the strobe's clocks, numbered, at 0x114). On the
  card the lines read right from about 1.5 steps after an edge of the strobe to 1.5 before the next, as the
  standard has it: so the receive clock takes a clock's first half a quarter period after the strobe's
  rising edge.
  - *Tuning:* the probe goes through its eight phases at each clock shift allowed (`tz100,hs400-clock-shifts`),
    an EXT_CSD read at each; where the strobe's level changes is its edge. The clock shift and the receive
    point are taken that put the receive clock nearest the middle with the edge in the probe's reach; then a
    read and the hold test for the latency. If no edge is found, by reading as HS200.
  - *Following:* once a second the driver looks at the last window of whatever the card was read for and
    steps the probe towards the edge; it goes to and fro over it. The receive clock is not touched. When the
    edge is `tz100,track-steps` (2: 0.4 ns) from where the tuning found it, or out of the probe's reach, the
    core is asked for a tuning, which it does before the next request (70 ms, in the middle of a read
    without an error).
  - Each PLL output steps through a third of a period only (8 steps of 24), which is why the probe is not
    fixed a quarter period from the receive clock but free, and why the clock pin's shift is part of the
    tuning.
- **On the card** (Linux from RAM, the driver as a module):
  - by reading (image f477f1f; four loads the same): `tuning: points 1100001111111111, point 11, latency 4`
    (HS200), then `HS400 tuning: points 1100000000001111, strobe HHHLLLLLHHHLLLLL, point 15 (4 steps from one
    that fails), latency 4`; both filesystems clean (`e2fsck -fn`), 1 GiB written (32 s) and compared, the
    scratch area whole (8.7 GB) read in 34.7 s, **250 MB/s**, no error. The hold test works in HS400 (by
    hand: latency 4 reads right with the clock held at random, 3 nearly, the others not).
  - by the strobe (images with the probe; every load): `the strobe HHHHLLLLLLL---- (steps -7 to 7), its
    falling edge at -3.5: clock shift 5, point 15 (step 14), the probe at 1`, latency 4: the receive clock
    half a step from the middle. 512 MiB written and compared and the scratch area read at clock shift 5:
    no error.
  - the following: through an 8.7 GB read the probe went between phases 1 and 2 each second, no tuning
    asked for, no error. The clock pin set a step earlier by hand (the card's whole output 208 ps earlier):
    the probe at 0 and 1 within two seconds. A second step: the edge out of the probe's reach, a tuning
    asked for and done in the read, which ended without an error. (With the first counts, 16 bits that
    pass over 3000 times a second at speed, the driver once asked for a tuning for nothing: hence the
    windows.)
  - at clock shift 5 the probe has 1.5 steps of room towards "earlier" and 5.5 towards "later" before a
    tuning must choose another shift.
- **Not known:** the eye cold and warm (the tuning's map tells, without a build: the bench's, with the
  user); the write side beyond these runs. **Not in the simulation any more:** the parts' HS400 tests of
  `emmc_link_tb`; HS400 is tried on the whole host (`emmc_host_tb`: the script with the clock held and the
  buffer register, and the sixteen receive points).

## The card's own system on our host, over warm restarts (2026-12-20)

The first time the card's root and data partitions were mounted through our host (image c1c0287, the driver
of d0e1b76 built into the kernel, HS400 tuned by the strobe). The kernel and the device tree
(`linux-emmc-own.dts`) came by TFTP with the one-shot of step 3, the kernel's command line the normal start's
(`root=/dev/mmcblk0p1 rauc.slot=A`, no root filesystem in RAM): U-Boot itself still reads the eMMC through
Efinix's controller, and the kernel on the eMMC is not this one.

| start | from | restarted by | came up on | |
|---|---|---|---|---|
| 356 | the normal system | `reboot` | our host, HS400 | answers 8 s after the reset; psud confirms the image, marks the slot good |
| 357 | our host | `reboot` | Efinix's controller | mounted clean; the test file's sum right |
| 358 | the normal system | `reboot` | our host, HS400 | |
| 359 | our host | `reboot -f`, the pins ours | Efinix's controller | the journals of both partitions recovered; the sum right |
| 360 to 362 | our host | `reboot`, the one-shot set from our host | our host, HS400 | three in a row; the sum right |
| 363 | our host | `reboot` | Efinix's controller | the card as it was |

- **The pins go back at a warm restart**, clean or not: after both, U-Boot read the eMMC through Efinix's
  controller (the host's reset by `io_peripheralReset`, and the driver's shutdown).
- **A card still in HS400 from the run before is initialised again** by our host: three starts from our host
  into our host.
- **The tuning at a start is the same every time**: `the strobe HHHHLLLLLLL----, its falling edge at -3.5:
  clock shift 5, point 15 (step 14), the probe at 1`, latency 4, done 0.58 s into the kernel's start.
- **What one host wrote the other reads**: 64 MiB of random bytes written to `/data` through our host (2.2 s)
  had the same sum through Efinix's controller and through ours over all the starts. Every file of the root
  read through our host in 1.1 s.
- No I/O error, no error of a filesystem, no tuning asked for anew in any of the runs. The unclean restart
  cost a replay of the journals, as it does on any host.

Not in this: a start from power-up; U-Boot on our host; the kernel from the eMMC; more than a minute or two of
light use a run. Those are the change of hosts (step 5).

## The change of hosts, its first step: Linux on our host from a slot (2026-12-20)

**Done: the card starts into slot B, which runs on our host in HS400.** Slot A, on Efinix's controller, is the
way back; U-Boot, the golden image and the boot code are as they were.

- `linux.dts` has `emmc1` in `emmc0`'s place (b20578f); `linux-emmc-efinix.dts` is the tree as it was. U-Boot's
  tree is not changed.
- The bundle: this branch built whole by Buildroot in its own checkout (`linux/build.sh`, the first build
  here: the submodules `linux/buildroot` and `linux/br2-efinix` had to be checked out; the signing key is the
  main checkout's, by `RAUC_KEY`). `update.raucb` version b20578f, 25 MiB; in its root: the kernel with
  `sdhci-tz100` built in, `linux.dtb` with our host, the FPGA image the card has (c1c0287, crc32 56a78a73:
  psud installs nothing). Only the FPGA's application image goes with a slot; the boot code and the golden
  image a build makes are never installed but by an upload.
- Installed with `rauc install` from the running slot A: slot B written, `BOOT_ORDER=B A`.
- **The start** (364): U-Boot reads the kernel from slot B through Efinix's controller, the driver takes the
  pins: `tuning: points 1100001111111111, point 11, latency 4`, `HS400 tuning: the strobe ... clock shift 4,
  point 15, the probe at 1`, `new HS400 MMC card` 0.60 s into the kernel, root and `/data` mounted, psud
  serving 6.7 s after the reset (7.6 s on Efinix's controller), the slot marked good.
- **On it:** 128 MiB written to `/data` (4.1 s) and read back the same; the whole eMMC (14.5 GiB) read in
  61.1 s, **254 MB/s**, no error; three restarts, each into slot B on our host, no error, the tries of both
  slots at 3.
- The strobe's edge was found at -3.0, -4.0 and -3.5 over the four starts (clock shift 4 or 5): where one of
  the probe's reads was not answered, the edge was taken half a step off, beside the step not got. The driver
  gives such a read again now (three times). In slot B since the bundle da79c57 (installed from slot A, so
  that slot A stayed Efinix's driver's): eleven starts (395 to 405), each with the edge at -3.5, clock shift 5,
  point 15, latency 4, no error.

Not done, and not to be done without the user's word: U-Boot on our host and the golden image (the flash: a
failed write is a JTAG session). Not tried: a start from power-up into slot B (the golden image first, then
the application image, then U-Boot), which is the user's to do; cold and warm.

## The change of hosts, its second step: U-Boot on our host, in the boot code's second slot (2026-12-20)

**Done: the card starts by our host from U-Boot on.** The application image starts the boot code's second slot
(B), whose U-Boot reads the kernel through our host; the golden image starts the first slot (A), whose U-Boot
is Efinix's controller's as before. The golden image and slot A are not written, and need not be: this is not
the plan's "U-Boot and the golden image in the flash, together".

- **How it was tried:** not from RAM with `go` (a second U-Boot started by the first gets the wrong start: the
  hart number, the other harts in the first's code) but as psud tries a boot code: `boot_update.bin` posted to
  `/update` goes into slot B and the application image tries it; if Linux and psud do not come up in the
  image's fallback time the golden image comes back with slot A, psud empties slot B and returns to the
  application image. That is what happened three times before it worked, each time by itself in a minute.
  For the trials Linux's slot A (Efinix's driver) was made the one to start (`rauc status mark-active`), so
  that the way back did not have to start a Linux that needs our host under the golden image, which has none.
- `uboot.dts` has `emmc1` in `emmc0`'s place (b9319a0); `uboot-emmc-efinix.dts` is the tree as it was.
- **What was wrong:** U-Boot reached its start script (a mark saved in its environment) and stood in
  `mmc dev 0`. A trace of its commands, kept in the boot loader's page of the memory (0x1edff100) and read
  from Linux after the way back, showed the card found and HS200 tuned in 30 ms, and then CMD16 with a block
  length of 0. Efinix's change to U-Boot's `mmc.c` (patch 0102) sets `read_bl_len` for an SD card only; for
  an eMMC it stays 0, which Efinix's driver gets by with and a host that sends the block length does not.
  An eMMC's is taken from its CSD again (in patch 0110).
- **On the card** (boot code crc32 62156a8a, built from the patches without the trace; confirmed by psud):
  U-Boot finds the eMMC in 30 ms (400 kHz, then HS200 with the tuning: two points read, three do not, eleven
  read), reads the kernel's 9 MB in 37 ms by ADMA2 (Efinix's driver: 13 MB/s, 0.7 s), gives the pins back, and
  Linux in slot B takes them: `the strobe HHHHLLLLLLL----, its falling edge at -3.5: clock shift 5, point 15`,
  HS400. psud serves 5.4 s after the reset (7.6 s when all was Efinix's controller's).
- U-Boot's tuning made Linux's driver's (the point farthest around the period from one that does not read;
  it took the middle of the longest run of points before): boot code crc32 05df05ec, tried as the one before
  with Linux's slot A the one to start, confirmed by psud, then three starts into slot B (408 to 410), no
  error, psud serving 5.4 s after the reset. It is what slot B of the boot code has now.
- Kept: the boot code slot B had before (crc32 fd3b590d), as it was read from the flash, in the card's
  `/data/keep/boot_b.before_own_uboot.bin`, and made an update file again
  (`linux/output/keep/boot_update.before_own_uboot.bin` of the checkout that built this, not in git).

**What this leaves to mind:**
- *An application image without our host must not meet this boot code* (main's images, as long as main has
  not this branch): its U-Boot asks registers nobody answers. The boot code of before goes back first.
- (Ended 2026-12-22 by the golden image of the third step, below.) *Under the golden image Linux's slot B does not start* (no host of ours in it; the driver's first read is
  not answered). The golden image is only reached when the application image fails; then U-Boot (slot A)
  tries slot B three times before slot A, and a try that hangs waits for a power cycle. A golden image of this
  branch would end that; it is the write the user has to ask for.
- A start from power-up with this boot code (start 381): the golden image and its U-Boot (slot A), the
  application image, U-Boot from slot B by our host, Linux in slot B on it in HS400; the journals of both
  partitions replayed after the power cut, psud serving 5.6 s after the reset, the slot marked good.
- Not tried: cold and warm.

**Twelve warm restarts of the whole of it** (starts 382 to 393: U-Boot from slot B by our host, Linux in slot B
on it; every third restart `reboot -f`, the pins ours when the reset comes):

| | over the twelve starts |
|---|---|
| Linux's slot and its host | slot B on our host, each time |
| the boot code | slot B, crc32 62156a8a, each time |
| HS400 | each time, tuned by the strobe |
| I/O errors, errors of a filesystem, tunings asked for anew | none |
| 32 MiB of random bytes in `/data`, their sum | the same after each restart |
| psud serving after the reset | 5.29 to 5.47 s |
| the slots' tries | 3 and 3 after each start |
| the journals replayed | after the four `reboot -f` only, both partitions |

In ten of them the strobe's falling edge was found at -3.5 and the clock shift 5 taken, in two (384, 393)
at -3.0 and the clock shift 4: a probe read not answered, as before (these twelve were with the driver of
b20578f; the one that gives such a read again came to slot B after them). Both read without an error.

## The change of hosts, its third step: the golden image (2026-12-22)

**Done: both FPGA images on the card have our host.** All from one build, 36ff1bf, with its timing met.

- **The bundle first,** into Linux's slot B from slot A (which stays Efinix's driver's). psud in slot B installed
  the application image the bundle carries (crc32 4e308dc6) and confirmed it. An application image uploaded
  alone would have been replaced by the slot's own at psud's next start.
- **Then tried:** three starts (414 to 416), 256 MiB written and read back the same, 48 MiB the same after a
  restart, no error; 247 MiB/s read with 4 MiB requests, about 190 MiB/s with 1 MiB.
- **Then the golden image** (crc32 9d013df1) through psud, which takes one only of the build that runs: 39 s,
  the flash compared with the file byte for byte. The one before is kept as the partition was read
  (`linux/output/keep/golden_mtd0.before_36ff1bf.bin` of the checkout that built this, not in git).
- **The power cycle** (start 417): the golden image, its U-Boot's switch to the application image, U-Boot and
  Linux's slot B on our host in HS400, the strobe's edge at -3.5; psud serving 5.6 s after the reset.
- **The strobe's edge moves:** at start 411, the card just powered, it was at -5.0 (`HH-LLLLLLLL----`, clock
  shift 6, point 15), 1.5 steps (0.3 ns) before the usual -3.5; seven minutes later the tracker had it at -3.5,
  half a step short of asking for a new tuning, and 6 GB read without an error. The cold is the likely cause,
  not shown. The tracker sees the edge only while the card is read: the strobe stands still otherwise.
- **Linux's slot B under the golden image** (the start between 417 and 419): the golden image reloaded by hand
  from Linux (0x52434600 to 0xe8100c88, the filesystems read-only first), U-Boot's `fpga_switch` left out once by
  a `bootcmd` that puts the stock one back before it goes on, psud held back for that start. U-Boot of slot A
  (Efinix's controller) loaded the kernel, Linux took the pins: HS400, the strobe's edge at -3.5; 64 MiB
  written and read back the same, 8000 MiB read at 245 MiB/s, no error. psud started then switched to the
  application image. Not tried: the same reached by an application image that fails.
- Cold tried on 2026-12-23, after a night off: the edge at -4.5, a step later within two minutes, no error
  (`issues.md` 29). Not tried: warm.

## The strobe as the clock after all, in registers of the fabric: tried, and the two ways compared (2026-12-20)

Beside the host above (the PLL's clock takes the lines, the strobe is its reference) the other way was built
and run: the branch `hs400_strobe_fabric` (from f84daf9, by a second session; its own account is in that
branch's copy of this file). Not merged.

**What it is.** The strobe's pin (a clock pin) drives a global clock straight, no multiplexer. The pins of CMD
and DAT have no input registers: their raw inputs go to registers of the fabric, for both hosts (`emmc_pins_in`
does the pins' DDIO registers over on `clk_200m_cal`; a pin gives its raw input or its registered ones, not
both). HS400's blocks and the CRC status of written ones are taken by registers on the strobe's two edges
(`emmc_strobe_in`, the two-clock FIFO of before), chosen by vendor register 0x100 bit 8; all else, and HS400
without that bit, by the tuned clock. The lines' ways through the fabric are asked 0.8 to 1.75 ns longer than
the clocks' (`set_input_delay` against both edges of both clocks), so the strobe's edge comes before the lines
change for it and takes what the card sent with the edge before: held lines are right after a clock held.

**On the card** (image 3a17b69, crc32 a67b7795, application image 46; Linux from RAM, the driver of f84daf9):
- it starts: confirmed by psud at the first try. Efinix's controller's HS200 map is `11100000`, point 0,
  margin 3, where the pins' registers give `00001111`, point 7, margin 4;
- our host by the tuned clock: `tuning: points 1111111111111000, point 6, latency 4` (HS200), `HS400 tuning:
  points 0000001111110000, point 8 (4 steps from one that fails), latency 5`; the scratch area (8.7 GB) read in
  34.8 s, no error;
- the strobe: its count (0x110) stands still at rest and goes 274 a block;
- by the strobe (bit 8): both filesystems clean (`e2fsck -fn`), the scratch area read in 34.6 s (251 MB/s),
  512 MiB written and compared, no error;
- the card's clock held at random (the hold test) with bit 8: the block reads right (by hand, at the two
  latencies that take the answer right);
- at a receive point where the tuned clock's block fails its CRC (0x602), the strobe's reads right, held or
  not: it is the strobe that takes the lines.

**The two compared.** Both run HS400 on the card at 250 MB/s with the card's clock held when the buffer fills.

| | the PLL's clock, the strobe its reference (`hs400`, c1c0287) | the strobe the clock, in the fabric (3a17b69) |
|---|---|---|
| HS400's receive point | found from the strobe's edge at the tuning, followed while the card is read | none for the blocks (the answers' as in HS200) |
| what the margin is | the eye by reading, on the card: 10 of 12 steps, 2.1 of 2.5 ns | the lines after the strobe's clock, by the timing report: 0.90 to 1.01 ns (fast corner), 1.39 to 1.55 ns (slow), in a window of 0.4 to 2.1 ns: 0.5 ns to either end |
| moved by | the PLL's steps, while it runs | a build with other constraints |
| the nine lines against each other | alike (the pins' registers: one timing for all in the interface's report) | 0.11 ns apart (fast), 0.17 ns (slow), by their routes |
| temperature | the strobe's edge is followed, a tuning after 2 steps (0.4 ns) | by construction as far as the lines' routes and the clock's network move alike: between the corners the difference moves 0.5 ns |
| Efinix's controller (the card's start) | as on main: map `00001111`, margin 4 | its inputs in the fabric too: map `11100000`, margin 3 |
| the driver | tunes by the strobe and follows it (a task a second) | nothing for the blocks; a tuning with bit 8 set finds every point reading |
| not known | cold and warm | cold and warm; where the card is between the two corners |

*Timing* (Efinity 2026.2, Ti135N484 C4, the application image; worst slack in ns, setup then hold; all met in
both). The two builds are not of one source: the left has the probe and its counters, the right is from before
them.

| clock | `hs400` c1c0287 | fabric 3a17b69 |
|---|---|---|
| `clk_200m` (the host) | 0.347 (rising to falling), 0.942 (rising to rising); hold 0.026 | 0.470, 0.880; hold 0.026 |
| `clk_200m_cal` (the receive clock) | 2.003; hold 0.046 | 0.067 (falling to rising), 0.123 (rising to falling), 1.778; hold 0.020 |
| `clk_200m_probe` | 1.653; hold 0.103 | (not there) |
| `emmc_ds` as a clock | (not a clock) | 0.086 (rising to falling), 0.149 (falling to rising), 2.6; hold 0.029 |
| the design's worst hold | 0.026 | 0.010 (`io_tseClk`, the Ethernet's) |

On the right the half period ways of `clk_200m_cal` and `emmc_ds` (0.07 to 0.15 ns of slack) are the
constraints that set the lines' ways, met as asked, not ways of the logic: they are the window above put as
slack.

*Logic* (the placer's resource summary and its estimate by module; XLR is the device's logic cell):

| | `hs400` c1c0287 | fabric 3a17b69 |
|---|---|---|
| our host (`u_emmc_host_own`) | 5042 XLR, 26 memory blocks | 5055 XLR, 27 memory blocks (of them `u_strobe_in` 132 and 1) |
| the pins' registers done in the fabric (`u_emmc_pins_in`) | (the pins' own) | 30 XLR |
| Efinix's controller | 7527 XLR, 15 memory blocks | 7480 XLR, 15 memory blocks |
| the design | 83072 XLR of 129600 (64.1 %), of them 5486 for routing; 410 memory blocks | 79501 (61.3 %), of them 2399 for routing; 411 memory blocks |
| global clocks | 12 of 32 (the probe one of them) | 12 of 32 (the strobe one of them) |

The hosts are the same size within a quarter percent; the designs differ by cells the router takes for its
ways (5486 against 2399), which is a build's own doing, not the logic's. The strobe's way costs a memory block
and 160 cells; the probe's costs its counters, in the host's 5042.

**What it comes to.** Both work. The PLL's way keeps the pins' registers (the lines alike, Efinix's controller
untouched), has its margin measured on the card and its point moved while it runs; it needs the tuning and the
following, which are built and ran. The strobe's way needs neither for the blocks, at the price of a margin of
half a nanosecond by the reports, set at the build, with all inputs in the fabric and the card's start changed
with them. Neither is tried cold or warm, which is what would decide between them.

## What is to be decided first

1. **The register set: SDHCI's.** The host looks to software like a standard SD host controller (version 3,
   ADMA2, 32 bit addresses). Linux's `sdhci` core and U-Boot's then do the protocol, the transfers and the error
   handling, and our part of the software is a glue file of some 200 lines in each. A register set of our own
   would need a whole host driver (Efinix's is 2400 lines in Linux alone) and would have its own faults to find.
   The price: SDHCI's registers have to be honoured exactly where the stock driver uses them.
2. **Our own VHDL**, as the rest of `fpga/source`: packages, record ports, VUnit testbenches with nvc, within
   what Efinity's synthesis takes (no out ports read, no `'range` of out parameters). An open core to read
   beside it and perhaps to test against: ZipCPU's `sdspi` repository has an SDIO/eMMC host said to do HS400
   with the strobe (from memory: Verilog, GPLv3, its own registers; to be checked before leaning on it).
3. **Enhanced strobe from the start, if the eMMC has it.** With it the answers on CMD come with the strobe too,
   Linux goes from high speed straight to HS400 and nothing is tuned: no PLL phase scan at all in the mode the
   card runs in. Plain HS400 (HS200 tuned with CMD21 first, the strobe for the data only) stays as the second
   mode, and HS200 as the third.

## The host

`fpga/source/emmc_host/`, one clock (200 MHz, PLL_BR1's `clk_200m`) for everything but the strobe's registers.

| part | what it does |
|---|---|
| registers | SDHCI's set on the AXI slot: command, argument, response, block size and count, transfer mode, present state, host controls 1 and 2, clock control, timeout, software reset, interrupt status / enable / signal, capabilities, ADMA address and error; beside them (vendor area) the receive phase, the strobe's delay, the eMMC's RST_n, a version |
| clock | the card's clock from a DDIO pin: 400 kHz, 25, 50, 200 MHz by counting, stopped between blocks without a short pulse; the pin on a second PLL output 90 degrees behind, so that DDR data sits in the middle of the clock's halves and SDR data (sent from the other edge) has its setup and hold |
| command | 48 bit commands with CRC7, answers of 48 and 136 bits, the timeout, busy on DAT0 |
| data out | 1, 4 and 8 lines, SDR and DDR, CRC16 a line (two a line in DDR), the CRC status and busy after each block |
| data in, clocked | the pins' DDIO registers on the phase-shifted PLL output (as now): legacy, high speed, HS200, tuned by CMD21 through SDHCI's tuning |
| data in, strobed | DAT0-7 and CMD in DDIO registers clocked by `emmc_ds` from its global clock pin; a small two-clock FIFO into the 200 MHz side |
| buffer | two-clock block RAM for some blocks each way; a read stops the card's clock at a block's end when the buffer is full |
| ADMA2 | the descriptor table walked and the data moved on the 128 bit AXI master |

The strobed input is the part that is new and the one to get right:

- The eMMC sends the strobe edge-aligned with its data (within 0.4 ns either side), so at the registers the
  strobe has to arrive about a quarter period (1.25 ns) after the data. The global clock network's own delay
  does part or all of it (as `rgmii_rxc` does for the Ethernet's receive side); the rest is trimmed with the
  pins' static input delay (`INDELAY` 0..63) and, if needed, the dynamic one. The numbers come from Efinity's
  timing report and the data sheet's delay step (not in the primitives guide: to look up).
- The strobe only runs while the eMMC sends. The last bits of a block have no strobe edge after them to move
  them on: the receive side counts the block's bits and takes the end from the held registers. The CRC status
  of a written block comes with the strobe, busy after it does not: DAT0 needs both paths.
- The path from the strobe's pin to the nine registers is constrained in the SDC as a source-synchronous
  input (it is not covered by any clock group now).

## Testing before the card

- A model of the eMMC in VHDL for the testbenches: the commands of an initialisation and of block reads and
  writes (0, 1, 2, 3, 7, 8, 6, 13, 16, 17, 18, 23, 24, 25, 12, 21), CRCs checked and made, the strobe with its
  skew, busy, a wrong CRC and a missing answer on request.
- Testbenches a part (CRC7, CRC16, command, data out, each data-in path, buffer, ADMA2 against an AXI memory
  model), then the whole host driven through its registers by the sequence Linux's sdhci uses, in each mode.
- Efinix's controller cannot be simulated here (encrypted for Efinity), so nothing is compared against it.

## Software

- Linux: `sdhci-tz100.c` on `sdhci-pltfm` (a patch directory for the kernel in `br2-tz100`): the clock, the
  HS400 and enhanced strobe bits of host control 2, HS200's tuning (the PLL phase scan, CMD21), RST_n.
  Device tree: `mmc-hs200-1_8v`, `mmc-hs400-1_8v`, `mmc-hs400-enhanced-strobe`.
- U-Boot: its sdhci driver with the same glue, high speed or HS200. A gain by itself: transfers by DMA where
  Efinix's driver has 13 MB/s.
- The watchdog's `storage_check` and RAUC stay as they are.

## Onto the card, over the network

The card must start from its eMMC through every step, so the new host is brought up beside Efinix's:

1. An application image with both hosts and a multiplexer on the eMMC's pins, Efinix's owning them after
   reset: the card starts as it does now, the golden image and U-Boot are not touched.
2. Linux started once from RAM (a one-shot U-Boot variable set with `fw_setenv`: Image, a test device tree and
   `rootfs.cpio.uboot` over TFTP; the normal start if TFTP fails), the eMMC not mounted, the test device tree
   naming our host, whose glue takes the pins. Tests write only above the partitions (from 6 GiB up).
3. In order: initialisation at 400 kHz; high speed 52 MHz, 8 lines; HS200 with tuning; HS400; enhanced strobe.
   For each: reads of data written in a mode already proven, writes read back in a proven mode, then both in
   the mode itself. For the strobe: the input delay swept and its window recorded, cold and warm.
4. Gate: clean passes over the whole scratch area in HS400, a strobe window with margin both sides, and a
   read rate worth the change against 152 MB/s. If not, the card stays as it is and nothing is lost but the
   work.
5. The change of hosts: Linux (a RAUC slot with the new driver and an application image without Efinix's
   controller, in one bundle; the other slot is the way back), then U-Boot and the golden image, which have to
   change together (a failed write there is a JTAG session). Decided when step 4 is passed.

## Order of work

1. Read EXT_CSD on the card (strobe support, the data sheet's rates) and the delay figures; settle the three
   decisions above.
2. The eMMC model and the command and data parts with their testbenches.
3. Registers, buffer, ADMA2; the whole host against the sdhci sequence in simulation.
4. The strobed input; timing constraints; an Efinity build with both hosts (size, timing at 200 MHz).
5. The glue for Linux; steps 1 to 4 of the card's part.
6. U-Boot's glue; the change of hosts.

It is the largest block in the FPGA sources so far (Efinix's controller is some 7,000 logic elements); the
model and the testbenches are about half of it.

## What is built

2026-12-17, in `fpga/source/emmc_host/`, simulation only (30 runs of 20 tests in clocked testbenches,
`python3 vunit_run.py 'lib.emmc_*'`; GHDL synthesises `emmc_host`, the buffer as a RAM):

| file | what |
|---|---|
| `emmc_host_pkg` | the parts' records, CRC7 and CRC16 (checked against known commands and blocks) |
| `emmc_clock` | the card's clock by counting (SDHCI's divider: 0 is 200 MHz), whole periods only |
| `emmc_sampler` | the lines as samples, one a rising edge of the card's clock |
| `emmc_strobe_in` | the lines as the data strobe clocked them in, as samples too: a two-clock FIFO, and the burst's last sample from the pins' registers |
| `emmc_command` | a command, its answer of 48 or 136 bits (clocked, or by the strobe), the timeout, CRC, index, busy on DAT0 |
| `emmc_data_out` | a block out on 1, 4 or 8 lines or two bytes a clock, its CRC status (clocked, or by the strobe) and busy |
| `emmc_data_in` | a block in on 1, 4 or 8 lines or two bytes a clock, block after block two clocks apart |
| `emmc_fifo` | the data buffer: 32 bit words in a block RAM, one clock |
| `emmc_adma` | ADMA2 (32 bit addresses): the descriptor table walked, the buffer's words to and from the memory on an AXI4 master of 128 bit beats, bursts to the 4 kB pages' ends, byte strobes |
| `emmc_sdhci` | SDHCI's registers (3.00), the interrupts, a transfer's blocks by ADMA2 or by the buffer register, the data timeout, the software resets; the vendor registers |
| `emmc_host` | all of them: the bus, the AXI master port, the pins' records |
| `emmc_rx_sync` | the pins' input registers (on the tuned clock) brought to the host's clock, on either edge |
| `emmc_pll_shift` | the receive clock's and the clock pin's phases set in the PLL |
| `emmc_bus_axi` | the registers on an AXI4-Lite slave in the peripheral clock |
| `emmc_axi_bridge` | the AXI master port in the memory port's clock (five two-clock FIFOs) |
| `emmc_host_soc` | the host as `tz100_soc_platform.v` takes it: plain ports, Efinix's pin names |
| `sim/emmc_model` | the eMMC: commands 0, 1, 2, 3, 9, 7, 8, 6, 13, 16, 23, 17, 18, 21, 24, 25, 12; legacy, high speed, HS200 and HS400 timing, the enhanced strobe; setup and hold of the host's bits checked; errors on request |
| `sim/emmc_pins_model`, `sim/emmc_link` | the DDIO pins and the parts joined, for the testbenches |
| `sim/emmc_axi_ram_model` | the system's memory behind the AXI port, its handshakes stalled at random |
| `sim/emmc_card_pins_model` | the card's pins as they are (one input register pair a pin, the receive clock's multiplexer with a short pulse when it turns) and the eMMC PLL's phase shift |

Tested through the pins against the model: the initialisation at 400 kHz, reads and writes at 25 MHz, 50 MHz
(high speed) and 200 MHz (HS200) on 1, 4 and 8 lines, the errors (no answer, wrong CRCs, a refused block, no
CRC status), and the tuning block over the eight receive phases (five pass, one window).

HS400, entered as Linux does (HS200, high speed, two bytes a clock, HS400) and with the enhanced strobe (from
high speed, the answers by the strobe): reads, writes, the errors, the card's clock held at random. Each with
the card's clock-to-strobe delay at 0.6, 1.5, 4.4 and 7.3 ns and the strobe's way to the pins' registers at
0.6, 1.25 and 1.9 ns (the lines are valid from 0.4 ns after the strobe's edge to 0.4 ns before the next). With
the strobe at 0.2 or 2.3 ns the tests fail, as they should.

The whole host through its registers, as an sdhci driver drives one (`emmc_host_tb`: `emmc_host_soc` with its
three clocks, the registers by AXI4-Lite, the card's pins as they are, the buffer made two blocks small): the registers themselves; the initialisation; reads and writes by ADMA2 at 25, 50 and 200 MHz
on 1, 4 and 8 lines and in HS400 both ways, with tables of pieces, links, data not at a beat's start and across
pages, more blocks than the buffer holds and a slow memory (the card's clock is held); reads and writes by the
buffer register; the errors (no answer, a wrong answer CRC, a wrong block CRC, a refused block, no CRC status,
a descriptor that is not valid, a table shorter than the blocks, data that never comes, a reset of the data
side in the middle of a read) and the transfers after each. Bytes beside the data in the memory are checked to
be untouched.

What came out differently from the plan above:

- **The clock is held at any whole period, not at a block's end.** The receiving parts count samples, not
  clocks: each rising edge the host launches gives one sample, taken `rx_latency` clocks later. A held clock
  then loses or doubles nothing, and the buffer can hold the card whenever it is full. The strobed input of
  HS400 can feed the same samples (the strobe stands when the clock does).
- **`rx_latency` has to be found in HS200.** The eMMC's output delay alone spans two clocks, so the latency is
  not known from the design. Without holds any value reads right; with holds only the true one and one clock
  less do (tested). The glue's tuning finds it after the phase: reads of the tuning block with the clock held,
  the largest latency that passes. At the divided clocks one setting a mode serves.
- **A block is a number of 16 bit words**: odd block lengths are not served (no eMMC command has one).
- **A transfer's start bit goes out on the same strobe as every other bit** (found in simulation: begun while
  the card's clock was high it was lost).
- **`emmc_data_out` counts the two clocks a block is owed after the write command's answer** (found with the
  clock held: the clocks that pass by themselves at a running clock were not there).
- **The strobed input knows nothing of blocks.** The plan had the receive side count a block's bits to find
  the end left in the pins' registers. Instead `emmc_strobe_in` gives the registers' content as the burst's last
  sample when the FIFO has stayed empty, and drops it when the strobe's next edge writes it after all. It then
  serves blocks, the CRC status and the answers alike, and a held clock is just a burst's end.
- **In HS400 the timeouts count the card's clocks**, not samples: without an answer there is no strobe and no
  sample.

- **The buffer has one clock.** The memory port is on `io_ddrMasters_0_clk` and the register bus on
  `io_peripheralClk`, the host on `clk_200m`; the plan had the buffer's RAM as the crossing. The host is one
  clock now (the buffer register needs the buffer on the bus's side as well), and the crossings are at its two
  ports: a bridge of two-clock FIFOs on the AXI master's five channels (`emmc_axi_bridge`), and the register
  bus's own (`emmc_bus_axi`).
- **What SDHCI has and the host does not**, for the glue to tell the sdhci core (the quirks' names from memory
  of Linux, to be checked):
  - no automatic CMD12 or CMD23 (`SDHCI_QUIRK2_ACMD23_BROKEN`, and not `..._MULTIBLOCK_READ_ACMD12`): the
    drivers send them themselves, as U-Boot's does anyway;
  - ADMA2 descriptors with addresses and lengths that are multiples of 4, tables at multiples of 8
    (`SDHCI_QUIRK_32BIT_DMA_ADDR`, `SDHCI_QUIRK_32BIT_DMA_SIZE`: the rest goes by the buffer register); no SDMA;
  - block sizes that are multiples of 4;
  - no tuning of its own (the execute tuning bit does nothing): the glue's tuning steps the PLL's phase and
    reads the tuning block, as the plan has it, and finds the receive latency after it.
- **The vendor registers**: 0x100 the receive latency (3..0), the enhanced strobe (8), RST_n (16, not wired
  on this card: the control register has it), the pins taken from the other host (24); 0x104 the receive
  clock's phase (2..0), the lines on its falling edge (3), the pins' registers taken on the host clock's
  falling edge (4), the clock pin's phase (10..8), a write sets the PLL; 0x108 "eMMC".

Assumed, to be checked on the card or in the documents:

- Efinix's DDIO resync order: out, HI on the pin first; in, HI and LO both changing on the rising edge, LO the
  falling edge before;
- the PLL's dynamic phase shift as `emmc_pll_shift` drives it (from memory of Efinix's Titanium interfaces
  guide, which is not at hand);
- the clock multiplexer's turning: taken as possibly giving a short pulse (the simulation gives one), not as
  glitch free;
- two bytes a clock on the bus (which byte on which edge, the two CRC16s a line, the CRC status a clock a bit)
  is from memory of JESD84-B51, in the host and in the model alike: a wrong reading would pass the simulation.
  To be held against the standard, ZipCPU's host or the card.

- the registers are tested by a sequence written from the SDHCI specification and memory of Linux's sdhci.c,
  not by the drivers themselves: what they insist on beyond it shows on the card.

## In the FPGA (step 4, 2026-12-17)

`tz100_soc_platform.v` has both hosts: Efinix's controller as before (slot 4, PLIC 21) and `emmc_host_soc` on
slot 6 (0xe9500000) with `userInterruptV`. The card's pins, the eMMC PLL's phase shift and the DDR master port
M_EMMC_HC are Efinix's after reset and ours when bit 24 of our vendor register 0x100 is set: a driver sets it
when the other host is at rest. The eMMC's RST_n stays the control register's (slot 5).

**The pins stay as they are for Efinix's controller**, which is also what our parts want: the lines' output
registers on `clk_200m` inverted and the clock pin's on `clk_200m_shift` inverted put the clock pin a quarter
period behind the lines with a clock shift of 6 of the PLL's steps (the steps are 15 degrees on this card,
208 ps: main's `bringup/emmc_timing.py`; 6 is our vendor register 0x104's reset value, Efinix's driver uses
3).

**One receive clock, by a clock multiplexer.** A pin has one input register clock. The bottom clock
multiplexer's dynamic multiplexer 0 makes `emmc_rx_clk` of the tuned `clk_200m_cal` (as before) or of the
strobe on its global clock pin (`emmc_ds`, GPIOB_P_21). Found with Efinity's interface checks:

- the chip takes the strobe pin and PLL_BR1's output 2 on one dynamic multiplexer: this is in `gen_peri.py`;
- a second one (CMD on its own) does not fit: with both, PLL_BL2's outputs 1 to 3 (`io_tseClk`,
  `psu_clk_200`) cannot be routed, only its outputs 0 and 4. So CMD and DAT share the clock;
- the multiplexer has eight clocks to give and they are all taken: `clk_200m_cal` is no clock of the fabric
  any more, Efinix's controller has `emmc_rx_clk` for it.

The host turns the multiplexer to the strobe only while something comes by it: a read's blocks, a written
block's CRC status (from the block's start), and with the enhanced strobe a command's answer. Busy and, without
the enhanced strobe, the answers are read by the tuned clock. What follows for the modes:

- **with the enhanced strobe everything timed comes by the strobe**, and the tuned clock only reads levels
  (busy): nothing needs tuning, as the plan hoped;
- **without it** a read's answer comes by the tuned clock and its blocks by the strobe: the multiplexer is
  turned when the answer is in, and the card must not start the data in the some 20 clocks (100 ns) after the
  answer's end that it takes. The standard allows a card to (N_AC from 2 clocks); a card that reads NAND does
  not. If this one's EXT_CSD has no enhanced strobe, this is the first thing to measure.

**The receive phase**: 8 steps of 208 ps reach 1.46 ns of the 5 ns. Bit 3 of 0x104 takes the lines on the
receive clock's falling edge instead (2.5 ns on), bit 4 takes the pins' registers on the host clock's falling
edge: with them a sampling point is within 0.52 ns of any place in the period.

**The strobe's delay to the pins' registers**, from Efinity's interface timing report (C4, minimum and
maximum): the pin to the clock network 0.58 to 1.40 ns, the network to the registers 1.15 to 1.77 ns, less the
lines' own way in (0.41 to 0.62 ns): the lines are taken 1.3 ns (fast) to 2.55 ns (slow) after the strobe's
edge, where they are valid from 0.4 to 2.1 ns. The fast corner is inside, the slow corner is not: the lines
need an input delay of some 0.5 to 0.7 ns (the pins' `INDELAY`, 0 to 63 steps; the step's size is not in the
documents at hand, and the interface report does not show it). It is 0 now, because a delay moves Efinix's
controller's tuning window too, whose scan sees only 1.46 ns.

**The build** (`./build.sh peri`, `ips`, `compile`; Efinity
2026.2, Ti135N484 C4, application image): all steps pass, the timing is met on every clock.

| | |
|---|---|
| the host of our own (`emmc_host_soc`) | 4900 logic elements, 27 memory blocks (8 the data buffer, 19 the AXI bridge's FIFOs) |
| Efinix's controller | 7496 logic elements, 15 memory blocks |
| the whole design | 81973 of 129600 logic elements (63 %), 411 of 960 memory blocks |
| `clk_200m`, the worst setup slack | 0.37 ns: a line's output enable to its pin's register, half a period (rising to falling edge) through the two hosts' multiplexer; 0.90 ns within the fabric |
| `emmc_rx_clk` | 2.07 ns |
| hold, every clock | met |

Not constrained yet: the way from the pins' input registers to `emmc_rx_sync`'s registers (the receive clock
and `clk_200m` are in asynchronous groups, as Efinix's design has them). It has to be short and known for the
software's choice of the capture edge (0x104 bit 4) to mean something: a maximum delay there, and the edge for
each phase from the timing report.

## Linux's glue (step 5, 2026-12-17)

The branch is on top of main (rebased 2026-12-17: Linux 7.3.8, the eMMC's 15 degree fix, the build scripts'
fixes).

- **`sdhci-tz100`**, kernel patch 0030 (`linux/br2-tz100/board/tz100_psu/linux/patches`): on `sdhci-pltfm`,
  250 lines. It checks the host's "eMMC" register, takes the pins (0x100 bit 24), sets the PLL's phases, and
  tells the sdhci core what the host does not have: `SDHCI_QUIRK_32BIT_ADMA_SIZE` (a request whose pieces are
  not whole 32 bit words at such addresses goes by the buffer register), `SDHCI_QUIRK2_ACMD23_BROKEN` (the core
  sends CMD23 itself; the automatic CMD12 is off without its quirk), `SDHCI_QUIRK2_PRESET_VALUE_BROKEN`.
  Compiled against main's Linux 7.3.8 tree without a warning; the patch applies there. Not built into an
  image and not run.
- **Its tuning** (HS200): the tuning block read at the receive clock's 16 points (8 PLL steps in each half of
  the period), the middle of the longest run taken; then the receive latency: the host's hold test on (0x100
  bit 12: a read's card clock held one clock in four at random), the tuning block read at each latency from
  15 down, the first that reads right taken. Simulated as the driver does it (`emmc_host_tb`, "the receive
  latency is found"): with the hold test only the true latency and one less read right, without it all do. A
  hold test of every fourth clock let the latencies four apart through as well: found there, hence at random.
- **The enhanced strobe**: the core's `hs400_enhanced_strobe` sets 0x100 bit 8; leaving HS400 clears it.
- **Device tree**: `emmc1` (0xe9500000, PLIC 22) in `tz100_psu.dtsi`, disabled; `linux-emmc-own.dts` is
  `linux.dts` with `emmc1` in `emmc0`'s place, built beside it as `linux-emmc-own.dtb`. Its properties for
  what the card has to tell: `tz100,clock-shift` (6), `tz100,rx-point` and `tz100,rx-latency` for the modes
  without a tuning (11 and 4, the simulation's), `tz100,capture-falling` (0).
- **Kernel configuration**: `CONFIG_MMC_SDHCI`, `_PLTFM`, `_TZ100` beside Efinix's driver.

What the glue's defaults do not know, and the card will tell:

- the receive point and latency at 400 kHz to 50 MHz (legacy, high speed): any point reads at 400 kHz, so an
  initialisation shows itself; high speed's window is to be scanned by hand (the properties);
- which capture edge goes with which point (the unconstrained way from the pins' registers, above);
- Efinix's own tuning on the card reads 00011111 over the first half's 8 points with its clock shift of 3
  (main's device tree): our scan should find the same edge about three steps later with our shift of 6.

## U-Boot's glue (step 6, 2026-12-17)

- **`tz100_sdhci`**, U-Boot patch 0110 (`linux/br2-tz100/board/tz100_psu/u-boot/patches`): on U-Boot's sdhci
  with ADMA2, 200 lines. The same pins, phases and tuning as Linux's driver; up to HS200. It gives the pins
  back to Efinix's controller before the operating system starts (a Linux with Efinix's driver still works
  after it; `sdhci-tz100` takes them itself). Compiled with the card's U-Boot 2026.10 configuration without a
  warning; the patch applies. Not built into a U-Boot, not run.
- **Device tree**: `uboot-emmc-own.dts` is `uboot.dts` with `emmc1` in `emmc0`'s place and without HS400. The
  defconfig builds `uboot.dts` as before: the card's U-Boot does not change until the change of hosts.
- **U-Boot's configuration**: `CONFIG_MMC_SDHCI`, `_ADMA`, `_TZ100` beside Efinix's driver.
- Found while reading U-Boot's sdhci: it stops reading the buffer register at transfer complete, so the host
  gives transfer complete to such a read when the software has taken the last word, not when the card has
  sent it (`emmc_sdhci`; Linux reads the buffer first either way).
- U-Boot's ADMA2 takes a buffer as it is: one at an address that is not a multiple of 4 ends in the host's
  ADMA error (Linux sends those by the buffer register). The kernel's and the bundles' load addresses are
  whole words.

**The change of hosts** (not done: it is decided at the gate below, with the card):

1. Linux: a bundle whose slot has `emmc1` in `linux.dts` (what `linux-emmc-own.dts` is now), with the
   application image of both hosts. The other slot, with Efinix's driver, is the way back, and U-Boot still
   reads the eMMC by Efinix's controller: nothing in the flash changes.
2. U-Boot, tried from RAM first: a U-Boot built with `uboot-emmc-own.dts`, loaded by the card's own U-Boot
   over TFTP and started with `go` under the application image. It shows the driver, HS200's tuning and the
   read rate (Efinix's: 13 MB/s) without a write to the flash.
3. U-Boot and the golden image in the flash, together: a U-Boot that names `emmc1` finds no host in a golden
   image without one (an access to the empty slot 6 is never answered), and the card then does not start. A
   failed step here is a JTAG session, so it comes last, when the application image has run with our host for
   a while; until then the golden image and U-Boot stay as they are and the card always starts by Efinix's
   controller.
4. Efinix's controller out of the images (7500 logic elements, the pins' and the memory port's multiplexers),
   when nothing starts by it any more.

## On the card, when it is powered (the plan's "Onto the card", steps 1 to 4)

Steps 1 to 3 are done. In order:

1. `mmc extcsd read /dev/mmcblk0` on the running card (or the kernel's `ext_csd` in debugfs when it has one):
   byte 184, the enhanced strobe. It decides between the two HS400 modes above. Done 2026-12-19: it reads 1,
   so HS400 goes with the enhanced strobe, everything timed by the strobe.
2. The application image of this branch in a bundle with the root filesystem it has now (both hosts, Efinix's
   owning the pins): the card must start and run as before. This alone tries what the image changes for
   Efinix's controller: its input registers on the clock multiplexer's output. Its tuning map tells (the kept
   log).
   **Tried 2026-12-19, failed.** The image of cb4388e (crc32 f9ff11bc, timing met) put in slot A's place for
   the bundled image (`/usr/share/psud/fpga/application_update.bin`; the one it had, 55d82633, is kept in
   `/data/keep`), psud restarted: installed as application image 25, switched to as a first try, and some
   34 s later the card was back under the golden image: "the reload to FPGA application image 25 came back to
   the golden image". The image did load (the 30 s timer is its own), but no kernel started under it: the
   start count went from 304 to 305 only, and the console kept in memory was still start 304's. So it stopped
   in the boot loader, OpenSBI or U-Boot, where nothing is kept; U-Boot reads the kernel from the eMMC through
   Efinix's controller, whose inputs this image puts behind the clock multiplexer. Not known which. The card
   is as before it: golden image, slot A good, image 25 marked failed and not tried again.
   **The control, the same evening:** the image it had (55d82633, e2972cd's build) put back as the bundled
   one and psud restarted: installed as application image 26, started at the first try, confirmed, the card
   on the application image again (start 306). So application images start today, and what stopped image 25
   is in this branch's image, not in the card's state.
   **Found and fixed, 2026-12-19.** Trial images, each started by psud as step 2 was:
   - the pins' registers on `clk_200m_cal` without the multiplexer (branch `hs400_no_mux`): starts. So it is
     the multiplexer. Our host's registers read on the card as the simulation has them (0x108 "eMMC").
   - the multiplexer's output counted by a register, the pins not on it (`hs400_mux_probe`): no clock for any
     select, with the strobe's pin on input 0 and `clk_200m_cal` on input 1.
   - a fabric clock that can be stopped on input 0 in place of the strobe (`hs400_mux_probe2`): the
     multiplexer's select is binary (0 input 0, 1 input 1); **it leaves an input only on that input's own
     edges** (input 0 standing: it cannot be turned to input 1; when input 0 runs again it turns), and it
     **lets the first two edges of the input it turns to go by** (a burst of 8 after a turn: 6 arrive).
   So with the strobe's pin on input 0, standing from power-up, the multiplexer never got to the tuned clock:
   the pins had no receive clock and U-Boot could not read the kernel.
   The fix: the strobe is an ordinary input (`emmc_ds`), OR-ed in the fabric with a pump clock of our host
   (`emmc_rx_clock.vhd`, 50 MHz, stopped low between periods) and that goes to input 0 as the multiplexer's
   "core clock 3" (`emmc_strobe_clk`). The pump runs whenever the tuned clock is wanted (from power-up too),
   for 6 periods after a turn to the strobe (the two edges that go by are the pump's, not the strobe's), and
   from a turn back on. Vendor register 0x10C shows the receive clock (bits 31..16 a count of its activity)
   and turns the multiplexer by hand (bit 2, select bits 1..0, the pump bit 4): not on a system running from
   the eMMC, it takes Efinix's controller's clock away.
   The image with this (318833b, crc32 1e50cf1f): application image 30, started at the first try, confirmed;
   Efinix's tuning map `00001111`, point 7, as without the multiplexer; writes pass; by 0x10C the receive
   clock runs on the tuned clock, follows the pump on the strobe's side, stands with the pump off, and comes
   back by itself when released.
   What it costs: the strobe's way to the registers now goes through the fabric. The tools make it 0.6 ns
   (fast) to 1.0 ns (slow) when left alone, and any length asked for (`set_min_delay`/`set_max_delay` in
   `fix_peri.py`: 0.9 to 1.6 ns now); the lines' own way to the registers is 0.4 to 0.6 ns longer than the
   clock's; the multiplexer's delay is not reported. The registers want the strobe a quarter period (1.25 ns,
   within 0.4 to 2.1) after the lines, and the fabric's delay moves by half as much again from fast to slow:
   step 4 has to find where it is. The pins' `INDELAY` takes 0 to 15 only, 42 (fast) to 63 ps (slow) a step
   by the interface's timing report: a trim of under 1 ns, of the lines and not of the strobe.
3. Linux from RAM with `linux-emmc-own.dtb` and this branch's kernel (a one-shot U-Boot variable, TFTP; the
   normal start if anything fails): the eMMC not mounted, `sdhci-tz100` bound. The initialisation at 400 kHz,
   then each mode in the plan's order, reads and writes above 6 GiB only.
   **Done 2026-12-19.** How the start from RAM is made, and what it took:
   - U-Boot's environment gets `ram_boot`, `ram_try` and a `bootcmd` that runs `ram_try` before `rauc_boot`
     (`fw_setenv`); `ram_once=1` makes one start from RAM, the flag is cleared and saved before anything is
     fetched, and psud puts the stock `bootcmd` back at the next good start. A fetch that fails falls through
     to the normal start.
   - One file by TFTP at 0x08000000: the kernel, the device tree at +16 MiB, the root filesystem (a plain cpio)
     at +17 MiB, given to the kernel on its command line (`initrd=0x09100000,<size>`), `booti` without a
     ramdisk. **Not as a ramdisk of U-Boot's:** U-Boot moves that to the top of the memory, which is the
     kernel's CMA area: the kernel gave the pages out while it unpacked the archive from them ("Initramfs
     unpacking failed", an oops in the page lists), and with its watchdog off (the driver stops it at its
     probe) the card stood until a power cycle. Twice.
   - The test kernel leaves U-Boot's watchdog running until a daemon feeds it; the start script
     (`rdinit=/init_emmc`: network, avahi, dropbear, the watchdog daemon, nothing mounted, no psud) restarts
     the card after 6 minutes unless `/tmp/stay` exists, and after 45 whatever. The console kept in memory
     (ramoops) of a failed start is in `/data/log/starts` after the normal start that follows.
   - The driver as a module, loaded by hand. The files are not in the repository (the build tree's
     `linux/output/ram`): to be made scripts of `bringup/` if this is done again.
   **The host had no reset:** its owns-the-pins bit would have outlived a restart, and U-Boot reads the eMMC
   through Efinix's controller. It takes `io_peripheralReset` now (checked on the card: a register written,
   a restart, the register 0), and the driver gives the pins back at a shutdown.
   **What ran** (image 5ab01d6, the eMMC 016G01, sectors above 8 GiB written only):
   - 400 kHz, high speed and HS200 with the driver's tuning (points `1100001111111111`, point 12, latency 4):
     the partition table, `e2fsck -fn` of root and data clean, 128 MB read twice the same, 64 MB written and
     read back the same.
   - HS400 (commands on the tuned clock, blocks and CRC status by the strobe): 1 GB read twice the same,
     200 MB written and read back the same, no error; **512 MB read in 2.14 s, 239 MB/s** (O_DIRECT, 4 MiB;
     152 MB/s was HS200 on Efinix's controller); writes 28 MB/s, the eMMC's.
   - HS400 with the enhanced strobe (image 4f37b9a; answers by the strobe too): "new HS400 Enhanced strobe
     MMC card"; 1 GB read twice the same, both filesystems clean, 200 MB written and read back the same, no
     error of the host's; **1 GB read in 4.14 s, 247 MB/s**; 200 MB written in 6.0 s.
   **The strobe is late at the pins' registers: 5.4 to 6.1 ns after the lines**, through the fabric, the
   clock multiplexer and the clock network (no report has the sum). At 200 MHz that is more than a period:
   the strobe's edge for a clock finds the next clock's bits, so a start bit is never sampled and one sample
   follows each end bit. At 52 MHz it is well within a period and nothing is different. How it was found:
   - read by hand into memory, a block came whole but from its third byte on, while all 274 edges of the
     strobe reached the receive clock; the strobe's first words (vendor registers 0x110 to 0x124) show its
     edge for a clock with the next clock's bytes;
   - an answer by the enhanced strobe came with its start bit (the samples given, 0x128: `0D000009`) when
     Linux asked for the card's status at 52 MHz, right after turning the enhanced strobe on, and the next
     one, at 200 MHz, without (`0C000010`).
   (This page said for a while that the eMMC's strobe for data is a clock behind and an answer's is not, and
   that the delay is not the card's: wrong, read from that one answer at 52 MHz.)
   The host has it as a setting (vendor register bit 9, `tz100,strobe-late`), which counts while the card's
   clock is undivided: what comes by the strobe begins with its first sample, and the sample after its end
   is given to nobody. Its cost:
   **the card's clock cannot be held in HS400.** The strobe's edge is with the next clock's bits only while
   the clock runs on; held, a clock's bits would be lost and another's come twice. So the host does not hold
   it then, and a buffer that cannot take a word ends the transfer with a data error: reads by ADMA2 only
   (Linux and U-Boot both), not a slow read of more than the buffer through the buffer register.
   **The margin known so far:** HS400 read right with the strobe's way through the fabric at 1.0 to 1.55 ns,
   at 1.37 to 2.1 ns and at 1.83 to 2.82 ns (fast to slow corner, as built), so about 1 ns of room at room
   temperature, of a window of 1.7 ns; `fix_peri.py` asks for the middle (1.3 to 2.0 ns). A fabric delay
   moves with temperature and voltage, and nothing here measures that yet.
   Not in the simulation: an answer by the strobe at a divided clock (the switch between the two ways of
   taking it is tried on the card only).
4. With HS400 running: the strobe's delay through the fabric (the two constraints in `fix_peri.py`) and the
   lines' input delay (`INDELAY` in `gen_peri.py`, 0 to 15) against read errors, a build a value, cold and
   warm.
   **Begun 2026-12-19, at the working point** (image 4f37b9a, the strobe's way 1.37 to 2.1 ns, HS400 with the
   enhanced strobe, Linux from RAM):
   - the scratch area whole (6 GiB to the end, 8.7 GB) read in 35 s without an error: **248 MB/s**;
   - 2 GiB written (68 s, 30 MB/s: the eMMC's) and compared chunk by chunk: no difference.
   So the gate's clean passes and its read rate are there (152 MB/s was HS200 on Efinix's controller).
   **The window, at room temperature: being measured.** Nothing turns the strobe while the card runs, so a
   point is a build: the strobe's way asked longer (to 3.6..4.3 ns) for the one edge, as short as the tools
   make it with the lines' input delay at 0, 8 and 15 steps (`EMMC_INDELAY` in `gen_peri.py`, about 60 ps a
   step) for the other; each installed, started from RAM and read 1 GB in both HS400 modes (the branch
   `hs400_window`, a commit a point). Cold and warm are the bench's, with the user.

## What is not known

- Whether HS400 is faster on this card by enough: the eMMC's own read rate above 150 MB/s is not measured,
  and writes are likely held by the eMMC, not the bus.
- Whether the device's and the pins' delays leave a strobe window with margin over temperature (no chamber
  here: cold and warm on the bench only).
- How much of SDHCI the stock drivers insist on beyond the list above: found by the simulation of their
  sequence and then on the card.
