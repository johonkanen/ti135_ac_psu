# tz100_ac_psu

The AC in, AC out lab power supply of [ti60_ac_inout_psu](https://github.com/johonkanen/ti60_ac_inout_psu) on
the [efinix_soc_board](https://github.com/johonkanen/efinix_soc_board) control card with an Efinix
**Tz100N484C3**: Linux on the FPGA's hard quad-core RISC-V, 1 GB LPDDR4, Gigabit Ethernet, eMMC.

Status: being set up, see **[PLAN.md](PLAN.md)**.

| Path | What |
|---|---|
| `fpga/source/` | VHDL shared with ti60_ac_inout_psu: modulators (`dhb/`, `inverter/`), measurements, control, ADCs, LCD; the hVHDL libraries and `fpga_scope` are submodules |
| `fpga/psu/` | the PSU logic around the SoC: register map, ADC subsystem, gate supplies, sequencer, tests, scope, remote update; `reference_ti60_top.vhd` is the Ti60 top level the card's is made from |
| `fpga/tz100_soc/` | the card's SoC design: hard RISC-V, LPDDR4, UART, flash, Ethernet, eMMC (`./build.sh`) |
| `fpga/efinix_ess/` | Efinix's unified hardware design (submodule): the Ethernet and eMMC sources the SoC design uses |
| `web/` | the web pages (oscilloscope, data collection, waveform, update) |
| `linux/` | Linux: `build.sh`, Buildroot 2025.02.7 (`buildroot/`), Efinix's external tree (`br2-efinix/`) and the card's (`br2-tz100/`) |
| `bringup/` | JTAG load and flash scripts; the procedure is in [BRINGUP.md](BRINGUP.md) |
| `vunit_run.py` | the VHDL testbenches |

## Setup

```
git clone --recursive <this repository>
```

Tools: Efinity 2026.1 in `~/efinity/2026.1`, a Java 17 runtime in `~/.local/opt/temurin17-jre` (Efinix's IP
generator), nvc and VUnit for the testbenches.

## FPGA

In `fpga/tz100_soc`: `./build.sh` (the interface project, the IPs and the bitstream; `./build.sh ips` once first
generates all IPs, about 8 minutes). The bitstream is `outflow/tz100_soc.hex`.

## Linux

`linux/build.sh` (Buildroot; the first build takes about half an hour). Images in `linux/output/images/`. Host
packages as Buildroot's manual lists them; the Zephyr SDK 1.0.1 (`~/zephyr-sdk-1.0.1`) builds the FPGA's on-chip
boot loader.

## Testbenches

From the root of the repository: `python3 vunit_run.py -p 8`.

## Licence

MIT (`LICENSE`); `web/uPlot.iife.min.js` is uPlot's, MIT (`web/LICENSE.uPlot`).
