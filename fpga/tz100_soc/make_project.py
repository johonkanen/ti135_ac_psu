#!/usr/bin/env python3
"""Writes tz100_soc.xml, the Efinity project of the Tz100 card's SoC design: device, sources, IPs, the
interface and constraint files, and the tool settings (bitstream for the card's SPI flash, active x4).

    build.sh project     (build.sh peri and build.sh compile run it too)
"""
import os

HERE = os.path.dirname(os.path.abspath(__file__))
NAME = "tz100_soc"
DEVICE, FAMILY, TIMING_MODEL = "Tz100N484", "Topaz", "C3"
TOP = "tz100_soc_top"

# sources, relative to this directory: the top level, then Efinix's Ethernet, eMMC and common modules from the
# unified hardware design (fpga/efinix_ess, by its own file lists: Efinix's licence, not copied here)
SOURCES = [
    "tz100_soc_top.v",
]
FILE_LISTS = [
    "../efinix_ess/source/submodules/eth.f",
    "../efinix_ess/source/submodules/emmc.f",
    "../efinix_ess/source/submodules/common.f",
]

# IP instance -> its generated top file (ip/<instance>/)
IPS = {
    "hard_soc": "hard_soc.v",
    "gTSE": "gTSE.sv",
    "gTSE_1to2_switch": "gTSE_1to2_switch.v",
    "gDMA": "gDMA.v",
    "gAXIS_1to8_switch": "gAXIS_1to8_switch.v",
}


def design_files():
    lines = [f'        <efx:design_file name="{f}" version="default" library="default" />'
             for f in SOURCES if os.path.exists(os.path.join(HERE, f))]
    lines += [f'        <efx:design_file name="{f}" version="na" library="default" />' for f in FILE_LISTS]
    return "\n".join(lines)


def ip_files():
    return "\n".join(
        f'        <efx:ip instance_name="{i}" path="ip/{i}/settings.json" ooc="false">\n'
        f'            <efx:ip_src_file name="{f}" />\n'
        f'        </efx:ip>'
        for i, f in IPS.items() if os.path.exists(os.path.join(HERE, "ip", i, "settings.json")))


xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<efx:project name="{NAME}" description="Tz100 card: hard RISC-V SoC for Linux" sw_version="2026.1.132.5.14" xmlns:efx="http://www.efinixinc.com/enf_proj" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://www.efinixinc.com/enf_proj enf_proj.xsd">
    <efx:device_info>
        <efx:family name="{FAMILY}" />
        <efx:device name="{DEVICE}" />
        <efx:timing_model name="{TIMING_MODEL}" />
    </efx:device_info>
    <efx:design_info def_veri_version="verilog_2k" def_vhdl_version="vhdl_2008">
        <efx:top_module name="{TOP}" />
{design_files()}
        <efx:top_vhdl_arch name="" />
    </efx:design_info>
    <efx:interface_info>
        <efx:default_peri_file name="{NAME}.peri.xml" />
        <efx:peri_file name="{NAME}.peri.xml" />
    </efx:interface_info>
    <efx:constraint_info>
        <efx:sdc_file name="{NAME}.sdc" />
        <efx:inter_file name="" />
    </efx:constraint_info>
    <efx:sim_info />
    <efx:misc_info />
    <efx:ooc_info />
    <efx:ip_info>
{ip_files()}
    </efx:ip_info>
    <efx:synthesis tool_name="efx_map">
        <efx:param name="work_dir" value="work_syn" value_type="e_string" />
        <efx:param name="write_efx_verilog" value="on" value_type="e_bool" />
        <efx:param name="mode" value="speed" value_type="e_option" />
        <efx:param name="hdl-compile-unit" value="1" value_type="e_option" />
        <efx:param name="max_threads" value="-1" value_type="e_integer" />
    </efx:synthesis>
    <efx:place_and_route tool_name="efx_pnr">
        <efx:param name="work_dir" value="work_pnr" value_type="e_string" />
        <efx:param name="verbose" value="off" value_type="e_bool" />
        <efx:param name="optimization_level" value="TIMING_2" value_type="e_option" />
        <efx:param name="seed" value="1" value_type="e_integer" />
        <efx:param name="max_threads" value="-1" value_type="e_integer" />
        <efx:param name="print_critical_path" value="10" value_type="e_integer" />
    </efx:place_and_route>
    <efx:bitstream_generation tool_name="efx_pgm">
        <efx:param name="mode" value="active" value_type="e_option" />
        <efx:param name="width" value="4" value_type="e_option" />
        <efx:param name="enable_roms" value="smart" value_type="e_option" />
        <efx:param name="spi_low_power_mode" value="on" value_type="e_bool" />
        <efx:param name="io_weak_pullup" value="on" value_type="e_bool" />
        <efx:param name="oscillator_clock_divider" value="DIV8" value_type="e_option" />
        <efx:param name="bitstream_compression" value="on" value_type="e_bool" />
    </efx:bitstream_generation>
    <efx:debugger>
        <efx:param name="work_dir" value="work_dbg" value_type="e_string" />
        <efx:param name="auto_instantiation" value="off" value_type="e_bool" />
        <efx:param name="profile" value="NONE" value_type="e_string" />
    </efx:debugger>
</efx:project>
"""
open(os.path.join(HERE, NAME + ".xml"), "w").write(xml)
print("wrote", NAME + ".xml")
