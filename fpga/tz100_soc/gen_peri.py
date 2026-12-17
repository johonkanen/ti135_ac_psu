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
from fpga_device import DEVICE  # noqa: E402  (FPGA_DEVICE: Ti135N484 or Tz100N484)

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

# ---- stage B and PSU clocks: PLL_BL2 on the card's third 25 MHz reference (ball L2) ----
#   0 tse_emmc_fbClk 100 MHz  local feedback only (M is 1, 2 or 4: output 0 runs at 25 MHz x M)
#   2 io_tseClk      125 MHz  Ethernet MAC and RGMII transmit; the PSU logic's clock (psu_core)
#   3 psu_clk_200    200 MHz  the PSU logic's ADCs and DHB modulator (as the Ti60's ram_clk to its io_tseClk)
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
    "CLKOUT3_EN": "1", "CLKOUT3_PIN": "psu_clk_200",
}, block_type="PLL")
d.auto_calc_pll_clock(PLL, {"CLKOUT0_FREQ": "100", "CLKOUT2_FREQ": "125", "CLKOUT3_FREQ": "200"})
pll_clocks = d.calc_pll_clock(PLL)
print(PLL, pll_clocks)
assert (float(pll_clocks["CLKOUT2_FREQ"]), float(pll_clocks["CLKOUT3_FREQ"])) == (125, 200), pll_clocks

# ---- stage C clocks: PLL_BR1 from the peripheral clock (200 MHz, core reference and feedback), as Efinix's
# unified design makes its eMMC clocks ----
#   0 clk_200m        200 MHz  eMMC host base clock (and the feedback), the eMMC outputs
#   2 clk_200m_cal    200 MHz  dynamic phase: the eMMC hosts' read sampling clock, tuned at run time (to the
#                              fabric as emmc_rx_clk, through the clock multiplexer below); the host
#                              selects its tuning output one-hot, SHIFT_SEL 5'h4 = output 2
#   3 clk_200m_shift  200 MHz  dynamic phase: the eMMC clock pin. The drivers shift it through the host's phase
#                              register (output 3 is their EFX_EMMC_BASE_CLK_SHIFT_PORT, set to shift 3 in
#                              HS200), which gives the card its setup and hold on CMD and DAT. As
#                              efinix_soc_board's emmc_base_clk_shift.
EMMC_PLL = "emmc_pll"
d.create_block(EMMC_PLL, "PLL")
d.assign_resource(EMMC_PLL, "PLL_BR1", "PLL")
d.set_property(EMMC_PLL, {
    "REFCLK_SOURCE": "CORE", "CORE_CLK_PIN": "io_peripheralClk", "REFCLK_FREQ": "200.0",
    "FEEDBACK_MODE": "CORE", "FEEDBACK_CLK": "CLK0", "LOCKED_PIN": "emmc_pll_locked",
    "CLKOUT0_EN": "1", "CLKOUT0_PIN": "clk_200m",
    "CLKOUT2_EN": "1", "CLKOUT2_PIN": "clk_200m_cal", "CLKOUT2_DYNPHASE_EN": "1",
    "CLKOUT3_EN": "1", "CLKOUT3_PIN": "clk_200m_shift", "CLKOUT3_DYNPHASE_EN": "1",
    "PHASE_SHIFT_PIN": "pll_SHIFT", "PHASE_SHIFT_SEL_PIN": "pll_SHIFT_SEL", "PHASE_SHIFT_ENA_PIN": "pll_SHIFT_ENA",
}, block_type="PLL")
# Dividers from auto_calc_pll_clock: post-divided clock 2400 MHz, output dividers 12, as efinix_soc_board's design,
# whose HS200 tuning passes at phases 3..7 on the card (an attempt with dividers of 4 left the card unanswering).
d.auto_calc_pll_clock(EMMC_PLL, {"CLKOUT0_FREQ": "200", "CLKOUT2_FREQ": "200", "CLKOUT3_FREQ": "200",
                                 "CLKOUT2_DYNPHASE_EN": True, "CLKOUT3_DYNPHASE_EN": True})
d.set_property(EMMC_PLL, {"CLKOUT2_DYNPHASE_EN": "1", "CLKOUT3_DYNPHASE_EN": "1"}, block_type="PLL")
pll_clocks = d.calc_pll_clock(EMMC_PLL)
print(EMMC_PLL, pll_clocks)
assert [float(pll_clocks[f"CLKOUT{i}_FREQ"]) for i in (0, 2, 3)] == [200, 200, 200], pll_clocks

# ---- stage B: RGMII to the RTL8211FDI (1.8 V pads, bank 4B) ----
# As the Ti60 card: DDIO resync registers; transmit on io_tseClk with TXC from a DDIO pin; receive on the PHY's
# RX_CLK straight from its global clock pin (125 / 25 / 2.5 MHz at 1000 / 100 / 10 Mb/s). The PHY delays TXC
# by 2 ns, not RXC (the global clock's insertion delay is the receive delay): phy-mode "rgmii-txid", as the card's
# own bring-up found (efinix_soc_board BRINGUP.md).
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
# DDIO resync registers: outputs on clk_200m inverted, inputs on the tuned clk_200m_cal, the clock pin on
# clk_200m_shift inverted (the drivers' run-time clock shift), as the card's own bring-up (efinix_soc_board, HS200
# verified there: the tuning passes at phases 3..7). Found on the card: with the clock pin on a fixed 90 degree
# clock (Efinix's unified design) the passing phases wrapped around (6..2) and Linux tuned to the window's edge,
# data CRC errors; on clk_200m itself (no shift) the card has no hold time, CMD1 went unanswered and writes left
# the card busy. Pull-ups on the card (CMD, DAT); weak pull-ups here too.
ddio_out("emmc_clk", "GPIOB_P_20", "emmc_clk_HI", "emmc_clk_LO", "clk_200m_shift", inverted=True)


# The inputs' registers run on a receive clock from the bottom clock multiplexer's dynamic multiplexer 0:
# the tuned clk_200m_cal (its input 1: as before for Efinix's controller, and for the host of our own all but
# what comes by the strobe) or the eMMC's data strobe emmc_ds (its input 0, on the global clock pin GPIOB_P_21,
# ball B2; 47 k pull-down on the card). The select bus comes from the fabric (emmc_host_soc through
# tz100_soc_platform.v): 1 the tuned clock, 0 the strobe.
# One multiplexer for CMD and DAT: with a second (dynamic multiplexer 7, for CMD alone) the bottom multiplexer
# cannot route PLL_BL2's outputs 1 to 3 (io_tseClk, psu_clk_200): only its outputs 0 and 4 pass then.
# Neither input goes to the fabric by itself (the multiplexer has eight clocks to give): clk_200m_cal is
# emmc_rx_clk there.
d.create_input_clock_gpio("emmc_ds")
d.set_property("emmc_ds", {"IO_STANDARD": HSIO, "PULL_OPTION": "WEAK_PULLDOWN"})
d.assign_resource("emmc_ds", "GPIOB_P_21")
d.set_property("Bottom", {"DYN_MUX0_EN": "1"}, block_type="CLKMUX")
ds = [o for o in d.get_global_dynamic_mux_input_info("Bottom", "0", "0") if o[2] == "emmc_ds"]
cal = [o for o in d.get_global_dynamic_mux_input_info("Bottom", "0", "1") if o[2] == "clk_200m_cal"]
assert ds and cal, (ds, cal)
d.set_property("Bottom", {"DYN_MUX0_IN0_TO_CORE_EN": "0", "DYN_MUX0_IN1_TO_CORE_EN": "0",
                          "DYN_MUX0_IN0": ds[0][0], "DYN_MUX0_IN1": cal[0][0],
                          "DYN_MUX0_SEL_PIN": "emmc_rx_sel", "DYN_MUX0_OUT_PIN": "emmc_rx_clk"}, block_type="CLKMUX")


def emmc_io(name, pad, pins, suffix=""):
    d.create_inout_gpio(name)
    d.set_property(name, {
        "IO_STANDARD": HSIO, "PULL_OPTION": "WEAK_PULLUP",
        "IN_REG": "DDIO_RESYNC", "IN_HI_PIN": f"{pins}_IN_HI{suffix}", "IN_LO_PIN": f"{pins}_IN_LO{suffix}",
        "IN_CLK_PIN": "emmc_rx_clk",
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

# ---- the PSU logic's pins (fpga/psu/psu_core.vhd) ----
# By the card's net names, which are the power board's J11 signals (J3 pin n = J11 pin n). The function behind
# each net is the Ti60 card's (ti60f225_psu_control_card schematic, 2023-04-19: its FPGA pins through its
# translators to J11), the ball the ordered card's (check_card_pins.py traces it in efinix_soc_board's PCB).
# Outputs to J3 go through the SN74AXC8T245s (1.8 V side, A to B, enabled by j3_oe_n); the power board's 3.3 V
# inputs and the LCD / touch are on HVIO.
#            card net                    pad                        dir    psu_core port (Ti60 name)
PSU_PINS = [
    ("pwm_g1_iso",               "GPIOT_N_04",  "out"),     # grid_inu_leg1_hi
    ("pwm_g2_iso",               "GPIOT_N_22",  "out"),     # grid_inu_leg1_low
    ("pwm_g3_iso",               "GPIOT_N_02",  "out"),     # grid_inu_leg2_hi
    ("pwm_g4_iso",               "GPIOT_P_19",  "out"),     # grid_inu_leg2_low
    ("pwm_q5",                   "GPIOT_P_00",  "out"),     # output_inu_leg1_hi
    ("pwm_q6",                   "GPIOT_N_25",  "out"),     # output_inu_leg1_low
    ("pwm_q7",                   "GPIOT_P_01",  "out"),     # held low: Q7 is on the flywire (below)
    ("pwm_q8",                   "GPIOT_N_23",  "out"),     # output_inu_leg2_low
    ("dab_pwm_pri_hi_iso",       "GPIOT_P_02",  "out"),     # dab_primary_hi
    ("dab_pwm_pri_lo_iso",       "GPIOT_P_17",  "out"),     # dab_primary_low
    ("dab_pwm_hi_sec",           "GPIOT_P_20",  "out"),     # dab_secondary_hi
    ("dab_pwm_lo_sec",           "GPIOT_N_17",  "out"),     # dab_secondary_low
    ("pwm_trans1_iso",           "GPIOT_N_19",  "out"),     # gate_power_pwm(1)
    ("pwm_trans2_iso",           "GPIOT_N_37",  "out"),     # gate_power_pwm(2)
    ("pwm_trans3_iso",           "GPIOT_N_18",  "out"),     # gate_power_pwm(3)
    ("pwm_trans4",               "GPIOT_P_04",  "out"),     # gate_power_pwm(4)
    ("pwm_trans5",               "GPIOT_P_23",  "out"),     # gate_power_pwm(5)
    ("pwm_trans6",               "GPIOT_N_01",  "out"),     # gate_power_pwm(6)
    ("gpio_bypass_rly_iso",      "GPIOT_N_24",  "out"),     # unused_relay (held off)
    ("gpio_bypass_rly_isolated", "GPIOT_P_39",  "out"),     # precharge_bypass_relay (the supply sequencer's)
    ("adclk_iso",                "GPIOT_P_34",  "out"),     # sdm_clock: the grid current's modulator
    ("inu_adclk",                "GPIOT_P_25",  "out"),     # sdm_clock: the output current's
    ("adclk_dab",                "GPIOT_P_18",  "out"),     # sdm_clock: the DHB current's
    ("mdata_iso",                "GPIOR_80",    "in"),      # grid_inu_sdm_data
    ("mdata_inu",                "GPIOR_78",    "in"),      # output_inu_sdm_data
    ("mdata_dab",                "GPIOR_79",    "in"),      # dab_sdm_data
    ("cs1_iso",                  "GPIOT_N_20",  "out"),     # adc_pri_cs_n (the power board's isolated ADC)
    ("clk1_iso",                 "GPIOT_P_37",  "out"),     # adc_pri_sclk
    ("sdata1_iso",               "GPIOR_81",    "in"),      # adc_pri_sdo
    ("adasel0_iso",              "GPIOT_N_35",  "out"),     # adc_pri_mux(0)
    ("adasel1_iso",              "GPIOT_N_34",  "out"),     # adc_pri_mux(1)
    ("adasel2_iso",              "GPIOT_P_35",  "out"),     # adc_pri_mux(2)
    ("adc_cs_n",                 "GPIOB_P_04",  "out"),     # adc_cs_n (the card's ADS7056, sec)
    ("adc_sclk",                 "GPIOT_P_24",  "out"),     # adc_sclk
    ("adc_sdo",                  "GPIOT_N_39",  "in"),      # adc_sdo
    ("adbsel0",                  "GPIOT_P_22",  "out"),     # adc_mux(0) (the card's SN74LV4051A, mapped in tz100_soc_top.vhd)
    ("adbsel1",                  "GPIOT_P_21",  "out"),     # adc_mux(1)
    ("adbsel2",                  "GPIOT_N_21",  "out"),     # adc_mux(2)
    ("lcd_cs_n",                 "GPIOR_84",    "out"),     # lcd_cs
    ("lcd_reset_n",              "GPIOR_83",    "out"),     # lcd_reset
    ("lcd_dc",                   "GPIOL_32",    "out"),     # lcd_dc
    ("lcd_sck",                  "GPIOL_33",    "out"),     # lcd_sck
    ("lcd_mosi",                 "GPIOR_130",   "out"),     # lcd_mosi
    ("lcd_led",                  "GPIOL_31",    "out"),     # lcd_led
    ("t_cs_n",                   "GPIOL_34",    "out"),     # touch_cs
    ("t_clk",                    "GPIOR_131",   "out"),     # touch_clk
    ("t_din",                    "GPIOR_132",   "out"),     # touch_din
    # the baseboard's fix, carried over from the Ti60 card: Q7 (output_inu_leg2_hi) on a flywire from the face
    # panel header's T_DO pin (J5 pin 2, the user checked 2026-12-06) to the gate driver; the touch data is read
    # on the header's T_IRQ pin (J5 pin 1), where the Ti60 moved the panel's data out (ti60_ac_inout_psu's
    # gen_peri.py: GPIOR_21 and GPIOR_22 there). On this card J5 pin 1 read as the panel's pen interrupt (high,
    # low when touched), not its data: the panel's wiring to be checked (issues.md 20). The pad on J3 pin 37 is
    # held low: on the Ti60 it was left undriven, its translator holding J11 pin 37 high, and Q7 worked through
    # the flywire, so that trace does not reach the gate driver (low keeps Q7 off if it ever did).
    ("pwm_q7_flywire",           "GPIOL_26",    "out"),     # output_inu_leg2_hi (the card's t_do net, J5 pin 2)
    ("t_irq",                    "GPIOR_129",   "in"),      # touch_dout (J5 pin 1)
]
for name, pad, direction in PSU_PINS:
    standard = HVIO if pad.startswith(("GPIOL", "GPIOR")) else HSIO
    if direction == "out":
        output(name, pad, standard)
    else:
        input_(name, pad, standard)

# ---- internal reconfiguration (remote update, fpga/psu/remote_update): the FPGA reloads itself from image
# CBSEL of the flash (golden at 0, application at 0x800000, make_images.py). Its clock at most 100 MHz: the
# high precision oscillator at 10 MHz (its ENA held high by the top level). On a failed image the FPGA retries, then
# loads the golden image with cfg_ERROR set: the Ti135 tries 6 times, up to 41 s (AN 010 v2.5; the retry count the
# Interface Designer keeps applies to the Ti165, Ti240 and Ti375 only). If the golden image then fails too, the FPGA
# stops until CRESET or a power cycle (AN 010's flow chart): issues.md 12.
d.create_block("osc", block_type="OSC")
d.assign_resource("osc", "OSC_0", block_type="OSC")
d.set_property("osc", {"FREQ": "10", "CLKOUT_PIN": "cfg_clk", "ENA_PIN": "osc_ena"}, block_type="OSC")
for key, value in [("RECONFIG_EN", "1"), ("CLK_PIN", "cfg_clk"), ("CBSEL_PIN", "cfg_CBSEL"),
                   ("ENA_PIN", "cfg_ENA"), ("CONFIG_PIN", "cfg_CONFIG"), ("ERROR_PIN", "cfg_ERROR")]:
    d.set_device_property("cfg", key, value, "RU")

d.save()
print("wrote", os.path.join(HERE, PROJECT + ".peri.xml"))
