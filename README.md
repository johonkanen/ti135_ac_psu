# tz100_ac_psu

The AC in, AC out lab power supply of [ti60_ac_inout_psu](https://github.com/johonkanen/ti60_ac_inout_psu) on
the [efinix_soc_board](https://github.com/johonkanen/efinix_soc_board) control card with an Efinix
**Ti135N484C4** (the first board) or **Tz100N484C3**: Linux on the FPGA's hard quad-core RISC-V, 1 GB LPDDR4,
Gigabit Ethernet, eMMC.

Status (2026-12-04): the first card (Ti135N484C4) runs this design and Linux, and is updated over the network
only (FPGA and Linux A/B with RAUC); the power stage is not yet run. See **[issues.md](issues.md)** for the card's
state and **[PLAN.md](PLAN.md)** for the plan.

| Path | What |
|---|---|
| `fpga/source/` | VHDL shared with ti60_ac_inout_psu: modulators (`dhb/`, `inverter/`), measurements, control, ADCs, LCD; the hVHDL libraries and `fpga_scope` are submodules |
| `fpga/psu/` | the PSU logic around the SoC: register map, ADC subsystem, gate supplies, sequencer, tests, scope, remote update; `reference_ti60_top.vhd` is the Ti60 top level the card's is made from |
| `fpga/tz100_soc/` | the card's SoC design: hard RISC-V, LPDDR4, UART, flash, Ethernet, eMMC (`./build.sh`) |
| `fpga/efinix_ess/` | Efinix's unified hardware design (submodule): the Ethernet and eMMC sources the SoC design uses |
| `web/` | the web pages (oscilloscope, data collection, waveform, update) |
| `linux/` | Linux: `build.sh`, Buildroot 2025.02.7 (`buildroot/`), Efinix's external tree (`br2-efinix/`) and the card's (`br2-tz100/`) |
| `daemon/` | psud, the PSU daemon in Rust: the web pages, the scope and supply over WebSocket, the stream |
| `bringup/` | JTAG load and flash scripts; the procedure is in [BRINGUP.md](BRINGUP.md) |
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
`application.bit` (JTAG), `flash.hex` (`bringup/flash.sh`), `application_update.bin` (the update page).
`./build.sh compile` rebuilds the application image only, `./build.sh images` the flash images. The chip:
`FPGA_DEVICE=ti135` (default, Ti135N484 C4) or `tz100` (Tz100N484 C3) for `./build.sh` or `./build.sh peri`,
which record it; the other commands build for the recorded chip (`fpga_device.py`).

## Linux

`linux/build.sh` (Buildroot; the first build takes about half an hour). Images in `linux/output/images/`. Host
packages as Buildroot's manual lists them; the Zephyr SDK 1.0.1 (`~/zephyr-sdk-1.0.1`) builds the FPGA's on-chip
boot loader.

## Daemon

In `daemon/`: `cargo test`; `cargo run -- --sim --http 127.0.0.1:18080 --stream 127.0.0.1:15004 --web ../web
--files /tmp/psud` serves the pages with a simulated card; `python3 tests/test_end_to_end.py localhost:18080`
(`STREAM_PORT=15004`) checks it. The card's build: `linux/build.sh` (Buildroot package `psud`), or
`cargo build --release --target riscv32gc-unknown-linux-gnu` after a Buildroot build (its linker and glibc).
Rust: rustup with the nightly of `daemon/rust-toolchain.toml`.

## Testbenches

From the root of the repository: `python3 vunit_run.py -p 8`.

## Licence

MIT (`LICENSE`); `web/uPlot.iife.min.js` is uPlot's, MIT (`web/LICENSE.uPlot`).
