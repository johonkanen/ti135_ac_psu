#!/usr/bin/env python3
"""Interface Designer project of the Tz100 card's SoC design: the pins the fabric uses.

    build.sh peri      (gen_peri.py, then gen_ips.py hard_soc, then fix_peri.py)

The ball of every signal is the card's pin plan (efinix_soc_board/efinity/pinplan/pinplan.py, checked for
Tz100N484 on 2026-11-20). This script makes the GPIO blocks; the hard SoC's IP generator (gen_ips.py) then adds
its PLLs (PLL_BL0, PLL_BL1 on the card's 25 MHz references), the DDR block, the SoC block and its JTAG, and
fix_peri.py sets what the generator does not (the DDR's pin swizzle and drive strength).

Stage A of the bring-up (PLAN.md): UART, the configuration flash on SPI0, the two LEDs, and the J3 translators'
output enable held off. Ethernet (stage B) and eMMC (stage C) are added here when they come.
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

d.save()
print("wrote", os.path.join(HERE, PROJECT + ".peri.xml"))
