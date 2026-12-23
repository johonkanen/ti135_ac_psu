# Next

Written 2026-12-05, brought up to date 2026-12-06. `issues.md` has the card's state, `PLAN.md` what is left to do.

## Where the work stands (2026-12-06)

- MODULES_PLAN.md's tasks 1 to 4 are done and checked on the card. Task 5 (PLAN.md, section 2): step 1 (the
  bridges' drivers apart from their tests, bd1186c) is built, proven equivalent in simulation and checked on the
  card without the power stage (the card now runs 5173227, which includes it); its bench check with the user comes before step 2. The
  precharge margin is to be in volts (decided 2026-12-06, part of step 3).
- PLAN.md holds only what is left; what was done is in `git show 222ef6f:PLAN.md` and the commit messages.
- The hangs after installs (issues.md 12) were reboots on the application image with the measurement log still
  writing into the memory U-Boot uses; fixed in 5173227 (the card runs it, confirmed). The card was off the
  network for two minutes once on 20737c1 (issues.md 13).
- At the bench (2026-12-06, the baseboard connected, 120 V input): the gate supplies, the DHB's precharge, run and
  voltage control at no load work (issues.md, Proven). The DHB needs its secondary inverted (issues.md 15): the
  default since 096f7aa, which the card runs (installed and confirmed 2026-12-06; register 787 reads 1). Next
  with the user: the DHB's wider limits and a load (PLAN.md, section 1). The bench was left with the gate
  supplies off and the secondary DC link still charged (78 V, draining slowly).
- Stopped 2026-12-07 evening. The card runs 260ce4b (192.168.1.108), gate supplies off at the stop, the
  secondary precharged earlier (drains). Built and installed but NOT yet run with the bridges switching: the
  per-edge offsets of the sync voltage reading (registers 1155 / 1156, -68 / +68 counts = -+4.15 V).
- Done today (issues.md 21): the sync voltage and the mid current were each read after one of leg 1's edges and
  jumped at a duty of 0.5 (8.3 V, 0.19 A); beaecb9 reads after both edges (two sync conversions a period, the
  mid current (a + 2b + c) / 4 of the start's and middle's samples, the observer comparing at the period's
  start). Open loop -15 .. +15 V then one line, v = 1.064 u - 1.01 V; the +-10 V closed loop settles at +-10 V.
- Tuned (psud's defaults, cff8d52 and ff4a890; also saved on the card): the observer's model fitted to the bench
  (0.873 mH, 18.75 uF, 0.83 ohm), its voltage loop 200 Hz; the control 2000 / 1500 Hz, the voltage PI's zero 0.3,
  prefilter 1000 Hz. +-10 V: to 9 V in 425 us, the reading's peak ~10.3 V (9 edge average).
- +-30 V (before 260ce4b): stable, 375 us to 27 V, current peaks 4.2 A, but where a part of the period is under
  10 us one edge's reading is left out: du +2.7 / -5.1 V, the output likely ~+27 / -25 V (a meter would tell);
  with 50 ms halves the observer's error settles to the noise in ~10 ms. 260ce4b's per-edge offsets should fix
  both (a replay: du +0.5 / -0.2 V).
- 2026-12-08 at the bench (260ce4b): the per-edge offsets work. Open loop -50 .. +50 V: v = 0.998 u - 0.96 V, every
  point within 1.1 V, no jump where one edge's reading is left out (from about +-20 V at a 98 V link). The +-30 V
  closed loop (5 ms halves): du -0.99 / -0.86 V in the two halves (before +5.8 / -7.9 V), the reading's peak
  31.6 V (before 36.3), to 27 V in 425 us, current peaks 4.3 A. control_i_max is now 4 A on the card (saved).
  Open loop runs leave the filter charged (a stopped bridge does not discharge it): a run after one that ended
  at 30 V tripped at -9.6 A; a discharge run (half the end voltage, then 0 V) before each run, steps of 25 V at
  most. The precharge registers are the FPGA's defaults after a start (20 ms, 200 ns, 5 V: not enough from 0 V;
  psud does not set them): 781 = 75000, 785 = 252 as on 12-07, and the user wants the ramp: a short pulse
  widening until charged (782 = 10, 784 = 75 set, not yet seen from a discharged link).
- 2026-12-08 evening: the +-50 V closed loop runs with control_i_max 3.3 A (saved on the card; at 4 A the first
  reversal tripped at 5.23 A: the mid current 4.6 A plus the ripple): to 45 V in 600 / 650 us, the reading's peak
  52 V, level 49.2 V, du -1.2 / -2.0 V, current peak 3.84 A.
- The input boost works on this card (leg 2 switching): 110 -> 118 V through the precharge resistor at a duty of
  0.047, and the supply's start (0d54d03): the boost to 130 V through the resistor (250 ms), off, the bypass
  relay closed (gpio_bypass_rly_isolated: it is the one over the precharge resistor, between vac_in and
  vfilt_in; gpio_bypass_rly_iso changed nothing), 100 ms (the link 130 -> 123.5 V, the input 121 V), the boost
  again, the DHB. With the relay closed the primary held 129.2 .. 130.5 V through the DHB's precharge (112 V
  without) and the secondary charged 84 -> 130 V in 200 ms, to within 0.1 V of the primary (8 V short without:
  issue 16's sag). Idle held 6.5 s, both links 130 V, the boost's duty ~0.1. Settings: boost_v_ref 130,
  boost_limit 140, boost_d_max 0.2, dhb_overvoltage 150 (saved on the card); the DHB's margin was 252 by hand,
  the default (84, 5 V) not yet tried with the relay.
- 030bf21f: the relay pins named (precharge_bypass_relay on gpio_bypass_rly_isolated, unused_relay), psud's
  dhb_margin (15 V: register 785 read 253 in a start). Seen with the boost running, both for later: the panel's
  button colours flicker (issues.md 23), vac_in's readings noisy (issues.md 24).
- link_sync (bd23775, off by default: registers 1420..1422), swept on the bench at idle (130 V, the boost and
  the DHB): single readings' sd, V: vdc_in 1.18 free -> 0.26 .. 0.45 synchronous (0.65 on an edge), vdc_out
  1.06 -> 0.20 .. 0.26. With it on the free running positions are as quiet (0.36 .. 0.46): each sync
  conversion restarts the round, so the whole round follows the DHB. The reading's mean moves with its place
  in the DHB's period, 126.5 .. 134.1 V around 130 V (vdc_out 127.0 .. 132.1 V): two plateaus within 0.6 V
  (1.3 .. 3.0 us and 5.2 .. 6.3 us after the gate's rise, the lead's 3 us counted), the edges' pickup at ~0.5
  and ~3.8 us. A delay of 416 clocks (6.33 us): vdc_in 130.03 V sd 0.31, vdc_out 129.96 V sd 0.21. The cost:
  the free running readings 103 k -> ~68 k a second a position (the secondary ~48 k). Not yet: the readings
  the control and the protection use taken from it, the output bridge's requests beside it (bit 1 replaces
  them), the DHB at 160 kHz. The network dropped twice in the sweep (issue 13: 25 captures of 1 MB over one
  /ws, then a new /ws connection); the supply is then powered off by register (1340 = 4, 760 = 0).
- The DHB at 160 kHz (373bdb0), a start to idle on the bench: the gate's period 6.2500 us, 4.0000 to the boost's,
  the boost gate's rise 4.80 .. 4.88 us after the DHB gate's through the capture; both links up, no trip, i_dab
  +-0.6 A, the boost's duty ~0.1. But the secondary's reading (vdc_out) is now 126.7 V with the primary at
  130.0 V (129.75 V once the DHB stops), and the DHB's controller sits at its limit (+0.05, 16 counts): the
  secondary ADC's round is restarted by the output bridge's sync requests (40 kHz, also with the output off),
  so at 160 kHz every vdc_out reading falls at one place of the DHB's period (0.6 .. 1.25 us after the gate's
  rise in this run: sd 0.23 V, but on the edge's pickup, 3.3 V low), and that place changes from run to run
  (the carriers' starts are not aligned). vdc_in's readings still fall all over the period (mean 129.99 V).
  Next: the DHB's carrier started at a set place of the 40 kHz period (a register), then the place chosen so
  that the links' readings fall on a plateau (link_sync's sweep: 1.3 .. 3.0 us and 5.2 .. 6.3 us).
- 2026-12-10: 1bf15d1 installed (the DHB's start aligned, register 789 = 0x1000). Two starts: the boost gate's
  rise 6.12 us after the DHB gate's in both, vdc_out's readings at 2.00 us of the DHB's period in both, 129.94 V
  (sd 0.23). The offset swept in six starts (0, 130 .. 650 clocks: the readings' place moves 1.04 us a step):
  the loop holds the READING at the primary's (129.94 .. 129.98 V) wherever it is taken, so its error shows as
  the reading after the stop instead: 129.75 V at the places 2.00, 3.04 and 6.16 us (offsets 0, 650, 260),
  129.51 V at 5.12 us (390), 127.85 V at 4.08 us (520: the reading 2 V high while running), and at 0.96 us
  (130) the reading 128.39 V with the controller at its limit. Offset 0 stays the default (2.00 us, 1 us from
  the bad place). The controller's phase at idle is 14 .. 16 counts of its limit of 16 (psud's +-0.05): little
  room. Still open: with the output bridge running its sync requests follow its edges, so vdc_out's place in
  the DHB's period will move with the duty: the links' readings from link_sync beside the output's requests.
  The bench scripts are now in bringup/bench (psud_ws.py, start_idle.py): the scratchpad was cleared.
- Stopped 2026-12-08 late, the lab supply turned off (the card unpowered). The card has 373bdb0 (the DHB at
  160 kHz, its start not aligned: vdc_out reads a few volts off while the DHB runs). Built but NOT installed:
  the DHB's start aligned to the 40 kHz period (dhb_test's register 789: bit 12 aligned, bits 11:0 the offset;
  linux/output/images/update.raucb is that build). Next, with the user at the bench: install it; two starts,
  the DHB's edges at the same place of the 40 kHz period in both (and the boost's against them); the offset
  swept over a DHB period (781 clocks) for vdc_out's reading on a plateau, that offset the default; then the
  links' synchronous readings to the DHB's controller and the protection (link_sync beside the output bridge's
  requests). On the card only, not psud's defaults: boost_v_ref 130, boost_limit 140, boost_d_max 0.2,
  dhb_overvoltage 150, control_i_max 3.3, dhb_kp 0.128, dhb_ki 0.00128.
- HRPWM_PLAN.md (2026-12-08): the DHB has no high resolution PWM (5 ns steps); a plan in five steps, the pad's
  4:1 output serializer (1.25 ns with the fabric at 200 MHz) its fourth.
- The card froze once (issues.md 22); the watchdog now tests the eMMC's writes, to catch the next one.
- Next, with the user at the bench:
  1. +-50 V closed loop (control_i_max 4 A).
  2. The precharge's ramp from a discharged link; then psud to set the precharge registers (781, 782, 784, 785).
  3. The voltage zero: the reading ~1 V low (needs a meter or a known 0 V on the output).
  4. psud doesn't set the offset registers 1155 / 1156 yet (the FPGA's defaults); into scaling.rs.
- Tools (scratchpad, may be gone): ws.py (psud /ws config/run), lastcap.py (the last capture to npz: keep it at
  4 MB, 16 MB fetches dropped the network, issue 13 again at 20:31), replay2.py (the observer replayed over a
  capture). output_voltage_control_tb's the_bench (the plant and the readings fitted to the bench) and
  the_bench_control_sweep model the bench; its one edge readings are the pre-beaecb9 errors.
- Still open: the eMMC hang (12-06 night), the network drops (issue 13), then the DAB at 160 kHz (the plan below).
- The bench has the ADP3450 scope on USB (attached to WSL with `usbipd bind --force` and `attach`); CH1 is on the
  card's 5 V input; the skill `adp3450-scope` drives it.

## The start's time (2026-12-10, branch faster_boot)

Measured on the card (psud logs the seconds since the SoC's reset at its start and when it serves):

| | before | now |
|---|---|---|
| reset to psud's start | ~26 s | 8.4 s |
| reset to psud serving | ~31 s | 9.1 s |
| a reload of the golden image to psud serving (a power-up, Linux started once) | ~55 s | 10.6 s |
| reset to the card answering on the network | ~30 s | ~17 s |

What changed: the network's lease is not waited for and its start is the first thing of init (S00network); psud
starts after S02bootlog (S03psud) and maps its 512 MB ring without touching every page (5.4 s); avahi in the
background; /data mounted without a check first; the kernel's start quiet; U-Boot's bootdelay 0 and fpga_switch
(the golden image reloads to a confirmed application image before Linux; psud writes the record again). The
U-Boot scripts are set in the card's stored environment by psud from a slot marked good (tz100-bootenv).

Of the 9.1 s: 5.0 s before the kernel (the boot loader's copy ~1 s, OpenSBI, U-Boot with its saveenv ~1 s and
the kernel's load ~1.5 s), 2.2 s the kernel, 1.2 s init to psud, 0.7 s psud.

Built, NOT installed: boot_update.bin of this branch (OpenSBI without its banner, FW_OPTIONS=0x2; U-Boot's default
environment with the scripts above). Nothing stands behind the boot code. Next for a power-up under 10 s: that
boot code (about 0.3 s a pass), U-Boot's environment erased as one 64 kB block rather than sixteen 4 kB sectors
(saveenv's second, not tried), the boot loader copying only what OpenSBI and U-Boot take (a new golden image).
The network: issues.md 26.

### The same evening: the kernel and init trimmed, the network looked into

| | now |
|---|---|
| reset to psud's start | 7.4 s |
| reset to psud serving | 7.9 s |
| reset to the card answering on the network | ~9.6 s (the evening's last change, below; ~15.7 s before it) |

- The kernel reaches init in 1.5 s (from 2.2): no BSD ptys (pty_init 414 ms), no tracing (trace_eval_sync 340 ms),
  no NFS (the image 7.8 MB from 10.1), the MAC's reset 20 ms (300 ms). Of the 1.5 s, 0.9 s waits for the eMMC:
  its tuning waits 50 ms at each of eight PLL shifts (not touched: issues.md 25).
- psud is S01psud (before syslogd, klogd, sysctl), the last start's logs are kept in the background (S01datalog).
- The network (issues.md 26): after any link-up the far side answers nothing for 4 to 5 s, also with only the
  PHY renegotiating (ethtool -r), so the link must not drop in the start. Linux no longer drops it (patch 0009:
  no PHY reset, no soft reset, no power-down at close; a close and open on the running card: the link up 40 ms
  after the open). But U-Boot's driver resets the PHY at its probe in every start and leaves its own
  advertisement (no pause, half duplex), so Linux renegotiates at the open: 3.1 s, then the 4 to 5 s.
- Done (the user's go, 2026-12-10): U-Boot's script sets the advertisement Linux wants right after its driver's
  reset of the PHY (phy_advert in tz100_env.txt, before rauc_boot; first by hand with fw_setenv, then through
  the bundle). Linux finds the link up 33 ms after its open and has its lease 4.8 s into the kernel, 9.6 s
  after the reset (was ~15.7 s); pings from the PC resume 9.1 and 10.2 s after the reset in two traces. The same
  from a reload of the golden image (the lease 9.7 s after the application image's reset, 11.2 s after the
  reload).
- Left: U-Boot's driver leaving the PHY alone at its probe (boot_update.bin, nothing behind it): the link would
  stay through a reboot and the card answer with its lease, about 8 s after the reset.
- Seen, not looked into: eth0's rx_errors and rx_dropped rise about one in two seconds at idle (52 and 57 after
  107 s), not with the card's own traffic (400 pings of 1400 bytes: none lost, 3 more errors). Not known whether
  it was so before today.
- The PC's clock stepped back several times this evening (Buildroot's clock skew errors, ping's "time of day
  goes back"): two ping traces of a reboot were useless for it; the figures above are the card's own.

## The card and its pages after a restart (2026-12-10, faster_boot)

What an FPGA or Linux install's restart loses less of now (the user's steps 1, 2, 3 and 5 of the plan; the kept
registers by name and the supply's resume were left out):

- psud keeps a session beside the settings (/data/psud/.session.json): whether the scope ran, the loaded output
  waveform, the last parameters of dhb_test, output_test and waveform_run. At its start the scope runs again and
  the waveform is written to the FPGA again; the hello carries the session. The supply stays off.
- The hello carries a build (psud, the pages' files, the FPGA version): a page that reconnects to another build
  loads itself again (banner.js). The scope page keeps its shown channels and zoom for the tab (sessionStorage)
  and fills the tests' fields from the session; the waveform page knows the board's waveform as its own when the
  points are the same; the collect page starts its collection again (its points begin anew).
- The last lease's address is asked for again (udhcpc -r, /data/lease.eth0), the network started after /data is
  mounted (S01network). Before, the router gave a new address at an update (.115 to .116).
- Checked on the card over an update to the other slot: the same address, the scope running, the 3 point
  waveform loaded again, another build in the hello; psud serving 8.1 s after the reset, the lease 4.6 s into
  the kernel. NOT checked: the pages' side in a browser (the scripts only pass node --check).

### Kept registers (2026-12-10, the plan's step 4)

psud's /tunables and the system page's table: dhb_start (789), output_sync_offset_rising / _falling (1155,
1156), link_sync_control and link_sync_delay (1420, 1421) set by name, kept in /data/psud/.tunables.json and
written again at every start (daemon/src/tunables.rs: a new name is a line of its table). On the card:
link_sync_delay set to 700, "kept registers: link_sync_delay = 700" at the next start, then set back to 719
and forgotten; a value out of range and an unknown name refused. The system page's table not tried in a
browser.

## Linux 7.3, Buildroot 2026.11, U-Boot 2026.10, OpenSBI 1.7 (branch kernel_update, 2026-12-10): Linux installed, the boot code NOT

Everything of the card's Linux build brought to the newest versions that work here, rebased onto main (8f67431).
The card runs Linux 7.3.8 since 2026-12-10 (Buildroot 2026.11's userland, the FPGA image it had: 0304ed8a):
first the bundle of 42c81a9 in slot A, with Linux 6.6.110 kept in slot B, then 26880da in slot B (below), so both
slots hold 7.3.8 now. The boot code on the card is the old one (U-Boot 2025.01, OpenSBI 1.6): boot_update.bin of this
branch is built and not installed.
- The first start with 7.3 on the card found three things, each fixed and installed:
  - psud did not find its registers: 7.3 names the UIO device psu@e8100000, 6.6 named it psu. The device tree now
    gives the name (linux,uio-name).
  - "BUG: scheduling while atomic" from efx_emmc at every start: it slept under its spinlock, which 6.6 without
    preemption did not notice (patch 0017: delays).
  - psud could not read where its capture ring lies: the contiguous memory's heap maps its buffer as bare page
    frames in newer kernels, which /proc/self/pagemap does not show (patch 0018: mapped as pages, as in 6.6).
    A patch to carry at every kernel update; the other way is psud getting the address without pagemap.
  While psud was down the panel stood still (psud draws it).
- Checked on the card with 7.3.8: psud serving 8.3 s after the reset (as before); eth0 1000 Mb/s, transmit
  checksums and TSO on; the stream at 7.35 MS/s for 20 s, 111 MB/s, every record in place (stream_check.py from
  Windows); eMMC at HS200, 48 MB written and read back the same; fw_printenv and the flash's 8 partitions;
  the watchdog daemon running, the LED's GPIO chip there, pstore's earlier starts read, perf stat runs; no BUG or
  warning in the kernel's messages (one line as before: the SPI's "IRQ index 0 not found").
- Not checked: a watchdog reset and a panic's messages kept over it, a RAUC install made from 7.3 (the installs
  were made from the 6.6 slot, to keep it), the supply running (the bridges were off), the pages in a browser,
  the console.
- issues.md 13 came once on 7.3 (the first stream connection after the start): see there.
- main's patch for the PHY's link (0009 there) is 0016 here, for 7.3: its Realtek half is not needed (7.3 makes
  that soft reset only with realtek,clkout-disable).
- The PC's clock is stepped every 30 s (WSL), sometimes backwards by a second: three builds stopped on it
  (a configure's "newly created file is older", OpenSSL's install, the kernel's stamps out of order so that
  it was patched twice). Running build.sh again goes on; stamps out of order need touching by hand.
- The kernel from 6.6.110 to 7.3.8. Efinix has patches for 6.6 only: its drivers' files are taken from them
  (`board/tz100_psu/efinix_patches.py`), and the card's patches 0009 .. 0015 put them into 7.3's Kconfig files
  and Makefiles and bring the five that did not compile (Ethernet, UART, SPI, GPIO, eMMC) to 7.3's interfaces;
  perf needed one line for rv32.
- Buildroot from 2025.02.7 to 2026.11: GCC 15.3, binutils 2.46, glibc 2.44 on 7.3's headers, RAUC 1.15.2, BusyBox
  1.38, Dropbear 2026.94. br2-efinix is no longer an external tree (its uthash package stops a newer Buildroot):
  build.sh names its directory, external.mk applies its patches and copies OpenSBI's platform, Efinix's gpiod
  LED demo is gone (libgpiod's tools stay).
- U-Boot from 2025.01 to 2026.10, as the kernel: Efinix's files from its patches, its changes to U-Boot's own files
  in the card's patch 0102. Efinix's drivers compile as they are. Three settings have new names in 2026.10
  (the redundant environment, the default environment's file): u-boot/tz100_psu.config.
- OpenSBI from 1.6 to 1.7, not further: U-Boot is loaded 256 kB after OpenSBI (0x02040000, the FPGA's boot
  loader), and OpenSBI's data, stacks and heap lie behind its code at the next power of two of the code's size.
  1.8.1 and 1.9 have over 128 kB of code (1.9 also with every extension off that can be: 131.5 kB), so their data
  would lie on U-Boot. 1.7 ends at 0x02022000 like 1.6; Efinix's patches apply to it as they are.
  post-image.sh now stops the build if OpenSBI reaches U-Boot. Newer needs U-Boot's place moved (the boot loader
  in the FPGA and CONFIG_TEXT_BASE).
- The boot code (flash_boot.bin, boot_update.bin) is not in the bundle: the card's changes only when
  boot_update.bin is installed. A boot code that does not start costs a JTAG session, so Linux first (the
  bundle, with the card's present boot code), the boot code after it, on its own.
- The first clean build stopped once in glibc's install (sotruss-lib.so linked before libc.so.6 was in place: a
  race of the parallel make); running build.sh again went on, and glibc alone built again from clean without it.
- Yocto in Buildroot's place (2026-12-23; the user's decision for the switch 2026-12-24, the CPU hang of issues.md 13
  still open; on the card in slot B, Buildroot's f1ba726 in slot A): Yocto 6.0 in `linux/yocto/`
  (submodules), the card's layer `linux/meta-tz100`, `linux/build.sh` as before with the same names in
  `linux/output/images`. The paths above under `br2-tz100/board/tz100_psu` are now under `meta-tz100/board`.
  Linux 7.3.8, U-Boot 2026.10, OpenSBI 1.7 and GCC 15.3 are the same versions with the same patches; the device tree
  and U-Boot's configuration came out the same as Buildroot's, the kernel's configuration but for GPIO_CDEV_V1 (off).
  psud is built with the distribution's Rust 1.94.1, no nightly. Checked in an emulated rv32 machine (QEMU's virt
  with a test kernel, so neither the card's kernel, drivers nor boot code): the start, SSH and sudo, a RAUC install
  into slot B and the start from it, the boot scripts' `fw_setenv`. Gone from the root filesystem: crond's start,
  gesftpserver (OpenSSH's sftp-server instead), libgpiod 1 (2.2 instead: other tool options), Efinix's demo firmware.
  On the card with the card's present boot code. 949a295's bundle has psud's busy loop (issues.md 13): not to be
  installed again; f14c82d corrects it.
- Different in 7.3, to look at on the card: no PREEMPT_NONE any more (now PREEMPT_LAZY: the stream's rate again);
  the contiguous memory's heap is /dev/dma_heap/default_cma_region, not linux,cma (psud takes the one that is not
  "system", so it should find it); Image 12.4 MB (was 10.1).
- To check after the boot code's install (at the bench, JTAG at hand): OpenSBI's banner 1.7 and U-Boot 2026.10 on
  the console, the saved environment read (fw_printenv in Linux still agrees), both slots boot, a slot
  without tries falls to the other, saveenv, the watchdog's reset from U-Boot, tftpboot (the Ethernet's delays),
  an eMMC read at HS200.

## The boot code in two slots (branch kernel_update, 2026-12-10): on the card, the fallback and a new boot code tried

So that a boot code installed over the network cannot leave a card for JTAG. On the card since 2026-12-10, with
an FPGA application image that has the new boot loader (the boot loader is part of the image); what was tried
is at the end of this section.
- The on-chip boot loader (fpga/tz100_soc/bootloader: boot_slot.h, tried on the PC by its build.sh) reads the
  image's role: the golden image always copies slot A (flash 0x600000, as before), the application image slot B
  (0xe10000, the partition that was "spare", now boot_b) when its header is whole, else slot A. It leaves what it
  took in a page of the memory (0x1edff000, reserved in linux.dts). 1.2 kB of the 16 kB.
- psud writes boot_update.bin into slot B (the header erased first, written last), marks the application image
  untried and reloads the FPGA. The boot code is then confirmed with the image, 10 s after a request served. If
  nothing comes up, the image's fallback timer brings the golden image back, which starts from slot A; psud
  there erases slot B's header and reloads the application image, which starts from slot A again: the card as it
  was, about a minute after the upload (the timer's 30 s and two starts). Slot A is no longer written by psud.
- psud refuses a boot code when the running application image's boot loader does not know slot B (no record in
  the memory page): an image built before 2026-12-10 (`fpga/tz100_soc/build.sh peri` builds the boot loader into
  the IP).
- Not covered: a boot code that starts and is confirmed but is wrong in something else (install the one before
  into slot B again); a boot code that damages U-Boot's environment (the redundant copy and the built-in default
  are behind it). Both slots share the environment and the golden image keeps slot A's U-Boot, which must go on
  starting whatever kernel is installed.
- The fallback time is 30 s in the next image (FALLBACK_SECONDS, fpga/tz100_soc/build.sh; 180 s before), and psud
  confirms by itself: an image that is confirmed already, with no boot code on trial, has its timer stopped as
  psud starts (about 9 s after the image's start; no network needed, so a card without a cable no longer goes
  back to the golden image at every power-up); an image or a boot code on trial is confirmed 5 s (10 before)
  after the default gateway has answered the kernel's ARP request, which psud looks for from its start, or after
  a request served as before (a network without a gateway: somebody must ask the card within the 30 s). The
  Linux slot is marked good at the same moment. A bad boot code then costs about a minute, not four.
  To watch on the card with the new image: the seconds left when the timer stops (psud's log) on a first try;
  30 s leaves little for a slow start (a Linux slot that hangs to its watchdog takes 60 s: the FPGA then goes back
  to the golden image first, and comes to the application image again from there).

- On the card since 2026-12-10 (the bundle of 26880da, slot B; slot A holds 42c81a9, Linux 6.6 is gone from
  the card): the partition boot_b and the reserved page are there; psud said "the gateway answers: the network
  works" and marked the slot good 45 s after the install with no request sent to it; boot_update.bin was refused
  ("knows only the first boot code slot"), nothing written. Everything that needs the new boot loader waits for
  the FPGA image.

- The FPGA image with the new boot loader and the 30 s fallback is on the card since 2026-12-10 (build 0e2972cd,
  application image 18, brought by the bundle of e2972cd; then 43d80f9 for psud): on its first try psud started
  with 22 s of the 30 left, the gateway answered, and the timer was stopped with 16 s left, the image confirmed,
  nobody asking the card. The boot loader's record reads "slot A, no boot code in slot B"; psud says two slots.
  The golden image on the card is the old one (its boot loader knows only slot A, which is all it needs).
- A boot code that does not start (2026-12-10, zeros behind a right header): the card silent, the golden image
  back after the 30 s, psud's "did not bring the card up ... slot B emptied", the application image again from
  slot A, confirmed 60 s after the upload; the image not marked failed, no power cycle.
- This branch's boot code (U-Boot 2026.10, OpenSBI 1.7, crc32 fd3b590d) in slot B: back 12 s after the upload,
  confirmed at 18 s; Linux reports SBI implementation version 1.7; U-Boot counts and saves the slots' tries,
  fw_printenv agrees, a reboot starts from slot B again. psud serves 7.5 s after the SoC's reset (8.3 s before):
  slot B is copied in its own size. Slot A keeps U-Boot 2025.01 and OpenSBI 1.6, for the golden image.
- NOT tried: the timer stopped at psud's start for a confirmed image (a power cycle), a power cut during a
  write of slot B, a start from the golden image with slot A after a power-up (the golden image on the card is
  the old one), U-Boot 2026.10's console, tftpboot and watchdog reset (next.md's list above).
- The FPGA from a tree without generated IPs: builds since 8c2af89. The nested submodules are needed
  (`git submodule update --init --recursive fpga`); gen_ips.py's check for gTSE is fixed; and Efinity 2026.2
  generates the AXI interconnect IP 5.8, which drives m_axi_wlast where 5.7 (the main checkout's IPs, generated
  2026-11-20 with Efinity 2026.1) left it open, against tseCore.v's own assign: make_project.py builds from a copy
  of tseCore.v without that line (generated/, not in the repository; nothing reads the signal). The image built
  that way from nothing (build 08c2af89, all IPs of 2026.2, application image 19) runs on the card: confirmed
  with the timer's 30 s, eth0 at 1000 Mb/s, the stream at 7.35 MS/s for 20 s at 114 MB/s with every record in
  place, 48 MB written to the eMMC and read back. The main checkout's ip/ still holds the IPs of November: its
  next build differs from this one until they are generated again (`./build.sh ips`).

## The links' synchronous readings (2026-12-10): clean through a 50 Hz sine on the secondary; off by default, a load not yet tried

The captures and each run's numbers: `bringup/measurements/2026-12-10_link_sync/README.md`. The bench scripts:
`bringup/bench` (link_sync_idle.py, link_sync_duty.py, sine_50hz.py; each ends with the supply stopped and
powered off and 1420 = 0x100).

- What it is (04d8845 .. c164a29, on the card in 8c2af89): link_sync asks each board ADC for a reading of its
  link at a set place of the DHB's period; link_reading hands the scaler that reading while link sync is
  enabled and one came within the hold window, else the free running one. The primary ADC's first sync is the
  link (vdc_in); the secondary's first sync stays the output bridge's vfilt_out requests, the link (vdc_out) is
  its second sync, dropped when another request waits. Scope sources 41 / 42 are the two sync readings.
- Registers 1420 .. 1427: 1420 bit 0 enables (0), bits 15:8 the primary every n-th DHB period (2), bits 23:16
  the secondary's (1); 1421 the delay from the DHB gate's rise to the request in clocks (395: the reading at
  6.16 us, the lead's 3 us counted); 1422 / 1423 requests made; 1424 the blanking after an output gate's edge
  (625 clocks, 5 us; 0 none); 1425 the hold window (62500 clocks, 500 us); 1426 / 1427 conversions made. psud's
  kept registers know 1420 and 1421 by name (none kept on the card now), not 1424 and 1425.
- The primary at idle: a request every DHB period starves the primary ADC's free running positions (vac_in
  stops); every second period the link reads with an sd of 0.17 .. 0.18 V (1.24 V free running) and vac_in is
  quieter too. The secondary's free running vfilt_out starves the same way at every period at idle: still open.
- The secondary's link reading is disturbed by the output bridge's own edges, by the leg and the direction:
  -17 .. +9 V in the first us after an edge, +-8 V at 1 .. 2 us, +-2.8 V at 2 .. 3, +-1.5 V at 3 .. 4, under
  1 V from 4 .. 5 us on. Hence the blanking: a second sync whose instant falls within 5 us of an output gate's
  edge is not made. (I first blamed late conversions; board_adc_tb's
  the_second_sync_just_after_the_first_on_its_instant shows them all on time.)
- A 50 Hz sine, 50 V peak, closed loop, no load, the link 130 V (sine_50hz.py): 49.3 .. 49.7 V, the offset ~0,
  the residual 1.4 .. 1.8 V rms, no trip. The secondary link's readings through it:
  - free running (what the DHB's controller and the protection use with link sync off): 110 .. 148 V, with
    dhb_overvoltage at 150 V on the card;
  - sync, the blanking 5 us, the delay 719 (2.5 us): 129.0 .. 130.5 V, sd 0.27 V, but none while the output is
    within +-20 V (3.5 ms at each zero crossing: the edges then sit on the reading's place);
  - sync, the delay 395 (6.16 us): readings through the whole sine, 129.3 .. 130.7 V, sd 0.23 V, the longest
    stretch without a changed value 287 us (equal readings can't be told from none; a step is 0.24 V). Hence
    the defaults 395 and 500 us.
- Not yet run on 8c2af89 (Linux 7.3): the power stage at all.
- Next, with the user at the bench: the sine again with link sync on, 1423 against 1427 for the share of the
  secondary's requests that convert (and whether the free running fallback is ever used); then a load on the
  output; only then link sync on by default.
- Open: the primary's link reading is not blanked (sd 0.17 -> up to 0.68 V with the output running); a blanked
  conversion still costs the ADC's time; one run at a duty of 0.69 read the output voltage after both edges
  with link sync on, not explained; the DHB's controller at its limit at idle.

## Where it stands

The first card (Ti135N484C4) runs this repository's images and is worked with over the network only: the pages
(`http://tz100-psu.local/`), SSH (`ssh admin@tz100-psu.local`, password admin, sudo), `bringup/find_card.sh` and
`bringup/card.sh 'command'`. Updates are one file, `linux/output/images/update.raucb` (Linux, psud, the pages, the
control programs and the FPGA application image), through the system page or
`curl --data-binary @linux/output/images/update.raucb http://tz100-psu.local/update`.

Done on 2026-12-05 (each in `git show 222ef6f:PLAN.md` with its measurements):
- the stream at the link's speed, 117 MB/s (7.35 MS/s, eight channels): the DDR at 3200 Mbps, sends from the ring
  by reference;
- the scope's ring 512 MB, captures up to 32,000,000 samples sent from the ring;
- psud owns the scaling; a system page (the card's state, the updates, the control programs, the logs);
- control programs loaded into the FPGA's processor at run time (`daemon/programs/control.prog`);
- the waveform table 16,384 points;
- SSH, the card found by its name; the golden FPGA image and the boot code written over the network;
- what Linux said before a reset kept and shown on the system page.

## Waiting for the user

1. (done 2026-12-05) A power cycle with the fixed golden image (fda392d): it started and reloaded to the
   application image by itself. Not yet seen: a start without the JTAG and serial adapter (the UART's receive
   pin is then open; if the card stops in U-Boot, that is why).
2. The corrupted application image test (BRINGUP.md step 8, last case): needs a power cycle after it.
3. The face panel: its LCD is not connected.

## Next work

1. With the user at the bench: the power stage on this card (PLAN.md, section 1), in the Ti60's order; the
   measurements' calibration for this card's chain (the scaling is psud's: the scope page's table or /scaling);
   a changed control law loaded and tried; the waveform table played.
2. Without the bench: a one-step installation of a blank card (PLAN.md, section 4); then the Ti60's open
   items (OPEN_ITEMS.md of ti60_ac_inout_psu).

## Notes

- Every FPGA change restarts Linux (no partial reconfiguration on Titanium). Build: `fpga/tz100_soc/build.sh golden`,
  `compile`, `images` one after the other (both at once has failed in Efinity's interface step), then
  `linux/build.sh`, then upload the bundle. A request to psud within 180 s confirms the new image.
- Commit before building what goes on a card: the images carry the commit's hash (the version register), and a
  golden image is taken only as the committed build that runs as the application image.
- After a JTAG load the FPGA cannot reload itself until a power cycle; load the application image, never the
  golden one (issues.md 9).
- The bench supply's current limit froze the card once (issues.md 7): `stress-ng --vm 4 --vm-bytes 150M --verify`
  shows it within minutes.
- Measure the stream with a client run by Windows' Python (`daemon/tests/stream_check.py`,
  `capture_check.py`): WSL's NAT loses packets at that rate. The pages are checked in headless Edge
  (`daemon/tests/browser_page.py`).
- The PC's sleep detaches the USB adapter from WSL (`usbipd.exe attach --wsl --busid 4-3`, then
  `bringup/console/conlog.py`); nothing but JTAG and the console needs it.
