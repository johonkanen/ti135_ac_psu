# tz100_ac_psu

The AC in, AC out lab power supply of [ti60_ac_inout_psu](https://github.com/johonkanen/ti60_ac_inout_psu) on
the [efinix_soc_board](https://github.com/johonkanen/efinix_soc_board) control card with an Efinix
**Tz100N484C3**: Linux on the FPGA's hard quad-core RISC-V, 1 GB LPDDR4, Gigabit Ethernet, eMMC.

Status: being set up, see **[PLAN.md](PLAN.md)**.

| Path | What |
|---|---|
| `fpga/source/` | VHDL shared with ti60_ac_inout_psu: modulators (`dhb/`, `inverter/`), measurements, control, ADCs, LCD; the hVHDL libraries and `fpga_scope` are submodules |
| `fpga/psu/` | the PSU logic around the SoC: register map, ADC subsystem, gate supplies, sequencer, tests, scope, remote update; `reference_ti60_top.vhd` is the Ti60 top level the card's is made from |
| `web/` | the web pages (oscilloscope, data collection, waveform, update) |
| `linux/br2-efinix/` | Efinix's Buildroot external tree, branch 2025.02 (submodule) |
| `vunit_run.py` | the VHDL testbenches |

## Setup

```
git clone --recursive <this repository>
```

Tools: Efinity 2026.1 in `~/efinity/2026.1`, nvc and VUnit for the testbenches.

## Testbenches

From the root of the repository: `python3 vunit_run.py -p 8`.

## Licence

MIT (`LICENSE`); `web/uPlot.iife.min.js` is uPlot's, MIT (`web/LICENSE.uPlot`).
