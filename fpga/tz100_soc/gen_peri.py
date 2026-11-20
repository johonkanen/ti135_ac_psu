#!/usr/bin/env python3
"""Interface Designer project of the Tz100 card's SoC design: the pins the fabric uses.

    build.sh peri      (gen_peri.py, then gen_ips.py hard_soc, then fix_peri.py)

The ball of every signal is the card's pin plan (efinix_soc_board/efinity/pinplan/pinplan.py, checked for
Tz100N484 on 2026-11-20). This script makes the GPIO blocks; the hard SoC's IP generator (gen_ips.py) then adds
its PLLs (PLL_BL0, PLL_BL1 on the card's 25 MHz references), the DDR block, the SoC block and its JTAG, and
fix_peri.py sets what the generator does not (the DDR's pin swizzle and drive strength).

Bring-up stages (PLAN.md): A, UART, the configuration flash on SPI0, the two LEDs, the J3 translators' output
enable held off; B, Ethernet (RGMII, MDIO, PHY reset), clocked by PLL_BL2; C, eMMC, clocked by PLL_BR1.
"""
import os
import sys

sys.path.append(os.environ["EFXPT_HOME"] + "/bin")
from api_service.design import DesignAPI  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = "tz100_soc"
DEVICE = "Tz100N484"

d = DesignAPI(False)
d.create(PROJECT, DEVICE, HERE, overwrite=True)

HVIO = "3.3 V LVCMOS"   # banks BL3, BR0, BR1, TR1 on the card
HSIO = "1.8 V LVCMOS"   # banks 2A..2C, 4A, 4B


def output(name, pad, standard, out_pin=None, clock=None):
    d.create_output_gpio(name)
    props = {"IO_STANDARD": standard, "OUT_PIN": out_pin or name}
    if clock:
        props.update({"OUT_REG": "REG", "OUT_CLK_PIN": clock})
    d.set_property(name, props)
    d.assign_resource(name, pad)


def input_(name, pad, standard, pull=None):
    d.create_input_gpio(name)
    props = {"IO_STANDARD": standard, "IN_PIN": name}
    if pull:
        props["PULL_OPTION"] = pull
    d.set_property(name, props)
    d.assign_resource(name, pad)


# console: the SoC's UART0 on the card's FPGA UART (J2 side, HVIO)
output("system_uart_0_io_txd", "GPIOL_28", HVIO)
input_("system_uart_0_io_rxd", "GPIOR_128", HVIO, pull="WEAK_PULLUP")

# status LEDs, active low (LED and 1 k from 3V3, the pin sinks)
output("led0_n", "GPIOR_82", HVIO)
output("led1_n", "GPIOR_127", HVIO)

# OE of the four SN74AXC8T245 to J3 (power stage gate drives): high = outputs off. 10 k pull-up to 1V8 on the
# card keeps them off until configured; this design drives it high too.
output("j3_oe_n", "GPIOB_P_09", HSIO)

# configuration flash (IS25WP128, SPI active x4 for the bitstream) on the configuration pins, user I/O after
# configuration: the SoC's SPI0, registered on its peripheral clock as in Efinix's unified hardware design.
# WP# (io2) and HOLD# (io3) have 10 k pull-ups on the card.
PERI_CLK = "io_peripheralClk"
output("system_spi_0_io_sclk_write", "GPIOB_P_26", HSIO, clock=PERI_CLK)
output("system_spi_0_io_ss", "GPIOB_N_25", HSIO, out_pin="system_spi_0_io_ss[0]", clock=PERI_CLK)
for i, pad in enumerate(["GPIOB_N_27", "GPIOB_P_27", "GPIOB_N_26", "GPIOB_P_25"]):
    name = f"system_spi_0_io_data_{i}"
    d.create_inout_gpio(name)
    d.set_property(name, {
        "IO_STANDARD": HSIO,
        "IN_PIN": f"{name}_read", "OUT_PIN": f"{name}_write", "OE_PIN": f"{name}_writeEnable",
        "IN_REG": "REG", "OUT_REG": "REG", "OE_REG": "REG",
        "IN_CLK_PIN": PERI_CLK, "OUT_CLK_PIN": PERI_CLK,
    })
    d.assign_resource(name, pad)

# ---- stage B clock: PLL_BL2 on the card's third 25 MHz reference (ball L2) ----
#   0 tse_emmc_fbClk 100 MHz  local feedback only (M is 1, 2 or 4: output 0 runs at 25 MHz x M)
#   2 io_tseClk      125 MHz  Ethernet MAC and RGMII transmit
# Output 1 stays unused: it shares its slot in the bottom clock mux (GCLKMUX_B) with the global clock pin CLK1,
# which is rgmii_rxc on the card (ball of GPIOB_P_14_CLK1_P).
PLL = "tse_emmc_pll"
d.create_block(PLL, "PLL")
d.gen_pll_ref_clock(PLL, pll_res="PLL_BL2", refclk_src="EXTERNAL", refclk_name="tse_emmc_pll_ext_clk",
                    ext_refclk_no="0")
d.set_property(PLL, {
    "REFCLK_FREQ": "25.0", "LOCKED_PIN": "pll_tse_locked", "FEEDBACK_MODE": "LOCAL", "FEEDBACK_CLK": "CLK0",
    "CLKOUT0_EN": "1", "CLKOUT0_PIN": "tse_emmc_fbClk",
    "CLKOUT1_EN": "0",
    "CLKOUT2_EN": "1", "CLKOUT2_PIN": "io_tseClk",
}, block_type="PLL")
d.auto_calc_pll_clock(PLL, {"CLKOUT0_FREQ": "100", "CLKOUT2_FREQ": "125"})
pll_clocks = d.calc_pll_clock(PLL)
print(PLL, pll_clocks)
assert float(pll_clocks["CLKOUT2_FREQ"]) == 125, pll_clocks

# ---- stage C clocks: PLL_BR1 from the peripheral clock (200 MHz, core reference and feedback), as Efinix's
# unified design makes its eMMC clocks ----
#   0 clk_200m      200 MHz  eMMC host base clock (and the feedback)
#   1 clk90_200m    200 MHz  90 degrees: the eMMC clock pin
#   2 clk_200m_cal  200 MHz  dynamic phase: the eMMC host's read sampling clock, tuned at run time; the host
#                            selects its tuning output one-hot, SHIFT_SEL 5'h4 = output 2
EMMC_PLL = "emmc_pll"
d.create_block(EMMC_PLL, "PLL")
d.assign_resource(EMMC_PLL, "PLL_BR1", "PLL")
d.set_property(EMMC_PLL, {
    "REFCLK_SOURCE": "CORE", "CORE_CLK_PIN": "io_peripheralClk", "REFCLK_FREQ": "200.0",
    "FEEDBACK_MODE": "CORE", "FEEDBACK_CLK": "CLK0", "LOCKED_PIN": "emmc_pll_locked",
    "CLKOUT0_EN": "1", "CLKOUT0_PIN": "clk_200m",
    "CLKOUT1_EN": "1", "CLKOUT1_PIN": "clk90_200m",
    "CLKOUT2_EN": "1", "CLKOUT2_PIN": "clk_200m_cal", "CLKOUT2_DYNPHASE_EN": "1",
    "PHASE_SHIFT_PIN": "pll_SHIFT", "PHASE_SHIFT_SEL_PIN": "pll_SHIFT_SEL", "PHASE_SHIFT_ENA_PIN": "pll_SHIFT_ENA",
}, block_type="PLL")
d.auto_calc_pll_clock(EMMC_PLL, {"CLKOUT0_FREQ": "200", "CLKOUT1_FREQ": "200", "CLKOUT1_PHASE": "90",
                                 "CLKOUT2_FREQ": "200"})
d.set_property(EMMC_PLL, {"CLKOUT2_DYNPHASE_EN": "1"}, block_type="PLL")
pll_clocks = d.calc_pll_clock(EMMC_PLL)
print(EMMC_PLL, pll_clocks)
assert [float(pll_clocks[f"CLKOUT{i}_FREQ"]) for i in range(3)] == [200, 200, 200], pll_clocks

# ---- stage B: RGMII to the RTL8211FDI (1.8 V pads, bank 4B) ----
# As the Ti60 card: DDIO resync registers; transmit on io_tseClk with TXC from a DDIO pin; receive on the PHY's
# RX_CLK straight from its global clock pin (125 / 25 / 2.5 MHz at 1000 / 100 / 10 Mb/s). The PHY adds both
# 2 ns delays (Linux: phy-mode "rgmii-id").
d.create_input_clock_gpio("rgmii_rxc")
d.set_property("rgmii_rxc", {"IO_STANDARD": HSIO})
d.assign_resource("rgmii_rxc", "GPIOB_P_14")


def ddio_in(name, pad, hi, lo, clock):
    d.create_input_gpio(name)
    d.set_property(name, {"IO_STANDARD": HSIO, "IN_REG": "DDIO_RESYNC", "IN_HI_PIN": hi, "IN_LO_PIN": lo,
                          "IN_CLK_PIN": clock})
    d.assign_resource(name, pad)


def ddio_out(name, pad, hi, lo, clock, inverted=False):
    d.create_output_gpio(name)
    props = {"IO_STANDARD": HSIO, "OUT_REG": "DDIO_RESYNC", "OUT_HI_PIN": hi, "OUT_LO_PIN": lo,
             "OUT_CLK_PIN": clock}
    if inverted:
        props["IS_OUTCLK_INVERTED"] = "1"
    d.set_property(name, props)
    d.assign_resource(name, pad)


for i, pad in enumerate(["GPIOB_P_12", "GPIOB_N_14", "GPIOB_N_11", "GPIOB_P_11"]):
    ddio_in(f"rgmii_rxd{i}", pad, f"rgmii_rxd_HI[{i}]", f"rgmii_rxd_LO[{i}]", "rgmii_rxc")
ddio_in("rgmii_rx_ctl", "GPIOB_N_12", "rgmii_rx_ctl_HI", "rgmii_rx_ctl_LO", "rgmii_rxc")
for i, pad in enumerate(["GPIOB_N_04", "GPIOB_N_05", "GPIOB_N_07", "GPIOB_P_05"]):
    ddio_out(f"rgmii_txd{i}", pad, f"rgmii_txd_HI[{i}]", f"rgmii_txd_LO[{i}]", "io_tseClk")
ddio_out("rgmii_tx_ctl", "GPIOB_N_03", "rgmii_tx_ctl_HI", "rgmii_tx_ctl_LO", "io_tseClk")
ddio_out("rgmii_txc", "GPIOB_N_00", "rgmii_txc_HI", "rgmii_txc_LO", "io_tseClk")

output("phy_mdc", "GPIOB_N_06", HSIO, clock="io_tseClk")
d.create_inout_gpio("phy_mdio")
d.set_property("phy_mdio", {"IO_STANDARD": HSIO, "IN_PIN": "phy_mdi", "OUT_PIN": "phy_mdo", "OE_PIN": "phy_mdo_en",
                            "IN_REG": "REG", "OUT_REG": "REG", "OE_REG": "REG",
                            "IN_CLK_PIN": "io_tseClk", "OUT_CLK_PIN": "io_tseClk"})
d.assign_resource("phy_mdio", "GPIOB_N_08")
# PHY reset, active low; the card holds the PHY in reset (pull-down / RC) until the FPGA drives it high
output("eth_rst_n", "GPIOB_P_08", HSIO)
input_("eth_int_n", "GPIOB_N_09", HSIO)

# ---- stage C: eMMC (KIOXIA THGAMVG7T13BAIL, 1.8 V, bank 4A), HS200 x8 as Efinix's unified design ----
# DDIO resync registers: outputs on clk_200m inverted, inputs on the tuned clk_200m_cal, the clock pin from
# clk90_200m inverted. Pull-ups on the card (CMD, DAT); weak pull-ups here too, as the unified design.
ddio_out("emmc_clk", "GPIOB_P_20", "emmc_clk_HI", "emmc_clk_LO", "clk90_200m", inverted=True)


def emmc_io(name, pad, pins, suffix=""):
    d.create_inout_gpio(name)
    d.set_property(name, {
        "IO_STANDARD": HSIO, "PULL_OPTION": "WEAK_PULLUP",
        "IN_REG": "DDIO_RESYNC", "IN_HI_PIN": f"{pins}_IN_HI{suffix}", "IN_LO_PIN": f"{pins}_IN_LO{suffix}",
        "IN_CLK_PIN": "clk_200m_cal",
        "OUT_REG": "DDIO_RESYNC", "OUT_HI_PIN": f"{pins}_OUT_HI{suffix}", "OUT_LO_PIN": f"{pins}_OUT_LO{suffix}",
        "OE_REG": "REG", "OE_PIN": f"{pins}_OE{suffix}",
        "OUT_CLK_PIN": "clk_200m", "IS_OUTCLK_INVERTED": "1",
    })
    d.assign_resource(name, pad)


emmc_io("emmc_cmd", "GPIOB_N_18", "emmc_cmd")
for i, pad in enumerate(["GPIOB_N_22", "GPIOB_N_24", "GPIOB_P_24", "GPIOB_P_22",
                         "GPIOB_P_23", "GPIOB_N_23", "GPIOB_N_21", "GPIOB_P_18"]):
    emmc_io(f"emmc_dat{i}", pad, "emmc_dat", suffix=f"[{i}]")
output("emmc_rstn", "GPIOB_P_28", HSIO)

d.save()
print("wrote", os.path.join(HERE, PROJECT + ".peri.xml"))
