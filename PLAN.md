# Plan: the AC in/out PSU on the Tz100 card, with Linux

Started 2026-11-20. The power supply and its FPGA logic come from
[ti60_ac_inout_psu](https://github.com/johonkanen/ti60_ac_inout_psu) (Ti60F225, Sapphire soft CPU, Zephyr). The
control card is [efinix_soc_board](https://github.com/johonkanen/efinix_soc_board) (locally
`~/dev/efinix_soc_board`), designed for the Ti135N484I3 and ordered on 2026-11-17. The first board is populated with a **Ti135N484C4**, later
ones may get the **Tz100N484C3**: the design builds for either (`FPGA_DEVICE`). Zephyr is replaced by **Linux** on the FPGA's hard quad-core RISC-V.

## Decisions

| | Decision | Date |
|---|---|---|
| FPGA | Tz100N484C3 on the Ti135N484 board, no board change | 2026-11-20 |
| FPGA, first board | Ti135N484C4; the design builds for either chip (`fpga/tz100_soc/fpga_device.py`, default ti135) | 2026-12-03 |
| Bring-up findings of the first card (efinix_soc_board BRINGUP.md) | RGMII without PHY RX delay (`rgmii-txid`), U-Boot patches for efinix_tse and the eMMC writes, HS200 tuning on the first window, FT4232H cable | 2026-12-04 |
| OS | Linux (br2-efinix 2025.02: Buildroot 2025.02, Linux 6.6, U-Boot 2025.01, OpenSBI 1.6) | 2026-11-20 |
| Repository | this fresh repo; the shared VHDL copied in, the hVHDL libraries and fpga_scope as submodules at the commits ti60_ac_inout_psu uses | 2026-11-20 |
| Daemon | Rust: register access, web pages, tests, updates | 2026-11-20 |
| Scope stream | (c) first: a user-space reader of the capture ring in DDR, sent over TCP/WebSocket. If it falls short of the rate, (a): a kernel driver that sends the ring zero-copy | 2026-11-20 |
| Dev kit | none: the stack is built and simulated now, brought up on the card when it arrives (expected the week of 2026-11-23) | 2026-11-20 |

## Facts checked

- **Tz100N484 = Ti135N484 for this board.** Efinity 2026.1 gives both the same blocks (hard SoC `tx375_soc`, DDR
  `tx180_ddr`, the same I/O) and lists no migration difference between them. The board repo compared the pinout
  sheets, IBIS models and package delays: identical. `efinix_soc_board/efinity/pinplan/pinplan.py` run with
  `DEVICE = "Tz100N484"` passes the Interface Designer design check (hard SoC, DDR with the board's swizzle, PLLs,
  all I/O) and gives the same 92 signal -> ball assignments as the Ti135 run (2026-11-20).
- **Topaz limits in the hard SoC IP** (`efx_hard_soc/ipm/ip_component.xml`): LPDDR4 only (no LPDDR4x), DDR
  controller at **600 MHz at most** (Titanium 800 MHz), so 1.2 Gbps per pin, 4.8 GB/s peak on x32. The card's
  LPDDR4 (SK hynix H9HCNNN8KUMLHR, 1 GB, VDDQ 1.1 V) fits.
- **C3** is the commercial temperature grade (the board docs assume I3). Fine for a lab supply; timing closure
  is checked in the Tz100 timing model.
- **Hard SoC examples and br2-efinix boards exist only for the Ti375C529**: this card needs its own Efinity
  project and its own br2 board (defconfig, device tree from `soc.h`, OpenSBI platform).
- **Rust on RV32 Linux** (`riscv32gc-unknown-linux-gnu`) is a tier 3 target: Buildroot's host-rust does not offer
  it. The daemon builds with a nightly toolchain and `-Zbuild-std`, linked against Buildroot's sysroot (glibc,
  ilp32d), and goes into the root filesystem from an external package or the overlay.

## What changes

| Block | ti60_ac_inout_psu | here |
|---|---|---|
| CPU | soft Sapphire, Zephyr | hard RV32 SoC, OpenSBI, U-Boot, Linux |
| Memory | HyperRAM, own controller | 1 GB LPDDR4 on the hard controller (HyperRAM sources not taken) |
| Ethernet | TSEMAC + own MAC, own TCP path | TSEMAC + its DMA, Efinix Linux driver |
| Storage | SPI flash | SPI flash: bitstreams, boot loader, OpenSBI, U-Boot; eMMC: kernel and root filesystems |
| Power-stage logic | VHDL on the APB register bus | the same VHDL; only the bridge to the SoC changes |
| Register access | Zephyr `register_bus` | Rust daemon mapping the APB window (`/dev/mem` first, UIO later) |
| Web pages | served by Zephyr | the same pages (`web/`), served by the daemon |
| Updates | Zephyr fw_update, golden/application FPGA image, loader | golden/application image kept (`remote_update.vhd`), flash written from Linux (MTD); Linux A/B root filesystems on eMMC |

## Phases

The card arrives about a week from now, so phases 1-5 are done without hardware and kept in a state that can be
brought up step by step: each step has a test that runs on the bench.

1. **Repository** (done 2026-11-20): the shared VHDL (`fpga/source`), the PSU logic that sat around the SoC
   (`fpga/psu`), the web pages (`web/`), submodules, `br2-efinix` 2025.02 (`linux/br2-efinix`). `vunit_run.py`:
   167 of 167 testbenches pass.
2. **Bring-up FPGA design** (`fpga/tz100_soc`, `./build.sh`), in stages that are each a step on the bench:
   - **A (builds 2026-11-20)**: hard SoC + LPDDR4 + UART0 + SPI0 on the configuration flash + GPIO0 + watchdog +
     APB slave 0 (for the PSU registers, answers 0 for now), LED0 blinking from the fabric, LED1 on GPIO0 bit 0,
     J3 translators held off. Scripts: `gen_peri.py` (pins), `gen_ips.py` (the hard SoC IP from Efinix's unified
     hardware design's settings, `ip_settings.py`; its generator adds the PLLs, DDR and SoC blocks),
     `fix_peri.py` (the card's DDR swizzle and 40 ohm drive, design check, constraints), `make_project.py`.
     Clocks: PLL_BL0 (ref N7) CPU 800 MHz, memory 200 MHz (the device's maximum), DDR 400 MHz; PLL_BL1 (ref R3)
     peripheral 200 MHz. Tz100N484 C3: timing met (peripheral domain 258 MHz possible, setup slack +1.13 ns, hold
     +0.028 ns); all 13 pins match the card's pin plan; hex file 4.41 MB. `embedded_sw/.../soc.h`: UART0
     0xe8010000, SPI0 0xe8030000, GPIO0 0xe8040000, APB0 0xe8100000 (64 kB); PLIC 1 UART0, 2 SPI0, 3/4 GPIO0,
     5 watchdog; CLINT 200 MHz.
   - **B and C (build 2026-11-20)**: the top level is now Verilog (`tz100_soc_top.v`), made from Efinix's
     unified design's `top_soc.v` with its bus layout kept, so br2-efinix's device tree and drivers fit: SoC AXI
     switch (`gAXIS_1to8_switch`) with the soft logic block at slot 0, the Ethernet MAC (`tseCore`, efx_tsemac)
     at slot 2 (0xe9100000), the eMMC host at slot 4 (0xe9300000) and its control registers at slot 5; the
     Ethernet DMA (`gDMA`) on APB slave 2 (0xe8300000), interrupts 17/18; eMMC interrupt 21; the DMA and the
     eMMC ADMA share the SoC's DDR master port (`axi_interconnect_v1_1`). Efinix's sources come from
     `fpga/efinix_ess` (submodule, EmbeddedSystem-Solution at 4298c8b, by its own file lists: Efinix's licence,
     not copied). RGMII as the Ti60 card: DDIO resync registers, receive clocked straight from RX_CLK's global
     clock pin (every link speed), transmit on io_tseClk, the PHY delaying TXC only (`phy-mode = "rgmii-txid"`, from the card's own bring-up; was `rgmii-id`).
     Clocks: PLL_BL2 (ref L2) gives io_tseClk 125 MHz on output 2; **its output 1 cannot be used**, because it
     shares its slot in the bottom clock mux with the global clock pin CLK1, which is rgmii_rxc on the card; its
     output 0 is the feedback (M is 1, 2 or 4, so 100 MHz at most). The eMMC clocks come from PLL_BR1 fed by
     the 200 MHz peripheral clock (core reference and feedback), as the unified design does: clk_200m,
     clk90_200m (the eMMC clock pin), clk_200m_cal (dynamic phase, tuned by the host, output 2 = its
     SHIFT_SEL 5'h4). Tz100N484 C3: timing met in every domain (worst setup slack +0.446 ns, eMMC rise-fall;
     worst hold +0.026 ns); hex file 4.82 MB. Not yet checked: the board-level RGMII and eMMC timing (bring-up:
     PHY delays, input delay settings, the eMMC host's tuning).
   Flash layout from br2-efinix's boot loader: bitstream at 0, OpenSBI at 0x600000 (-> DDR 0x02000000), U-Boot at
   0x680000 (-> 0x02040000). The on-chip boot loader (`OCR_FILE_PATH`) is still Efinix's default, which loads
   0x400000: phase 3 replaces it with br2-efinix's (`boards/efinix/common/bootloaderConfig.h`).
3. **Linux for the card** (builds 2026-11-20): `linux/build.sh`, Buildroot 2025.02.7 (`linux/buildroot`,
   shallow submodule) with two external trees, br2-efinix 2025.02 (Efinix's kernel, U-Boot and OpenSBI patches,
   packages, common configs) and `linux/br2-tz100` (the card: `configs/tz100_psu_defconfig`,
   `board/tz100_psu/`). Linux 6.6.110, U-Boot 2025.01, OpenSBI 1.6, glibc, GCC 14.
   - Device trees written by hand (`tz100_psu.dtsi`, `linux/linux.dts`, `u-boot/uboot.dts`) from the card's
     `soc.h` and the compatibles of Efinix's drivers and DT generator configs. The generator itself is not used:
     the soft logic block's addresses depend on the peripheral set (SPI0 is at 0xe8030000 here, 0xe8020000 on
     the Ti375C529 design), and a fixed board is better described in a file of its own.
     `linux/update_soc_h.sh` copies `soc.h` from the FPGA build (adds SYSTEM_CORES_COUNT 4 for OpenSBI).
   - OpenSBI: br2-efinix's Ti375C529 platform with the card's `soc.h` (4 harts, FW_JUMP at 0x02040000).
   - U-Boot: environment in the SPI flash at 0x780000, boot command loads `Image` and `linux.dtb` from the
     eMMC's FAT partition (`mmc 0:1`); `CONFIG_USE_BOOTCOMMAND` must be on (br2-efinix relies on an env file
     written for the Ti375C529, whose eMMC is `mmc 1`). The EFI capsule tool is off (it needs gnutls headers).
   - Ethernet `phy-mode = "rgmii-txid"`, PHY at MDIO address 1; eMMC HS200 at most (no data strobe for HS400).
   - The PSU register window (APB slave 0, 0xe8100000) is a `generic-uio` device for the daemon.
   - Images: `emmc.img` (FAT boot + ext4 root), `flash_boot.bin` (OpenSBI + U-Boot for flash 0x600000),
     `rootfs.cpio.uboot` (initramfs for the first programming).
   - Flash layout (16 MB): golden bitstream 0 (6 MB), OpenSBI 0x600000, U-Boot 0x680000, U-Boot env 0x780000,
     application bitstream 0x800000 (6 MB), FPGA state 0xe00000 (64 kB, phase 6b), spare 0xe10000.
   - The on-chip boot loader (`fpga/tz100_soc/bootloader`): the BSP's boot loader with the card's
     `bootloaderConfig.h` (OpenSBI and U-Boot from flash to DDR, then OpenSBI on all harts), built with the Zephyr
     SDK's RISC-V GCC (picolibc) as RV32IMAC; `build.sh peri` builds it and `fix_peri.py` puts it into the SoC
     block (OCR file), 1.1 kB of the 16 kB.
4. **First programming path** (written 2026-11-20, `BRINGUP.md`, `bringup/`): `load.sh` loads a bitstream over
   JTAG; `flash.sh` writes the bitstream and `flash_boot.bin` through Efinix's flash loader for the Tz100
   (IDCODE 0x006C9A79); U-Boot boots Linux from TFTP with the initramfs once, which writes `emmc.img`.
5. **Rust daemon** (`daemon/`, psud; written 2026-11-20): the port of the Zephyr firmware's scope app. Tokio +
   axum. Modules: `bus` (the register window: UIO `psu` map 0 on the card, a register file with `--sim`), `fpga`
   (capture_hw.c's register functions: ADCs, sigma-delta, gate supplies, DHB, scaler, observer, control, output
   tests, waveform player, boost, sequencer, LCD/touch), `config` (the settings, limits and JSON of scope.c),
   `capture` (the FPGA scope with its ring in DDR, UIO `scope-ring`, its DMA on UIO `psu` map 1; and capture_sim.c's
   test signals), `scope` (/ws: hello, config, status, captures, run/single/stop/force, the supply's commands and
   watchdog kicks, kept settings), `web` (pages with .gz, the /files store), `stream` (port 5004, option (c):
   read from the ring, 1 MB messages, overrun and takeover as the page expects). Long captures go inline on /ws
   (no download detour). 17 unit tests; `tests/test_end_to_end.py` (the Ti60 test_scope.py plus files and stream)
   passes against `psud --sim` on the PC and against the RV32 build under qemu-riscv32 with Buildroot's glibc.
   Buildroot package `psud` (linux/br2-tz100/package/psud: built in place with the pinned nightly,
   daemon/rust-toolchain.toml), started by S90psud; pages in /usr/share/psud/web, settings and uploads in
   /var/lib/psud. Device tree: UIO `psu` (APB slave 0: registers 0..0x7fff, scope DMA 0x8000) and `scope-ring`
   (reserved 64 MB at 0x3c000000; since phase 8's zero-copy sends the ring is memory from the kernel's contiguous
   area instead, bus::Ring).
   Not ported yet: Linux / psud updates (root filesystem on the eMMC), the network and crash counters. The FPGA's
   /update: phase 6b; the face panel: 6c.
6. **PSU FPGA design** (builds 2026-11-20): `fpga/psu/psu_core.vhd` is the Ti60 top level's power supply half
   (scope, ADCs and sigma-delta, gate supplies, DHB test / control / protection, scaler, output bridge, observer
   and control processor, waveform player, input boost, LCD, touch, sequencer, panel stop, version register), the
   same register map. In `tz100_soc_top.v`: APB slave 0 split on address bit 15, the lower half through
   `fpga/psu/apb_cdc.vhd` (200 MHz SoC side to the 125 MHz logic) into psu_core's apb_bus_bridge, the upper half
   the scope's DMA (`dma_scope`, efx_dma: one 64 bit stream channel, direct mode, self restart, as the Ti60's)
   writing the capture ring through the DDR master interconnect (third port). Clocks: io_tseClk 125 MHz and
   psu_clk_200 200 MHz, both PLL_BL2 (outputs 2, 3). The J3 translators enabled (j3_oe_n low) 10 ms after the
   logic starts.
   **Pins from the actual hardware**: the function behind each J11 signal from the Ti60 card's schematic
   (ti60f225_psu_control_card, 2023-04-19: grid legs PWM_G1/G2 and G3/G4, output legs PWM_Q5/Q6 and Q7/Q8,
   gate supplies PWM_TRANS1..6, sigma-delta ISO = grid, INU = output, DAB; pri ADC = the power board's isolated
   CS1/CLK1/SDATA1/ADASEL, sec = the card's ADS7056 with ADBSEL); the ball of each from the ordered card's PCB:
   `fpga/tz100_soc/check_card_pins.py` traces every net of `gen_peri.py`'s PSU_PINS in efinix_soc_board's
   ti135_card.kicad_pcb from J3 / J5 / the ADC through the translators to U501 and checks the translators'
   direction and OE (48 pins, 0 problems). Differences from the Ti60 card: the touch data out on T_DO (the Ti60
   read it on T_IRQ through a flywire), the three sigma-delta clocks on their own pins from one clock.
   `psu_core_tb` (APB at 200 MHz through apb_cdc into psu_core: register writes and reads, the version and the
   scope's information registers, the gate drives low): pass; 168 of 168 testbenches. Tz100N484 C3: timing met
   (the PSU logic's 125 MHz domain 157 MHz possible, worst setup slack +0.59 ns, hold +0.026 ns); 23 % of the
   logic, 39 % of the memory blocks, 15 % of the DSPs. The bitstream (compressed) is 1.9 MB in the flash, of
   6 MB per image (the .hex files hold three characters a byte: their sizes in this plan's earlier phases are
   three times the flash's). Not in: the relays (held off as on the Ti60).
6b. **FPGA remote update** (builds 2026-11-21): ti60_ac_inout_psu's scheme on the card. `remote_update.vhd`
   (registers 800..803) in psu_core, its role and fallback time from build_info_pkg; the Tz100's reconfiguration
   control (CONFIG_CTRL0: CBSEL, ENA, CONFIG, ERROR, 3 retries) clocked by the high precision oscillator at
   10 MHz (`gen_peri.py`). Two images of the one design: `build.sh` compiles golden (flash 0, written only over
   JTAG) and application (0x800000, fallback timer 180 s) at once into `images/`, `make_images.py` combines them
   with Efinix's merger (selectable flash image, internal: CBSEL 0 golden, 1 application) into `images/flash.hex`
   with psud's state record at 0xe00000 (new partition `fpga_state`, 64 kB; spare from 0xe10000), and writes
   `images/application_update.bin` (header "TZ100FPG", role, address, size, CRC-32, device). `bringup/flash.sh`
   adds OpenSBI and U-Boot into flash.hex's gap at 0x600000. psud `update.rs`, the port of fpga_update.c: at
   start the golden image switches to the application image if it is confirmed or untried (marked tried first),
   stays after a fallback (marks it failed) or after a try never confirmed; the application image stops the
   fallback timer and confirms itself 10 s after the first request served; POST /update writes the partition
   through /dev/mtdN (mtdchar, part of MTD in Linux 6.6), reads it back, writes the record, then reconfigures (after
   `sync`: the reconfiguration restarts the chip, Linux with it). GET /update: role, fallback, image. The update
   page takes application_update.bin only. Tests: psu_core_tb reads the role and the fallback timer, 8 unit
   tests of update.rs on file-backed flash (NOR rules), the real application_update.bin uploaded to psud --sim
   (written byte for byte, CRC as make_images.py's). Timing met for both (golden setup +0.69 ns, application
   +0.26 ns, hold +0.022 ns). **To check on the card**: that a reconfiguration restarts the hard SoC (Efinix's
   documents say nothing about the hard SoC and internal reconfiguration; its boot loader is in the bitstream),
   and Linux's boot time against the 180 s fallback.
6c. **Face panel** (2026-11-23): psud `panel.rs`, the port of panel.c, a thread of 50 ms ticks. The LCD's text
   (lcd_display, registers 1300): the title, the link, its speed and the /ws clients, the address (the first
   IPv4 interface other than loopback, getifaddrs; carrier and speed from /sys/class/net), the supply's state and
   DC links, the last touch (pixels, or raw without a calibration), the commits of psud (`build.rs`: git hash, "+"
   for a changed tree) and of the FPGA image with its role (golden / app / fallback, from update.rs); a changed
   line rewritten, the screen redrawn. The touch calibration (`{"type": "touch_calibrate"}` on /ws, as on the
   Ti60: four "+" targets, a least squares affine fit, kept in /var/lib/psud/.touch_calibration), the STOP
   button's area through it into touch_reader (the STOP itself is the FPGA's alone), START and OUTPUT
   (lcd_display's buttons 1 and 2: two looks 50 ms apart, then a release; grey when they would do nothing; a start
   from the panel keeps the watchdogs kicked). The status message's touch now carries the pixels and the
   calibrating flag. Tests: 5 unit tests on a register bus that keeps the LCD's text as a screen (the screen's
   lines, a calibration by simulated touches on a controller with swapped and mirrored axes: fit, file, STOP area
   in raw readings, button colours; giving up after 30 s; START taken once per press); the end-to-end test passes.
6d. **Ti135N484 C4** (builds 2026-12-03): the first board has the Ti135N484 in speed grade C4. `fpga_device.py` holds
   both chips (device, family, timing model, the hard SoC's FAMILY_TYPE, JTAG IDCODE, Efinity's flash loader):
   `FPGA_DEVICE=ti135` (default) or `tz100`. `build.sh peri` generates the interface and IPs for it and records it
   in device.txt; compile builds only for the recorded chip and copies it to images/device.txt. `make_images.py`
   takes the chip from the bitstreams' own headers ("Device: "), both images for the same one, into the update
   header ("Ti135N484 tz100_soc"); `bringup/flash.sh` picks the flash loader from the golden image's header.
   psud reads the golden image's header from fpga_golden and refuses an upload for another chip, or whose header
   and bitstream disagree, before erasing anything (GET /update: "device"). Hard SoC for TITANIUM: the same
   clocks (DDR 400 MHz, the IP allows 800 on Titanium), the same register map (soc.h: the same definitions but
   FAMILY_TYPE, which nothing uses: Linux and OpenSBI unchanged). Ti135N484 C4: timing met for both images
   (golden setup +0.79 ns, hold +0.026 ns; application setup +0.92 ns, hold +0.007 ns), 45 % of the XLRs,
   25 % of the memory blocks; bitstreams 1.96 / 1.98 MB. The remote update's oscillator and reconfiguration
   blocks pass the Ti135's design check as they are.
7. **Bring-up on the card** (2026-12-04: done except the power stage and the corrupted-image test, see
   issues.md; `BRINGUP.md`, written in phase 2-4): rails and sequencing, JTAG ID, flash, DDR
   calibration, U-Boot, Linux, Ethernet, eMMC, ADCs, header I/O, then the power stage.
8. **Stream rate**: measure (c) on the card; if short of 62.5 MB/s, (a).
   Measured 2026-12-04 (card to PC over the LAN, Windows and WSL alike): plain TCP out of the card (psud serving a
   file over HTTP) 21 MB/s with one CPU at 85 % and the others idle: Linux's send path on one core, the Efinix
   TSEMAC driver without checksum offload (`tx-checksumming: off`). The stream: 13.5 MB/s at first (psud one core
   at 100 %: a copy out of the ring, a per-sample byte loop, the kernel's copy and checksum); without the byte loop
   (samples sent as they are, int16 little endian) 1 MS/s (16 MB/s) keeps up, 2 MS/s overruns at about 17 MB/s.
   So the Ti60's 62.5 MB/s (its own TCP path and the FPGA's tx_checksum_inserter) needs, in this order:
   transmit checksum offload (the Ti60's checksum inserter in the TSEMAC's transmit path, NETIF_F_IP_CSUM in the
   driver: the kernel then only copies); zero-copy sends from a ring the kernel has pages for (a small driver or
   u-dma-buf instead of the no-map reservation: MSG_ZEROCOPY or sendfile, the CPU no longer touches the samples);
   the driver's interrupt and NAPI handling; jumbo frames where the PC's network allows.
   Checksum offload done (2026-12-04): tseCore's own transmit checksum engine (register 0x214, `ethtool -K eth0
   tx on`) got about 4 % of the segments wrong on the card (TCP retransmitted them, 2 MB/s); the Ti60's
   tx_checksum_inserter between the DMA and the MAC instead, announced by register 1336 bit 0, psud turning the
   offload on only with it (a golden image without it keeps Linux's checksums). Plain TCP 21 -> 25 MB/s, no
   retransmissions, data byte-exact; the stream keeps up at 1.5 MS/s (24 MB/s), 2 MS/s overruns at ~21 MB/s.
   Next: the steps below.

### Phase 8 plan: streaming at link speed

Target: what 1 Gb/s Ethernet carries as TCP payload, about 112-117 MB/s (eight int16 channels: about 7 MS/s;
the Ti60's 3.906 MS/s is 62.5 MB/s). Now 25 MB/s (stream: 1.5 MS/s).

Measured on the card, 2026-12-04, for the starting point:
- the kernel's copy into user memory: about 710 MB/s (dd from /dev/zero), so plain copying is not the limit;
- TCP over loopback (iperf3, sender and receiver on the card, no driver): 61 MB/s; over Ethernet 25 MB/s, so
  the driver path costs more than the TCP stack;
- three connections at once give 9.6 MB/s together (one gives 25): the limit is shared, not per core;
- all Ethernet interrupts on CPU0; transmit interrupts already batched (about 20k for 500k segments); many
  "function call" IPIs (about 80k over the downloads): cache or TLB maintenance, source unknown;
- the Ethernet MAC and its DMA are not `dma-coherent` in the device tree (the eMMC is); the cores announce no
  Zicbom, so the kernel's non-coherent cache maintenance is empty;
- `perf` events are in the kernel, the perf tool is not in the root filesystem.

Steps, each with a measurement (a stream rate tool: the raw socket WebSocket client used so far, kept in
`daemon/tests/`; the PC side checked from Windows natively as well, WSL's NAT must not be the limit):

1. **Profile.** perf in the root filesystem (Buildroot's linux-tools perf), `perf record -a -g` with the cpu-clock
   event during a stream and a plain TCP send; `/proc/interrupts`, `/proc/softirqs` rates. Where the cycles go
   (copy, the driver's xmit, its interrupt and completion handling, locks, the IPIs) decides the order below.
2. **Cheap settings.** Interrupt affinity (the Ethernet interrupts on one core, psud's sender pinned to another),
   socket and qdisc buffers (SO_SNDBUF, tcp_wmem, txqueuelen), larger writes from psud; `dma-coherent` on the
   MAC and its DMA if the hard SoC's DDR master port is coherent for them as it is for the eMMC (then the DMA
   mapping is plain address arithmetic), checked by a long byte-exact transfer. Expected: tens of percent.
3. **The efinix_tse driver's transmit path.** Read and measure: descriptor ring size, one doorbell (MMIO) per
   packet vs per batch (xmit_more), completions in the interrupt vs NAPI, the spinlock per packet, barriers,
   byte queue limits. Rework as a patch (board/tz100_psu/linux/patches). Expected: up to the loopback figure.
4. **Zero-copy sends.** The capture ring in memory the kernel has pages for (a small driver allocating it from CMA
   and mapping it to psud, instead of the no-map reservation and UIO), psud sending the stream's payload with
   MSG_ZEROCOPY (or io_uring's send_zc) and the WebSocket frame headers apart (its own framing on port 5004 instead
   of the WebSocket library's copy). With the checksums in the FPGA the CPU no longer touches the samples; the
   MAC's DMA gathers header and payload (the driver has scatter-gather). Expected: the per-packet cost is left.
5. **Segmentation in the FPGA (TSO).** If the per-packet work still limits (about 80,000 segments a second at link
   speed): the checksum inserter extended to split 64 kB TCP frames into segments (headers copied, IP length and
   id, TCP sequence and flags, checksums), NETIF_F_TSO in the driver. The kernel then handles one frame per 64 kB.
6. **Fewer bytes, if still short:** 14-bit packing or fewer channels for the stream (Ti60 data_stream.md "Going
   faster").
7. **Outside Linux, only if the browser need not take the stream directly:** the FPGA builds UDP frames from the
   capture itself, Linux out of the data path, a receiver on the PC (Ti60 data_stream.md's hardware frame
   generator).

Steps 1-3 are software only (deployed as RAUC bundles); 4 needs a kernel driver and psud's own framing; 5 an FPGA
block. Each step is kept only if the measurement improves and transfers stay byte-exact.

Progress (2026-12-04):
- Step 1, profiled (perf in the image; rv32 build fixes as a kernel patch). Findings: the efinix_tse driver walked
  every descriptor in flight on each packet (a quarter of CPU0) -> fixed (patch 0003). The HTTP downloads used for
  measuring included psud reading the file first (about 1.4 s): the transfer itself runs at about 46 MB/s, so the
  Ethernet path was never as slow as 25 MB/s. Diagnostic counters on the transmit path (registers 1337/1338, in
  io_tseClk cycles): the DMA idles most of the time, the inserter and the MAC never hold it back.
- The stream's own cost: glibc memcpy twice (out of the ring, then the WebSocket library's frame buffer) and the
  kernel's copy. psud now does the WebSocket upgrade and framing on port 5004 itself and writes the samples straight
  from the ring's mapping: the stream keeps up at 2.6 MS/s (41.7 MB/s), lags slightly at 3.1 MS/s, overruns at
  3.9 MS/s at about 40 MB/s (was: keeps up at 1.5 MS/s).
- Step 5, TCP segmentation in the FPGA (tx_tso_segmenter in front of the checksum inserter, the segment size in
  the TCP checksum field; register 1336 bit 1; efinix_tse patch 0004, psud turns `tso` on). What it took on the
  card, each found by measurement:
  - the transmit DMA was restarted only by the next packet sent; with few large packets it sat stopped until a TCP
    timer (seconds without a frame). Patch 0005 restarts it from its completion interrupt;
  - frames back to back kept tseCore's transmit FIFO (4096 bytes, no overflow protection) full, and about 0.5 %
    of the segments were lost: 32 clocks of pause after each frame handed to the MAC (tz100_soc_top.v), no loss
    since (0 retransmissions in 220,000 segments);
  - the receive DMA was found stopped with packets waiting, the card deaf until its reboot (probably also the
    "card went silent" of the afternoon): patch 0006, a 20 ms watchdog that re-arms the ring and restarts it;
  - TCP small queues: the driver frees packets only when its DMA goes idle, so TCP fed it in short runs
    (45 MB/s): /etc/sysctl.d/tz100-stream.conf (pacing ratios 1000 %, tcp_limit_output_bytes 8 MB).
  The PC side: measure with a client run by Windows' Python; through WSL's NAT the same stream shows hundreds of
  retransmissions.
- **Result: the stream holds 62.5 MB/s (3.9 MS/s, the Ti60's rate) and 83 MB/s (5.2 MS/s) for 10 s with no
  retransmissions; asked for 100-118 MB/s it delivers 85-94 MB/s before the ring overruns.** Plain TCP about
  60 MB/s from a file (psud's HTTP). Left for the last 20-30 %: zero-copy sends (step 4), per-packet transmit
  completions in the driver instead of the sysctl, the ACKs' load on CPU0.

Progress (2026-12-05):
- Per-descriptor transmit completions in the driver (patch 0007): they do not replace the sysctl (46 MB/s without
  it, as before) and made no difference while the copy was the limit, but with the faster DDR they are worth
  7 MB/s: 106 MB/s sustained with them, 99 without (about 20 pauses of over 3 ms a second). Kept.
- What held the stream at 86 MB/s: one core. psud's sending thread was 100 % in the kernel (`/proc/stat`; perf's
  percentages across cores had misled), 60 % of it copying the samples out of the capture ring into the socket,
  the rest TCP and the driver, which run in the sender's context. `ss -tin` (iproute2, now in the image) showed
  the connection app_limited with tens of segments in flight; psud's new log line showed it inside socket writes
  the whole time. Tried and measured worse or equal: writes smaller than the 1 MB message (32 kB: 46 MB/s,
  128 kB: 68, 512 kB: 83), a larger send buffer, cubic's hystart off.
- **The LPDDR4 at 3200 Mbps instead of 1600 (gen_ips.py DDR_FREQ 800): the stream sustains 106.6 MB/s (6.94 MS/s,
  eight channels, 10 s, no overrun), and gives about 106 MB/s when asked for 117.6.** The copy is memory bound, so
  the DDR's rate sets it. 800 Mbps (DDR_FREQ 200) did not run (U-Boot crashed in a TFTP download; not looked into).
- **Step 4, zero-copy sends: the stream runs at the link's speed.** The ring is 64 MB from a 96 MB contiguous
  memory area (device tree `linux,cma`, CONFIG_CMA and the dma-buf CMA heap; no kernel driver of our own): psud
  allocates it from /dev/dma_heap/linux,cma, maps it, reads its physical address from /proc/self/pagemap for the
  scope's DMA. Memory with pages, so the socket sends it by reference (SO_ZEROCOPY, MSG_ZEROCOPY): the Ethernet DMA
  reads the samples where the scope's DMA wrote them and no CPU touches them. Port 5004's socket is psud's own for
  this (the handshake by hand, no hyper). Measured, client run by Windows' Python:
  - 7.35 MS/s on eight channels (117.6 MB/s) held for 60 s: 7034 MB, no retransmission, 19 pauses of over 3 ms;
  - every record checked at that rate for 6 s (`daemon/tests/stream_check.py`: the counter of source 7 rising by
    one through 44.9 million records), and at 63.5 and 15.9 MB/s;
  - asked for 125 MB/s (more than the wire carries): 117.4 MB/s for 9 s, then the overrun ends the stream.
  psud's log line of a stream says how it was sent ("sent by reference") and where its time went.
  - Found in a review the same evening: sent by reference, a message is read from the ring only when TCP sends
    it, and the socket holds up to 4 MB that way. A client stalled for longer than the ring holds was sent that
    much of newer samples as old ones before the stream ended "overrun" (seen: the counter broken 4 MB before the
    end). psud now looks at the oldest record the socket still holds (SIOCOUTQ) before every send and every
    20 ms while one waits, and drops the connection with all it holds (a reset) when the capture comes within
    4 MB of it. Checked: a 6 s stall at 100 MB/s ends in a reset with every record received in place, a 3 s one
    costs nothing, a minute at 117 MB/s as before.
- Freezes of the card on the morning of 2026-12-05 (dead console, JTAG alive, at random points of the boot, sooner
  with more cores busy): the bench supply at its current limit, as efinix_soc_board/BRINGUP.md had found on
  2026-12-03. `stress-ng --vm 4 --vm-bytes 150M --verify` reproduced it in minutes; with the limit raised it passes.

## Risks

- **No dev kit**: the first boot of the hard SoC, the DDR calibration and the drivers happen on the new card.
  Mitigation: a staged bring-up design (UART + DDR test before Linux), JTAG and the Efinity debugger.
- **Hard SoC on Topaz**: Efinix's examples are Titanium only. The IP accepts Topaz with package 484.
- **Rust tier 3 target**: build-std on nightly; pin the nightly version.
- **Stream rate under Linux**: unknown until measured; (a) is the fallback.

## Web GUI and control application on Linux (plan, 2026-12-04)

### Where it stands

The Zephyr application of ti60_ac_inout_psu (`firmware/apps/scope`: scope.c, capture_hw.c, stream.c, panel.c,
fw_update) is already ported to psud (phase 5-6), and its FPGA blocks are all in `fpga/psu/psu_core.vhd`
(scope, ADCs, sigma-delta, gate supplies, DHB test / PI / protection, output bridge, observer and voltage control
on the microprogram core, waveform player, input boost, sequencer, LCD, touch, remote update). psud answers
every /ws command of the Ti60 (scope, dhb_test, output_test, waveform, boost, supply, trips, touch_calibrate),
sends hello / config / status / capture in the same format, serves the stream on port 5004, keeps
`.scope_settings.json`, and the pages (`web/`) are the Ti60's. The Ti60's Python clients
(`measure_loop_response.py` and the tests) speak the same protocol.

Checked on the card (2026-12-04, power stage off): the pages are served; a triggered capture runs through the
FPGA's DMA into the DDR ring and reaches a /ws client (4096 samples at 1 MS/s, test generator, none lost); both
ADCs convert (321 kS/s each over three mux positions), the sigma-delta channels run; FPGA and Linux updates go
over /update. Not yet checked: the port 5004 stream and its rate (phase 8), the collect and waveform pages, the
panel's LCD and touch, anything with the power stage.

### No partial reconfiguration

Efinix documents none for Titanium (Efinity 2026.2 docs, the Ti135 data sheet: only internal reconfiguration of
whole images, AN 010). The hard RISC-V is on the FPGA die, so every FPGA change reloads the chip and restarts
Linux: measured on the card, an FPGA upload is back with the network in about 30 s, a Linux + FPGA bundle in about
80 s (two boots). So the plan keeps FPGA rebuilds rare instead:
- **Loadable microprograms.** The observer, the output voltage control and the input boost already run as programs
  on one hVHDL_microprogram_processor core, their coefficients written over the bus. Their program RAM is a build
  time constant (`g_program`). A bus write port into it (as the data RAM's) lets psud load programs at run time,
  supply stopped: control laws change without a bitstream. The programs are made by the VHDL assembler
  (`output_control_program_pkg`): a small nvc run dumps them to a file that goes into the root filesystem or is
  uploaded. The biggest single gain.
- **Parameters as registers, not generics** wherever a value might be tuned (most already are).
- **Larger tables loaded at run time**: the waveform player's 512 points (Ti60 OPEN_ITEMS: ~10k fit, loaded over
  HTTP rather than /ws).
- **A versioned register map**: psud reads the FPGA's version and the scope's information registers and works with
  the image it finds (an older FPGA image after a fallback must not break the pages).
- **Updates only while the supply is off**: psud refuses an FPGA or Linux install unless the supply is off.
- Faster builds, not fewer reloads: Efinity's BRAM initial content updater changes block RAM contents in a
  bitstream without place and route.

### What Linux changes or allows

- **Settings and calibration on /data** (done: /var/lib/psud -> /data/psud), kept across Linux updates.
- **One scaling table**: the Ti60 had the calibration twice (capture_hw.c's scaler_init and plots.js / scaling.json,
  inferred unconnected). psud should own it (a file on /data, written to the FPGA's scaler and served to the
  pages), the pages drop their copy. The new card and baseboard chain (buffers, isolated amplifiers) needs a new
  calibration anyway.
- **System page**: Linux slots and versions, FPGA images, clock, uptime, the card ADC's raw readings, psud's log;
  the update page becomes part of it.
- **Access control**: none for now (decided); SSH for maintenance (dropbear is in).
- **Rename the pages** (titles still "Ti60").
- **When an update counts as working** (open, see next.md): today a request to psud confirms an FPGA image (within
  180 s) and marks a Linux slot good; a card nobody contacts falls back. Alternative: psud's own check.
- More FPGA room: the Ti135 is 45 % full against the Ti60's 92-94 %, so the Ti60's planned measurement fix (a shared
  carrier so the ADC samples at quiet points, OPEN_ITEMS "Measurement noise") and more scope probes fit.

### Decided (user, 2026-12-04)

- No access control for now.
- An update (FPGA image, Linux slot) counts as working when psud has served a request, as now.
- The baseboard is the one the Ti60 card ran on: the Ti60's scaling is the starting point.
- The capture ring uses all of its 64 MB (psud 4M records, captures up to 4,000,000 samples, the stream ring 61
  messages). More needs the scope DMA in scatter-gather mode: its byte count is 26 bits (Efinix's DMA IP, no
  wider option), so one transfer is 64 MB at most; a circular chain of 64 MB descriptors (e.g. 8: 512 MB) with
  psud re-arming them, the scope's g_deep_records and the device tree's scope_ring made larger.

### Order

1. **Check without the power stage**: the stream on 5004 and its rate (phase 8: 62.5 MB/s at the Ti60's maximum),
   collect and waveform pages, panel LCD and touch, settings kept over a reboot and an update. Rename the pages.
   Done 2026-12-05 but for the panel (its LCD is not connected): the pages in headless Edge
   (`daemon/tests/browser_page.py`), the collect page at 7.35 MS/s (117.0 MB/s, 12 s), settings and a stored file
   kept over an update.
2. **Scaling owned by psud**, a system page. Done 2026-12-05: `daemon/src/scaling.rs` (the defaults, the changes
   kept in /data/psud/scaling.json, written to the FPGA's scaler, GET and POST /scaling; the pages have no copy),
   `system.html` (psud's /system: versions, clock, memory, network, the scaler's readings, psud's log; the updates
   are on it, update.html leads there).
3. **Loadable microprograms** (FPGA: program RAM write port; psud: load at start and on request; the program files
   from an nvc run in the build), then the larger waveform table. The programs done 2026-12-05:
   - hVHDL_microprogram_processor's `microprogram_core` has a `program_write_in` port (branch `program-write-port`
     of the submodule, to be pushed to hVHDL by the user; this repository's commit points at it);
   - `output_control_processor`'s loader registers (1220: load mode that holds the steps, program words with their
     count and sum, the six programs' starts, data words; capability bit 2), tested in
     `output_control_processor_tb.programs_loaded_over_the_bus`;
   - `control_program_dump_tb` writes the source's programs to `daemon/programs/control.prog` (a run of the
     testbenches brings it up to date; it goes into the root filesystem with psud);
   - psud (`programs.rs`) loads the uploaded file or else its Linux's at its start, checks the FPGA's count and sum
     (a mismatch leaves the processor held), writes the settings' coefficients again; /programs (GET, POST, DELETE)
     and the system page; only with the gate drivers off. An image without the loader keeps its own programs.
   On the card: 1024 words taken with the right sum, the observer's steps running on the loaded program, upload,
   a refused file and removal. Not done: a changed control law tried on the power stage.
   The larger waveform table (2026-12-05): 16,384 points instead of 512 (the player's g_points; its register 7
   says how many, psud and the pages take it from there). Loaded over /ws as before: a full table is about 300 kB
   of JSON, within the socket's 1 MB.
4. **Power stage bring-up on the new card**, in the Ti60's order with the user at the bench: gate supplies, DHB
   precharge and run, input boost, output bridge open loop, observer, closed loop, sequencer start/stop, trips;
   recalibrate the measurements (baseboard revision to be confirmed).
5. The Ti60's open items that remain (OPEN_ITEMS.md: boost peak current cutoff, measurement noise, output start
   offset, iac_out offset).

## Maintenance access, finding the card, a larger scope ring (plan, 2026-12-05)

Asked for by the user on 2026-12-05, in this order (the first two are one Linux update, the third needs an FPGA
image too).

### 1. SSH

- A user `admin`, password `admin` (the user's choice: a prototype on a bench network; not for a card anywhere
  else), with `sudo` for everything without a password. root keeps its password-less console login and no SSH
  login (dropbear refuses an empty password).
- dropbear's host keys on the data partition (/etc/dropbear -> /data/dropbear), so that the card is the same host
  after an update to the other slot.
- Check: `ssh admin@card`, `sudo -n true`, `scp`; the host key the same after an update.
- Done 2026-12-05: all of the above checked on the card (the host key the same after an update to the other
  slot); gesftpserver added for today's `scp` and `sftp`, which want an SFTP server.

### 2. Finding the card

The card's address is the LAN's DHCP server's choice and has changed between boots (.244, .248, .249, .250).
- mDNS: avahi-daemon (no D-Bus) answers for `tz100-psu.local` and announces the pages as an HTTP service. Windows
  resolves .local names itself; WSL behind its NAT does not hear multicast, so from WSL the name is asked through
  Windows.
- `bringup/find_card.sh`: prints the card's address: the mDNS name first, else a scan of the PC's /24 for psud's
  /system (the hostname in it). The other bring-up tools take the address from it.
- The system page already shows the address, MAC and hostname; the console (`ip addr`) always works.
- Check: `ping tz100-psu.local` from Windows, `find_card.sh` from WSL, after a reboot with a new lease.
- Done 2026-12-05. The efinix_tse driver cleared the interface's multicast flag, so avahi ignored eth0: patch
  0008 keeps it. From Windows the name resolves, pings and serves the pages; `find_card.sh` takes 3 s by the
  name, 7 s by the scan.

### 3. A scope ring past 64 MB

Now: 64 MB (4 M records of eight int16) from the 96 MB contiguous area, written by the scope's DMA in its direct
mode with self restart; its byte count is 26 bits, so one transfer is 64 MB at most.
- The scope's DMA in linked list mode (gen_ips.py `CH0_SGMode`): a circular chain of descriptors of 64 MB each,
  in memory psud gives it. The DMA stops at a descriptor still marked completed (as the Ethernet's receive DMA
  does), so psud re-arms each descriptor behind the capture, from its capture thread and the stream's loop.
- Size: 512 MB as the target (8 descriptors, 32 M records: 4.4 s at 7.35 MS/s, 32 s at 1 MS/s), half of the
  card's RAM, from a contiguous area made that much larger (reusable: Linux keeps movable pages there until psud
  takes it at its start). To be settled by what the allocation gives at boot; psud takes the largest power of two
  of descriptors it gets and reports it.
- FPGA: the scope's record counters and `g_deep_records` wide enough for the ring (register 12, the start record,
  and 22, the records written), the ring's size a register psud writes instead of a generic if the scope allows.
- psud: `RING_RECORDS` and the stream ring from the ring it got; captures up to the ring less the padding; the
  pages' maximum length from psud's hello.
- Check: a capture of the whole ring with the counter source continuous through it; the stream at 117 MB/s for a
  minute with re-arming (no overrun, every record in place); a deliberate stall of the client longer than the
  old ring's 0.55 s that the larger ring rides through.
- Done 2026-12-05, installed over the network (FPGA image and Linux in one bundle, no JTAG):
  - the ring is 512 MB (psud takes the length from the scope's register 13, so an older image still gets its
    64 MB), 8 descriptors of 64 MB (the stream: 512 messages, 64 a descriptor), a thread clearing the completed
    marks every 20 ms; the contiguous area 528 MB at the end of the memory; capability bit 3;
  - Efinix's DMA wrapper leaves the memory's read channel out when no channel reads data from memory, and the
    descriptors could not be fetched (the DMA busy, nothing moving): an unused memory-to-stream channel 1 brings
    the port (gen_ips.py, which now also fails when the generator silently writes nothing);
  - measured: 59.6 M consecutive records (953 MB, nearly two laps) at 119 MB/s with the counter unbroken; 60 s at
    117.6 MB/s asked: 7028 MB, no retransmission, no scope overflow; a client that stops reading for 3 s at
    100 MB/s: no overrun, every record in place (the 64 MB ring overran after 0.6 s); the end-to-end test.
  - Captures up to 32,000,000 samples (2026-12-05, the same day): one longer than 1,000,000 is not copied; its
    header goes to the pages over /ws ("download": true) and its samples from the stream's port (/capture?id=N,
    as the Ti60's long captures), sent from the ring by reference; the scope waits with its next capture until
    they are sent (or 3 s without anyone coming). Measured (`daemon/tests/capture_check.py`): 32,000,000 samples
    (512 MB) at 7.35 MS/s downloaded in 4.4 s (117 MB/s), the counter continuous through all, the trigger at its
    sample; the same from the scope page in Edge (512 MB in 4.6 s, plotted). Linux has about 450 MB left with
    the ring taken.

### 4. The golden image and the boot code over the network

Decided by the user on 2026-12-05: a card with either broken is recovered over JTAG anyway, so JTAG need not be
what writes them. After this JTAG is for a blank card and for a card that does not start; the console for the
first installation and for looking at a start that fails.
- Nothing stands behind the two (one copy each, read by the FPGA and by the on-chip boot loader), so a write that
  fails or loses its power leaves a card that does not start. psud (update.rs) therefore: writes them only on a
  card running a confirmed application image, with the gate drivers off; compares with the flash first and writes
  nothing that is there; reads back and writes again, three times at most; says so plainly when it failed.
- The golden image (`fpga/tz100_soc/images/golden_update.bin`, the header's role 0 and the build's version): taken
  only when the card runs that same build as its application image, both from committed sources. Golden and
  application are one design, so the golden image written has been seen working on this card.
- The boot code (`linux/output/images/boot_update.bin`: OpenSBI and U-Boot): nothing of it can be tried by psud,
  and nothing need be (the user, 2026-12-05): a boot code that does not start costs a JTAG session, as any card
  that does not start does. It can be tried beforehand from the console if one is at hand (u-boot.bin to
  0x02040000 over TFTP, `go 0x02040000`).
- Both through the update page (a confirmation first) or `curl --data-binary @file http://card/update`.
- Done 2026-12-05 on the card: a golden image labelled as another build refused; the golden image of the running
  build (b0289b1) written in 32 s, the partition's checksum the file's, a second upload "already in the flash";
  the boot code as built found in the flash already (nothing written: OpenSBI and U-Boot have not changed since
  2026-12-04, so the boot code's write itself has only run in psud's tests). Open: a power cycle, the first start
  from the new golden image.

### 5. A start that failed, looked at without the console

- The kernel's messages in memory that a reset of the processor leaves alone (pstore's ramoops, 1 MB at
  0x1ee00000, the console and a panic's record): after a watchdog reset following a hang, a panic or a reboot the
  next start finds what the last one said. A power cycle or an FPGA reload loses it.
- `S02bootlog` counts the starts and keeps what it finds under /data/log/starts (the last 10); psud's log is on
  the data partition (/data/log/psud.log, each start marked). The system page shows this start's number, psud's
  log and the last three kept starts (a panic's opened).
- Done 2026-12-05, on the card: a reboot kept ("reboot: Restarting system" its last line); a panic forced with
  sysrq, the watchdog's reset, the card back by itself and the panic's trace on the system page.
- Not covered: a start that never reaches Linux (the boot loader, U-Boot) and one that ends in a power cycle.

### 6. A blank card (design, 2026-12-05; not built)

Today (BRINGUP.md steps 1 to 6): JTAG writes the flash, then at the console U-Boot is told to fetch Linux over
TFTP, and in that Linux the eMMC image is fetched and written by hand. One step instead, with JTAG and no console:

    bringup/install_card.sh         # the PC on the card's LAN, the card on JTAG

- **U-Boot installs when it finds no Linux.** Its boot command, after both slots: if neither holds a kernel
  (`ext4load` of /boot/Image fails on both; not the tries running out, which is a Linux that does not come up and
  refills them), `run netinstall`: DHCP, then the kernel, the device tree and the root filesystem as an initramfs
  from the TFTP server `serverip`, booted with `tz100.install=<server>` on the kernel's command line. The same
  three files as the console procedure (`Image`, `linux.dtb`, `rootfs.cpio.uboot`).
- **Where the server is**: `install_card.sh` writes it. The flash image it programs carries a U-Boot environment
  (0x780000 and its copy) with `serverip` set to the PC's address on the card's LAN; a card set up elsewhere
  later gets it with `fw_setenv`. No DHCP option is needed from the LAN's router.
- **The installer is the root filesystem itself.** An init script early in the start (before the data partition's):
  with `tz100.install=` on the command line it fetches `emmc.img.gz` and its MD5 from the server, writes the
  eMMC, reads it back against the MD5, and restarts; on a mismatch it tries again, three times, then waits for a
  power cycle to start over. Without the argument it does nothing. The image has the partition table and slot A;
  slot B and the data partition (formatted at its first mount) fill themselves at the first update and start.
- **The PC's side**: the script builds the list of what it serves, starts a TFTP server for the time of the
  installation (the read-only one of the bring-up, as part of the repository), programs the flash over JTAG
  (`flash.sh`: both FPGA images, the boot code, the environment), tells the user to power-cycle the card (after
  JTAG the FPGA takes its images only then), and waits for the card to answer by its name (`find_card.sh`),
  showing the files as they are fetched, which is the progress there is without a console.
- **Also the way back for a card whose eMMC is lost** (both slots unreadable): with a server at `serverip` it
  installs itself again, the data partition untouched. Without a server it stays in U-Boot retrying.
- To settle when it is built: an image that gzips to what TFTP carries quickly (emmc.img.gz is about 20 MB, 20 s
  at the rate the bring-up saw); whether U-Boot's own `gzwrite` can be trusted now with the eMMC controller of
  2026-12-04 (it would make the initramfs detour unnecessary); the first trial on the bench card is safe as long
  as it starts from a card with a good slot B and the console at hand (the image writes slot A only).

## The FPGA's structure (2026-12-05, asked for by the user)

Aim: every module with a package and its ports as in/out records, and the overlaps the conversion from the Ti60
design left taken out.

Done:
- The dead leftovers removed (the Ti60's top level kept for reference, the HyperRAM's register names, the
  transmit path's diagnostic counters, comments naming the Ti60's files).
- One carrier for both bridges (`bridge_carrier`).
- Packages and record ports for: ad_subsystem, scope_subsystem, supply_sequencer, dhb_test, output_bridge_test,
  output_control_processor, input_boost_control (and its steps on the processor, boost_step_pkg),
  dhb_voltage_controller, dhb_protection, measurement_scaler's output, waveform_player, gate_power, lcd_display,
  touch_reader, bridge_carrier, dhb_modulator, dhb_deadtime, dhb_precharge, full_bridge, full_bridge_modulator,
  voltage_modulator, ads7056, board_adc, sdm_adc (dhb_bridge and pi_controller had them).
  Each step: the 173 testbenches, an Efinity build with its timing met, and the build loaded over JTAG on the card
  (the measurements as before, the stream and a capture with every record checked, the end-to-end test).
- How: the old port names stay as signals inside each module, connected to the records' fields at the top of its
  architecture, so each step was mechanical. To do, module by module: the bodies using the fields themselves.

A VHDL top level (2026-12-05): `tz100_soc_top.vhd` has the card's pins, the SoC platform (`tz100_soc_platform.v`,
the former top level without the PSU logic: Efinix's modules, 200 ports passed through as they are), the register
bus's clock crossing and psu_core, whose ports are now records (psu_core_pkg: the APB slave, the pins by what they
are); the pins' nets and the card ADC's mux order are in the top level. Checked as the other steps.

The Ethernet transmit path (2026-12-05): `eth_tx_path` (fpga/source/ethernet) holds the segmenter, the checksum
inserter and the pause after each frame, which was loose logic in the Verilog platform; its ports and the two
stages' are eth_stream_pkg's records. The platform hands the DMA's frames out to the top level and takes the
MAC's back. tx_tso_chain_tb runs the whole path and checks the pause and the DMA's tdest with every byte.

The last plain ports (2026-12-05): apb_cdc (apb_pkg's records, which psu_core's APB ports now are too),
remote_update (remote_update_pkg: the reconfiguration interface, a record in psu_core's pins), async_fifo
(async_fifo_pkg, the data's width the user's) and the measurement scaler's input (raw_measurements_record).
Every module of ours now has its ports as records but clocks, resets and a stream's ready; most bodies still
use the old names as signals glued to the records at the top of the architecture.

The logic's memory access (2026-12-05): `fpga/source/axi_master`. axi_master_pkg has what a module uses to read
and write the SoC's memory, in the register bus package's manner (init_memory_access, request_write,
request_read, memory_is_busy, write_is_done, read_is_ready, get_read_data, access_failed on two records), and the
AXI4 master port's records. axi_master is the master (one 32 bit word a request, as a full width beat of the
128 bit port; only addresses in its window, on the card the device tree's linux,cma 0x1f000000..0x3fffffff),
memory_access_cdc takes the requests from the PSU logic's clock to the memory port's. The platform's DDR
interconnect has it as its fourth master. psu/memory_access_test (registers 1380.., capability bit 4) does one
access from the register bus: the example of the calls, and the path's test on the card
(bringup/memory_access_test.sh: the FPGA and Linux read each other's writes, outside the window fails). Not
there: bursts (a word takes about 0.2 us of the port and two clock crossings), and a user in the control logic.

The scope's ring without a DMA (2026-12-05): `ring_writer` (fpga/source/axi_master, ring_writer_pkg's calls:
restart_ring, write_record, ring_is_ready, ring_is_full, get_written) writes 16 byte records around a ring in the
SoC's memory in AXI write bursts of whatever its FIFO holds (up to 16 beats, never over a burst boundary or the
ring's end), so a capture's last records are in memory without padding. scope_subsystem uses it in place of
scope_axis_writer and Efinix's DMA, which are gone from the design (gen_ips.py, the platform); psud gives the
ring's place in registers 1390.. (capability bit 5) and keeps the DMA path for older images (the golden image
fda392d). The ring is accepted only inside linux,cma (0x1f000000..0x3fffffff) at a 4 kB page. On the card: the
stream at 120 MB/s and captures of 4 and 32 million samples complete; descriptors and psud's re-arm thread are
no longer used.

Blocks in the memory access (2026-12-05): axi_master_pkg has block transfers beside the single words
(request_block_write, request_block_read, block_data_is_wanted, write_block_data, block_data_is_ready,
get_block_data, block_is_done, block_stays_in_page): up to 256 beats of 128 bits (4 kB) as one AXI burst, never
across a 4 kB page, all of the block inside the master's window, else refused without a transaction. The side
that receives the beats paces them: a write's are asked for one at a time with a clock's strobe and answered on
that clock, a read's come as strobes, at most one a clock. memory_access_cdc carries the beats in an async_fifo
each way, each a whole block deep, so neither side waits for room; a write's burst starts when all its beats have
crossed, so the interconnect is not held for the user. axi_master feeds the write channel from a buffer of four
beats. Testbenches: axi_master_tb with bursts (random stalls, blocks at a page's end, refused ones, words and
blocks mixed), memory_access_test_tb (the registers' block test through the master into axi_memory_model, which
now reads too). memory_access_test (registers 1384..1389) writes a block of a counting pattern and checks one by
reading it in the FPGA; bringup/memory_access_test.sh has the card's check. On the card (build 038981a5, slack
+0.965 ns): a page written by the FPGA and read by Linux without a differing word, the same checked by an FPGA
block read, a pattern written by Linux found by the FPGA, the page crossing, outside the window and 257 beats
refused; a page takes 618 clocks of 125 MHz to write (4.9 us from the request, the user's 256 beats included)
and 300 to read (2.4 us, 1.7 GB/s), against about 0.2 us a word before. The stream, a capture and the
end-to-end test as before.

The measurement log (2026-12-05): measurement_logger (fpga/source/measurements; measurement_logger_pkg has the
record and the registers) writes every value measurement_scaler puts out as a 16 byte record (the 125 MHz clocks
since the FPGA started, the value with 20 fractional bits, the channel, the record's number) through a ring_writer
of its own, the interconnect's fifth master (M_LOG, ports through the platform and the top level as the scope's).
Registers 1400..1407 (the ring's place, a restart, the records in the memory as 64 bits, those dropped, the
clocks now), capability bit 6. psud (measurement_log.rs) allocates a 4 MB ring (262144 records) after the scope's,
restarts the log at its start and serves it: GET /measurements/log?from=N (the binary records, the numbers in
X-Log-First, X-Log-Next, X-Log-Written), /measurements/log/status (with the clocks and the time read together, and
the channels' names, units and signs), and /log?from=N on the stream's port, which follows the log from its ring
by reference as the stream does: a request a megabyte took psud about 17 ms to copy out of the ring, no faster
than the FPGA writes it, so a reader polling HTTP fell a ring behind. On the card (build abb2bc2, slack +0.626 ns):
1.55 M records/s, 25 MB/s (the sigma-delta currents 312.5 kHz each, the muxed ADC's five channels 107 kHz, the
sampled output current 80 kHz), so the ring holds the last 0.17 s; daemon/tests/measurement_log_check.py followed
it for 6 s (9.5 M records) without a gap or a dropped record, every channel at its rate, the values as /system's.
The stream (119 MB/s in four runs of six, 57 and 110 in two right after the log's check), a capture and the
end-to-end test as before. The first install fell back to the golden image: the card had a new DHCP address and
the wait for it polled the old one, so nothing confirmed the image; poll bringup/find_card.sh's address.

axi_stream_pkg (2026-12-05): fpga/source/common/axi_stream_pkg has an AXI stream record with its widths left
open (tvalid, tdata, tkeep, tdest, tlast; the ready a std_logic of its own) and its calls (init_stream,
write_stream, set_stream_dest, set_stream_keep; stream_data_is_valid, stream_data_is_kept, stream_is_last,
get_stream_data, get_stream_dest, stream_is_ready, write_was_accepted). eth_stream_record is its 8 bit subtype;
tx_tso_segmenter, tx_checksum_inserter and eth_tx_path use the calls instead of the signals glued to their ports.
The first build (521d5a0) passed every testbench and did not start Linux on the card (twice: the reload came back
to the golden image, no start of its own): its new code read the out ports' records inside the modules and built
aggregates from the 'range of unconstrained out parameters, which nvc takes and Efinity apparently does not. With
neither (each stage reads an internal signal it copies to its port, a combinational writer starts from
eth_stream_idle, write_stream assigns tvalid, tdata and tlast only) build 7e307dc (slack +0.911 ns) runs: three
streams of 6 s at 119 MB/s, 1,473,112 segments and no retransmission; a capture, the end-to-end test, the
measurement log and the memory access as before. Note for later work: keep to plain VHDL in synthesised code
here (no out port reads, no attributes of unconstrained out parameters); a testbench does not catch it. And psud,
on any start of the application image, installs the root filesystem's FPGA image over one uploaded by hand when
they differ: an image uploaded alone lasts until the next start; put it in a bundle.

Not done:
- The overlaps that change how the power stage is driven, for the bench and the user's review: the bridges'
  drivers apart from their tests (dhb_test, output_bridge_test), with the sequencer using the drivers' records
  instead of their registers' meaning; the DHB's voltage loop onto the processor, and one filtering of the DC
  links instead of three; one module for the trips, the watchdogs and why the supply stopped.

## The overlaps in driving the power stage (proposal, 2026-12-05; for the user's review, nothing built)

What PLAN.md's "The FPGA's structure" left: the bridges' drivers are inside their tests, the sequencer starts
them by what their tests' registers hold, the DC links are filtered in three places, and the trips, the
watchdogs and the reasons a run stopped are spread over five modules. Each change below alters how the gates are
driven, so each is a step of its own, built and tried on the bench with the user before the next. The power stage
stays off until the user is there.

### Where things are now

- DHB: dhb_test (fpga/psu) holds dhb_bridge (precharge, run, dead time), the trip's gate cut-off, the crossing
  of the phase and of the precharge's voltages to dhb_clock, the burst and run-time logic and the register map.
  Its precharge compares the DC links as raw ADC counts, each averaged over 4096 readings (2.1 ms).
- Output bridge: output_bridge_test holds full_bridge, voltage_modulator, the arming at the sample timer, the
  stop sources, the closed loop's ramp down, its watchdog, the step test, the square wave and the waveform
  choice.
- Input boost: input_boost_control holds the leg choice, the gate, its overvoltage stop, its watchdog and its
  register map; its PI runs on output_control_processor's core.
- The DC links: dhb_voltage_controller filters both (first order, 2^6 readings) for its PI and gives the
  filtered secondary to voltage_modulator; dhb_test averages the raw counts; input_boost_control takes the
  primary's period mean. dhb_protection counts raw scaled readings in a row.
- Stops: dhb_protection's trip (over current, over voltage, latched, cleared by the sequencer or the bus), the
  boost's overvoltage stop and watchdog, the output bridge's watchdog, the face panel's STOP (psu_core: the
  output, then the DHB after 50 ms at most, the boost held off 100 ms), the sequencer's step timeouts. Why a run
  stopped: the sequencer's bits 15:12, the boost's status bits 1..4, the output test's bit 3.

### Step 1: the drivers apart from their tests (behaviour unchanged)

- fpga/source/dhb/dhb_driver (dhb_driver_pkg): dhb_bridge, the trip's cut-off of all four gates, the crossings
  to dhb_clock, the precharge's averaging and the run/hold logic. In: start, stop, hold, trip, phase, the two
  DC links' readings, a settings record (period, pulse width, ramp, margin, burst length, run time, inverted).
  Out: running, charged, failed, period_start, the gates, the burst counts. Calls in the manner of
  axi_master_pkg: start_dhb, stop_dhb, hold_dhb, dhb_is_running, dhb_is_charged, dhb_failed.
- fpga/source/inverter/output_bridge_driver (its pkg): full_bridge, voltage_modulator, the arming at the sample
  timer, the stops (DHB stopped, trip, stop) and the closed loop's ramp down. In: arm, stop, allowed, trip,
  the reference (duty or volts), closed loop or not, the DC link. Out: running, active, period_start, sample,
  the legs, the applied reference. Calls: arm_output, stop_output, output_is_running, output_is_active.
- dhb_test and output_bridge_test keep their register maps, the step test, the square wave and the waveform
  choice, and drive the drivers through the calls. The registers' numbers and meanings stay, so psud and the
  pages need nothing.
- The sequencer gets the drivers' records instead of pulses that mean "as dhb_test's registers have it":
  supply_sequencer_out carries a dhb command (start, hold, stop) and an output command (arm, stop);
  supply_sequencer_in the drivers' status records. psu_core joins the commands of the test, the sequencer and
  the panel's STOP in one place before each driver.
- Proof: the existing testbenches unchanged in what they check (dhb_test_tb, output_bridge_test_tb,
  supply_sequencer_tb, psu_core_tb, dhb_bridge_tb, full_bridge_tb, voltage_modulator_tb), and a new equivalence
  testbench for each bridge: the current module (kept under sim/ as the reference, from this commit) and the new
  test plus driver side by side, the same random register writes, starts, stops, trips and measurements, every
  gate compared clock by clock for some hundred runs.

### Step 2: one module for the trips, the watchdogs and why the supply stopped

- fpga/psu/supply_protection (its pkg): dhb_protection's trips, the boost's overvoltage stop, one watchdog for
  the software (one kick register; the boost's and the output's watchdogs then read it), the panel's STOP
  sequence (now in psu_core), and the first cause of each stop latched with the measurement log's clock count
  (the 64 bit clocks since start, so a stop can be found in the log): trip over current or over voltage (which
  channel, the value), boost overvoltage, watchdog, panel STOP, a sequencer timeout, a bridge stopped by itself.
  Out: trip (all gates off), stop_output, stop_dhb, inhibit_boost, and the cause record for the sequencer and
  the registers.
- The drivers keep only their trip input (gates off at once); the boost loses its own overvoltage stop and
  watchdog for supply_protection's outputs. Registers: a new block for the cause and its clock count; the old
  status bits kept, read from the cause record, so psud keeps working; psud then shows the cause on the system
  page.
- Proof: dhb_protection_tb and input_boost_control_tb unchanged in what they check, a supply_protection_tb (each
  cause alone and two at once: the first one kept), psu_core_tb with a trip, a watchdog lapse and the panel's
  STOP during a run, each stopping the gates within the same clocks as now.

### Step 3: the DC links filtered once, and the DHB's voltage loop on the processor (behaviour changes)

- fpga/source/measurements/dc_link_filter: both links' first order filter (the controller's, 2^n readings) and
  their switching period means, from the scaled stream; one place for the DHB controller, voltage_modulator,
  the boost's PI and the precharge.
- The precharge then compares scaled volts instead of 4096 averaged ADC counts: register 5's margin (84 counts,
  5 V) would be in volts. A decision for the user: keep the register in counts (converted with the scaling) or
  change its meaning with psud and the pages.
- dhb_voltage_controller keeps its registers and the phase's scaling; its PI becomes a program on
  output_control_processor's core, as the boost's. The core now steps the observer twice a switching period
  and the boost once; the DHB's PI updates on each secondary reading (107 k/s), too often for the core. It
  would step once a switching period (40 k/s) on the filtered links: the loop's sampling changes, so ki per
  update is retuned (x 2.7) and the crossover checked against the filter's 0.6 ms.
- Proof: a testbench with a DHB plant model (the links' capacitances and a phase to current gain, to be
  measured on the bench first: none is recorded yet) closed around the old and the new controller: step
  responses of the secondary to a primary step and to a load step, the new within 10 % of the old in overshoot
  and settling; the core's cycle count per period with all three programs measured in
  output_control_processor_tb, with margin.

### Bench steps (each step, with the user; the lab supply current limited, the previous image kept in the other
### RAUC slot so a bundle reverts it)

1. The power stage still off: the gate supplies only (supply sequencer start), the gate pins on the scope with
   the bridges off: nothing switches.
2. The input source at a low voltage (30 V), the boost alone to its reference: the link's capture against the
   one taken with the image before the step.
3. The DHB's precharge burst alone, then a run: the secondary link's capture and the burst counts against
   before; the phase under the controller (step 3: against the plant model's prediction).
4. The output bridge open loop step, then the closed loop square wave into the resistive load: the current's
   and the voltage's captures against before.
5. The stops, each during a run: the over current trip (its limit lowered to provoke it), the over voltage
   trip (the limit lowered), the watchdog (the page closed), the panel's STOP, a sequencer timeout (the boost's
   reference set out of reach): all gates off in the same time as before, the cause on the system page.
6. Then the source raised towards the working voltage in steps, steps 2 to 5 at each.

The order is 1, 2, 3: step 1 is renaming with an equivalence proof, step 2 moves the stops into one place with
the same timings, step 3 changes the DHB's control and wants the most bench time.

