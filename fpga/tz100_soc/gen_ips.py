#!/usr/bin/env python3
"""Generates the IPs of the Tz100 card's SoC design with the Efinity IP Manager API (needs java on PATH;
build.sh sets it up). ip_settings.py holds Efinix's unified hardware design's parameters for each IP; the changes
for this card are the overrides below.

    build.sh ips [name ...]

The hard SoC's generator also edits tz100_soc.peri.xml: with the *_RES_ASSIGN parameters set it adds the PLLs
it needs, the DDR block, the SoC block and the JTAG, so it runs after gen_peri.py (build.sh peri does both).
"""
import os
import sys
from pathlib import Path

sys.path.append(os.environ["EFXIPM_HOME"] + "/bin")
from ipm_api_service.design import IPMDesignAPI  # noqa: E402

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here))
from ip_settings import ip_settings  # noqa: E402

from fpga_device import DEVICE, FAMILY, SOC_FAMILY  # noqa: E402  (FPGA_DEVICE)

# Clock plan (PLAN.md). PLL_BL0 and PLL_BL1 have the card's 25 MHz reference on PLLIN0 (balls N7, R3; PLL_BL2's
# is L2 and stays for Ethernet / eMMC). The generator puts the CPU system clock, the CPU memory clock and the DDR
# clock on one PLL (PLL_BL0, VCO 2400 MHz: 800 / 200 / 800; the memory clock is 200 MHz at most on this device), the peripheral and AXI master clocks on the other.
# The Ti135 (Titanium) would also take LPDDR4x; the card has LPDDR4.
overrides = {
    "hard_soc": {
        "FAMILY_TYPE": f'"{SOC_FAMILY}"',
        "PACKAGE_TYPE": '"484"',
        # the card's LPDDR4: SK hynix H9HCNNN8KUMLHR, 1 GB, x32 over both channels, one rank, 4 Gbit a channel
        # (efinix_soc_board/efinity/pinplan/pinplan.py)
        "DDR_MEMORY_TYPE": '"LPDDR4"',
        "DDR_MEMORY_DENSITY": '"4G"',
        "DDR_DATA_WIDTH": "32",
        "DDR_PHYSICAL_RANK": "1",
        "DDR_PIN_NAME": '"ddr_inst1"',
        # the DDR PLL clock: the data rate is four times it. 800 = 3200 Mbps (the Ti135N484C4 allows 3300, which the
        # sys PLL's 2400 MHz VCO cannot divide to; efinix_soc_board tested 3300). At 400 the stream's copy out of the
        # capture ring held it to 86 MB/s, at 800 it reaches 106. Topaz: 600 at most. DDR_FREQ=... ./build.sh peri
        # for margin tests (200 did not run: U-Boot crashed in a TFTP download).
        "DDR_FREQ": os.environ.get("DDR_FREQ", "800" if SOC_FAMILY == "TITANIUM" else "600"),
        "SYS_FREQ": "800",
        "SYS_FREQ_HIDDEN": "800",
        "MEM_FREQ": "200",
        "PERI_FREQ": "200",
        "AXIM_FREQ": "200",
        "PLL_SOC_SYS_RESOURCE": '"PLL_BL0"',
        "PLL_SOC_SYS_EXT_CLK_SRC": "0",
        "PLL_SOC_SYS_CLK_REF_FREQ": '"25"',
        "PLL_SOC_SYS_CLK_REF_FREQ_HIDDEN": '"25"',
        "PLL_SOC_SYS_CLKOUT0_FREQ": '"100"',
        "PLL_SOC_MEM_RESOURCE": '"PLL_BL1"',
        "PLL_SOC_MEM_EXT_CLK_SRC": "0",
        "PLL_SOC_MEM_CLK_REF_FREQ": '"25"',
        "PLL_SOC_MEM_CLKOUT0_FREQ": '"100"',
        # the generator makes the PLLs, the DDR and SoC blocks; the peripherals' pins are gen_peri.py's
        "PLL_RES_ASSIGN": "1'b1",
        "PLL_RES_ASSIGN_2": "1'b1",
        "DDR_RES_ASSIGN": "1'b1",
        "PERI_RES_ASSIGN": "1'b0",
        "PERI_PIN_ASSIGN": "1'b0",
        # no custom instructions
        "INTF_CI_0": "1'b0", "INTF_CI_1": "1'b0", "INTF_CI_2": "1'b0", "INTF_CI_3": "1'b0",
        # peripherals in the soft logic block: UART0 (console), SPI0 (configuration flash), GPIO0 (LEDs),
        # the watchdog, APB slave 0 (the PSU's register bus, later). The unified design's I2C, SPI1 and the
        # other APB slaves are not on this card.
        "PERI_UART_0": "1'b1", "PERI_UART_1": "1'b0", "PERI_UART_2": "1'b0",
        "PERI_SPI_0": "1'b1", "PERI_SPI_1": "1'b0", "PERI_SPI_2": "1'b0",
        "PERI_I2C_0": "1'b0", "PERI_I2C_1": "1'b0", "PERI_I2C_2": "1'b0",
        "PERI_GPIO_0": "1'b1", "PERI_GPIO_0_WIDTH": "4", "PERI_GPIO_1": "1'b0",
        "PERI_WDT_0": "1'b1",
        # APB slave 2 (0xe8300000): the Ethernet DMA's registers, where the unified design has it
        "PERI_APB_0": "1'b1", "PERI_APB_0_SIZE": "65536",
        "PERI_APB_1": "1'b0", "PERI_APB_2": "1'b1", "PERI_APB_2_SIZE": "4096", "PERI_APB_3": "1'b0",
        "PERI_APB_4": "1'b0",
        # the legacy 24-bit SLB map (UART0 0xe8010000, SPI0 0xe8030000, ... as soc.h, the device tree, OpenSBI and
        # U-Boot have them); 2026.2's migration of the settings turns on the HP32 map, which moves them (UART0
        # 0xe8400000) and, on the card, hung the boot loader's first store to DDR at 0x02000000
        "HP32_MODEL": "0",
        # a custom board (2026.2 takes the board as a number: 16 = custom, named by SW_BOARD_CUSTOM)
        "SW_BOARD": "16", "SW_BOARD_CUSTOM": '"tz100_card"',
    },
}

# the Ethernet MAC: RGMII receive on the DDIO resync inputs clocked by the PHY's RX_CLK, which pair the rising
# edge nibble with the falling edge one of the same clock (the IP's "rising edge" option, as the Ti60 card);
# transmit with TXC from a DDIO pin on io_tseClk, the PHY delaying the clock (phy-mode "rgmii-txid")
overrides["gTSE"] = {
    "RGMII_RXC_EDGE": "1'b0",
    "RGMII_TXC_DLY": "1'b0",
}

# the scope's DMA (fpga/psu: scope_subsystem's records into the capture ring in DDR, daemon/src/capture.rs): one
# The scope's DMA: a stream input channel, 64 bit records in the PSU logic's clock, into the capture ring. In linked
# list mode (a circle of descriptors, psud's capture.rs) since the ring is longer than the 64 MB one transfer moves.
# Channel 1, memory to stream and never started, is there for the wrapper only: without a channel that reads data
# from memory Efinix's wrapper leaves the memory's read channel out, and the descriptors could not be fetched.
overrides["dma_scope"] = {
    "CH0_SGMode": "1'b1",
    "CH0_SR": "1'b1",
    "CH0_Width": "64",
    "CH0_Input": "1'b1",
    "CH0_Output": "1'b0",
    "CH0_AsyncMode": "1'b1",
    "CH0_BurstSize": "256",
    "CH0_BufferSize": "2048",
    "CH1_Enable": "1'b1",
    "CH1_Input": "1'b0",
    "CH1_Output": "1'b1",
    "CH1_SGMode": "1'b0",
    "CH1_SR": "1'b0",
    "CH1_Width": "8",
    "CH1_AsyncMode": "1'b0",
    "CH1_BurstSize": "256",
    "CH1_BufferSize": "512",     # at least two bursts, or the generator fails
}

# name in the design -> its parameters in ip_settings.py. The Efinix sources (fpga/efinix_ess) instantiate the
# IPs by these names: tseCore.v gTSE and gTSE_1to2_switch, tz100_soc_platform.v gDMA and gAXIS_1to8_switch.
ips = {
    "hard_soc": "EfxSapphireHpSoc_slb",
    "gTSE": "gTSE",
    "gTSE_1to2_switch": "gTSE_1to2_switch",
    "gDMA": "gDMA",
    "gAXIS_1to8_switch": "gAXIS_1to8_switch",
    "dma_scope": "gDMA",
}

only = sys.argv[1:]
design = IPMDesignAPI(DEVICE, FAMILY, str(here), is_verbose=False)
for name, config in ips.items():
    if only and name not in only:
        continue
    settings = ip_settings[config]
    conf = dict(settings["conf"], **overrides.get(name, {}))
    print(f"{name}: {settings['library']}/{settings['name']} (settings from {settings['version']})")
    design.create_ip(name, settings["vendor"], settings["library"], settings["name"])
    design.config_ip(name, conf)
    ok, results, params = design.validate_ip(name)
    if not ok:
        errors = results.error_tuple_msg[1] if hasattr(results, "error_tuple_msg") else results
        sys.exit(f"{name}: validation failed: {errors}")
    # the generator's failures are not reported (only in ipm/log/efxIP.log): the IP's file must be new
    generated = here / "ip" / name / f"{name}.v"
    before = generated.stat().st_mtime_ns if generated.exists() else 0
    design.generate_ip(name)
    if not generated.exists() or generated.stat().st_mtime_ns == before:
        sys.exit(f"{name}: not generated; see {os.environ['EFXIPM_HOME']}/log/efxIP.log")
    if name == "hard_soc":
        # the generator reports success even when its design check fails and it leaves the interface project
        # as it was (ipm/log/efxIP.log has the reason): check that its blocks are there
        peri = (here / "tz100_soc.peri.xml").read_text()
        missing = [b for b in ('name="ddr_inst1"', 'name="qcrv32_inst1"', 'name="soc_pll_sys_clk"') if b not in peri]
        if missing:
            sys.exit(f"hard_soc: the generator did not add {missing} to tz100_soc.peri.xml; "
                     f"see {os.environ['EFXIPM_HOME']}/log/efxIP.log (BUILDER_INVOKE_HARD_IP)")
