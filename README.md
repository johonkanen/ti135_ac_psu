# ti135_ac_psu

The AC in, AC out lab power supply of [ti60_ac_inout_psu](https://github.com/johonkanen/ti60_ac_inout_psu) on
the [efinix_soc_board](https://github.com/johonkanen/efinix_soc_board) control card with an Efinix
**Ti135N484C4** (the first board) or **Tz100N484C3**: Linux on the FPGA's hard quad-core RISC-V, 1 GB LPDDR4,
Gigabit Ethernet, eMMC.

Status (2026-12-05): the first card (Ti135N484C4) runs this design and Linux and is worked with over the network
only: updates (Linux A/B with RAUC, the FPGA's images, the boot code), SSH, the pages. The scope streams every
sample at the link's speed (7.35 MS/s on eight channels, 117 MB/s) and captures up to 32,000,000 samples. The
power stage is not yet run. See **[next.md](next.md)** for where it stands, **[issues.md](issues.md)** for the
card's state, **[PLAN.md](PLAN.md)** for the plans and their results and **[CPU_HANG.md](CPU_HANG.md)** for the CPU cores'
hang and the fences in the firmware that avoid it.

| Path | What |
|---|---|
| `fpga/source/` | VHDL shared with ti60_ac_inout_psu: modulators (`dhb/`, `inverter/`), measurements, control, ADCs, LCD; the hVHDL libraries and `fpga_scope` are submodules |
| `fpga/psu/` | the PSU logic around the SoC: register map, ADC subsystem, gate supplies, sequencer, tests, scope, remote update |
| `fpga/tz100_soc/` | the card's design (`./build.sh`): the top level `tz100_soc_top.vhd` (the PSU logic on the card's pins) and the SoC platform `tz100_soc_platform.v` (hard RISC-V, LPDDR4, UART, flash, Ethernet, eMMC: Efinix's modules) |
| `fpga/efinix_ess/` | Efinix's unified hardware design (submodule): the Ethernet and eMMC sources the SoC design uses |
| `web/` | the web pages (oscilloscope, data collection, waveform, system with the updates) |
| `linux/` | Linux: `build.sh`, Yocto 6.0 LTS "wrynose" (`yocto/`: BitBake, OpenEmbedded-Core, meta-openembedded, meta-rauc), the card's layer (`meta-tz100/`: recipes, and the card's own files in `board/`) and Efinix's files (`br2-efinix/`) |
| `daemon/` | psud, the PSU daemon in Rust: the web pages, the scope and supply over WebSocket, the stream, the updates, the scaling, the control programs (`programs/control.prog`); `tests/` the checks run against a card |
| `bringup/` | `find_card.sh` and `card.sh` (the card's address, a command on it over SSH); the JTAG load and flash scripts and the console tools of the first installation, whose procedure is in [BRINGUP.md](BRINGUP.md) |
| `vunit_run.py` | the VHDL testbenches |

## Setup

```
git clone --recursive <this repository>
```

Tools: Efinity 2026.2 in `~/efinity/2026.2`, a Java 17 runtime in `~/.local/opt/temurin17-jre` (Efinix's IP
generator), nvc and VUnit for the testbenches.

## FPGA

In `fpga/tz100_soc`: `./build.sh` (the interface project, the IPs, the golden and application images at once and
the flash images; `./build.sh ips` once first generates all IPs, about 8 minutes). In `images/`: `golden.bit` and
`application.bit` (JTAG), `flash.hex` (`bringup/flash.sh`), `application_update.bin` and `golden_update.bin` (the
system page; a Linux update carries the application image, so these are for an FPGA image alone).
`./build.sh compile` rebuilds the application image only, `./build.sh images` the flash images. The chip:
`FPGA_DEVICE=ti135` (default, Ti135N484 C4) or `tz100` (Tz100N484 C3) for `./build.sh` or `./build.sh peri`,
which record it; the other commands build for the recorded chip (`fpga_device.py`).

## Linux

`linux/build.sh` (Yocto 6.0 LTS). Images in `linux/output/images/`:
`update.raucb` (the update a card takes over the network), `boot_update.bin` (OpenSBI and U-Boot, likewise: into a second slot, tried, the first one kept),
`emmc.img` and `flash_boot.bin` (a first installation).

```
git submodule update --init linux/yocto/bitbake linux/yocto/openembedded-core linux/yocto/meta-openembedded linux/yocto/meta-rauc linux/br2-efinix
linux/build.sh                          # all images
linux/build.sh psud                     # one recipe: psud, linux-tz100, u-boot-tz100, opensbi-tz100, tz100-image, ...
linux/build.sh -c menuconfig linux-tz100
```

What the card has is in `linux/meta-tz100`: the versions of Linux, U-Boot and OpenSBI in their recipes' names, the
packages in `recipes-core/images/tz100-image.bb`, the start scripts and settings in `board/rootfs_overlay`, the
device trees, patches and configurations in `board/`. The settings of this PC's build (jobs, download and shared
state directories) are in `linux/build/conf/local.conf`, written once from `conf/templates/default`.

Host packages as the Yocto manual lists them (Ubuntu 22.04 works). The compilers and other tools for the PC are
fetched built from the Yocto Project's server when Python has the `websockets` module
(`python3 -m venv ~/.yocto-venv; ~/.yocto-venv/bin/pip install websockets`, which `build.sh` finds), and are built
here otherwise. The Zephyr SDK 1.0.1 (`~/zephyr-sdk-1.0.1`) builds the FPGA's on-chip boot loader.

## Daemon

In `daemon/`: `cargo test`; `cargo run -- --sim --http 127.0.0.1:18080 --stream 127.0.0.1:15004 --web ../web
--files /tmp/psud` serves the pages with a simulated card; `python3 tests/test_end_to_end.py localhost:18080`
(`STREAM_PORT=15004`) checks it. The card's build is Yocto's recipe `psud` (`linux/build.sh psud`,
or with all of Linux), with OpenEmbedded's Rust; `daemon/rust-toolchain.toml` names the same version for rustup, for
the tests and the simulated card on the PC.

## Testbenches

From the root of the repository: `python3 vunit_run.py -p 8`.

## Licence

MIT (`LICENSE`); `web/uPlot.iife.min.js` is uPlot's, MIT (`web/LICENSE.uPlot`).
