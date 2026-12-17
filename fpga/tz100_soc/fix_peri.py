#!/usr/bin/env python3
"""Finishes tz100_soc.peri.xml after the hard SoC's IP generator has added its blocks: the DDR block's settings
for the card, then the design check and the generated constraints and port template (outflow/).

    build.sh peri      (gen_peri.py, gen_ips.py hard_soc, fix_peri.py)

DDR settings from the card's pin plan (efinix_soc_board/efinity/pinplan/pinplan.py, LPDDR4_SWIZZLE.md):
- the package pin swizzle as wired on the card (lpddr4_swizzle.json, copied from efinix_soc_board): position k of
  PIN_SWIZZLE_DQMn is FPGA ball DDR_DQ[8n+k] (position 8 = DDR_DM[n]); its value is the DRAM-side signal wired
  there, in x32 numbering (channel A bytes 0/1 = DQ[0:15], channel B bytes 0/1 = DQ[16:31]);
- FPGA DQ/DQS drive 40 ohm (Efinity default 34.3): the routed board's IBIS run used 40 ohm;
- the controller clock (CTRL_CLK) on the SoC's memory clock io_memoryClk (checked: see the DDR properties).
"""
import json
import os
import sys

sys.path.append(os.environ["EFXPT_HOME"] + "/bin")
from api_service.design import DesignAPI  # noqa: E402
import api_service.excp.design_excp as DesignException  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = "tz100_soc"
DDR = "ddr_inst1"

d = DesignAPI(False)
d.load(os.path.join(HERE, PROJECT + ".peri.xml"))

with open(os.path.join(HERE, "lpddr4_swizzle.json")) as f:
    swz = json.load(f)
props = {"PIN_SWIZZLE_EN": "1", "PIN_SWIZZLE_CA": ",".join(f"CA[{c}]" for c in swz["ca"]),
         "DQ_PD_DRV_STRENGTH": "40", "DQ_PU_DRV_STRENGTH": "40",
         # the controller clock is the SoC's memory clock (as efinix_soc_board's build_soc.py and Efinix's
         # Ti375C529 devkit design). The 2026.2 generator does so with HP32_MODEL 0; with the HP32 map it put the
         # 100 MHz PLL feedback clock io_sysFbClk here. Set and read back to keep it so.
         "CTRL_CLK_PIN": "io_memoryClk"}
for n in range(4):
    props[f"PIN_SWIZZLE_DQM{n}"] = ",".join([f"DQ[{8 * n + b}]" for b in swz["dq"][str(n)]] + [f"DM[{n}]"])
d.set_property(DDR, props, block_type="DDR")
readback = d.get_property(DDR, list(props), block_type="DDR")
for k, v in props.items():
    if k != "PIN_SWIZZLE_EN" and readback.get(k) != v:
        sys.exit(f"DDR readback mismatch for {k}: wrote {v}, read {readback.get(k)}")

# the on-chip boot loader (bootloader/build.sh, OpenSBI and U-Boot from the flash) instead of Efinix's default
BOOTLOADER = "bootloader/build/bootloader.hex"
if os.path.exists(os.path.join(HERE, BOOTLOADER)):
    d.set_property("qcrv32_inst1", {"OCR_FILE_PATH": BOOTLOADER}, block_type="SOC")
    print("boot loader:", BOOTLOADER)
else:
    print("WARNING: no", BOOTLOADER, "- the bitstream gets Efinix's default boot loader (bootloader/build.sh)")

try:
    ok = d.check_design()
except DesignException.PTDsgCheckException as excp:
    ok = False
    print("design check exception:", excp.get_msg())
for issue in d.get_design_check_issue():
    print("  ", issue)
d.save()
if not ok:
    sys.exit("design check FAILED")
print("design check passed")
d.generate(enable_bitstream=False)   # outflow/: constraints, port template, reports

# tz100_soc.sdc: the generated constraints (clocks of the PLL outputs, I/O delays of the registered pins), the
# JTAG clock, and the clock domains, which meet only through the SoC's own clock crossings (as Efinix's
# unified hardware design constrains them)
sdc = open(os.path.join(HERE, "outflow", PROJECT + ".pt.sdc")).read()
sdc = sdc.replace("# create_clock -period <USER_PERIOD> -name jtagCtrl_tck",
                  "create_clock -period 100.000 -name jtagCtrl_tck")
# the PHY's receive clock, 125 MHz at 1000 Mb/s
sdc = sdc.replace("create_clock -period <USER_PERIOD> -name rgmii_rxc", "create_clock -period 8.000 -name rgmii_rxc")
# the eMMC inputs' receive clock, which the clock multiplexer makes of clk_200m_cal or of the eMMC's data strobe
# (HS400: 200 MHz too)
template = "# create_clock -period <USER_PERIOD> -name emmc_rx_clk"
assert template in sdc, "no template for the clock multiplexer's output"
sdc = sdc.replace(template, "create_clock -period 5.000 -name emmc_rx_clk")
sdc = sdc.replace("create_clock -period <USER_PERIOD> -name emmc_ds", "create_clock -period 5.000 -name emmc_ds")
assert "<USER_PERIOD>" not in "\n".join(l for l in sdc.split("\n") if not l.startswith("#")), "clock without period"
sdc += ("\n# fix_peri.py: clock domains, as Efinix's unified hardware design groups them\n"
        "set_clock_groups -exclusive -group {io_systemClk} -group {io_memoryClk} -group {io_peripheralClk}"
        " -group {io_ddrMasters_0_clk} -group {jtagCtrl_tck} -group {io_tseClk} -group {rgmii_rxc}"
        " -group {tse_emmc_fbClk} -group {psu_clk_200}\n"
        "set_clock_groups -asynchronous -group {clk_200m clk_200m_shift}"
        " -group {emmc_rx_clk}\n"
        "set_clock_groups -asynchronous"
        " -group {clk_200m clk_200m_shift emmc_rx_clk}"
        " -group {io_peripheralClk} -group {io_ddrMasters_0_clk}\n")
open(os.path.join(HERE, PROJECT + ".sdc"), "w").write(sdc)
print("wrote", PROJECT + ".sdc")
