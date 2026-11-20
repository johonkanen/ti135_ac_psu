# Plan: the AC in/out PSU on the Tz100 card, with Linux

Started 2026-11-20. The power supply and its FPGA logic come from
[ti60_ac_inout_psu](https://github.com/johonkanen/ti60_ac_inout_psu) (Ti60F225, Sapphire soft CPU, Zephyr). The
control card is [efinix_soc_board](https://github.com/johonkanen/efinix_soc_board) (locally
`~/dev/efinix_soc_board`), designed for the Ti135N484I3 and ordered on 2026-11-17, populated here with a
**Tz100N484C3**. Zephyr is replaced by **Linux** on the FPGA's hard quad-core RISC-V.

## Decisions

| | Decision | Date |
|---|---|---|
| FPGA | Tz100N484C3 on the Ti135N484 board, no board change | 2026-11-20 |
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
2. **Bring-up FPGA design** (`fpga/tz100_soc`): Interface Designer project from the board's pin plan (script in
   this repo, device Tz100N484 C3), hard SoC + LPDDR4 (600 MHz or lower) + UART + SPI flash + TSEMAC + eMMC host,
   all J3 outputs held off (translator OE high), an LED heartbeat. Builds through place and route; `soc.h` out.
3. **Linux for the card** (`linux/br2-external`, external tree beside br2-efinix): board `tz100_psu`: defconfig,
   device tree from `soc.h` (memory 1 GB, UART, SPI flash with partitions, TSEMAC + RTL8211F at its MDIO address,
   eMMC), OpenSBI platform, U-Boot environment. Build output: flash image (bitstream + OpenSBI + U-Boot) and an
   eMMC image.
4. **First programming path without a removable card**: JTAG writes the flash once; U-Boot fetches the eMMC image
   over TFTP and writes it (`mmc write`). Documented as the bring-up procedure.
5. **Rust daemon** (`daemon/`): register bus over `/dev/mem`, the web pages, the scope's endpoints, the stream (c),
   the update page. Runs on the host against a simulated register file, so it is tested before the card.
6. **PSU FPGA design**: `fpga/psu/reference_ti60_top.vhd` becomes the card's top level: the Ti60 pins mapped to the
   card's pin plan names (J3 through the translators, ADC, LCD/touch on HVIO), the APB bridge to the hard SoC, the
   scope DMA writing a ring in reserved DDR. Gate outputs safe while unconfigured and while the CPU is not up.
7. **Bring-up on the card** (`BRINGUP.md`, written in phase 2-4): rails and sequencing, JTAG ID, flash, DDR
   calibration, U-Boot, Linux, Ethernet, eMMC, ADCs, header I/O, then the power stage.
8. **Stream rate**: measure (c) on the card; if short of 62.5 MB/s, (a).

## Risks

- **No dev kit**: the first boot of the hard SoC, the DDR calibration and the drivers happen on the new card.
  Mitigation: a staged bring-up design (UART + DDR test before Linux), JTAG and the Efinity debugger.
- **Hard SoC on Topaz**: Efinix's examples are Titanium only. The IP accepts Topaz with package 484.
- **Rust tier 3 target**: build-std on nightly; pin the nightly version.
- **Stream rate under Linux**: unknown until measured; (a) is the fallback.
