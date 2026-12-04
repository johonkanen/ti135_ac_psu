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
   (reserved 64 MB at 0x3c000000).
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
7. **Bring-up on the card** (`BRINGUP.md`, written in phase 2-4): rails and sequencing, JTAG ID, flash, DDR
   calibration, U-Boot, Linux, Ethernet, eMMC, ADCs, header I/O, then the power stage.
8. **Stream rate**: measure (c) on the card; if short of 62.5 MB/s, (a).

## Risks

- **No dev kit**: the first boot of the hard SoC, the DDR calibration and the drivers happen on the new card.
  Mitigation: a staged bring-up design (UART + DDR test before Linux), JTAG and the Efinity debugger.
- **Hard SoC on Topaz**: Efinix's examples are Titanium only. The IP accepts Topaz with package 484.
- **Rust tier 3 target**: build-std on nightly; pin the nightly version.
- **Stream rate under Linux**: unknown until measured; (a) is the fallback.
