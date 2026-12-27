#!/usr/bin/env python3
"""Writes tz100_soc.xml, the Efinity project of the Tz100 card's SoC design: device, sources, IPs, the
interface and constraint files, and the tool settings (bitstream for the card's SPI flash, active x4).

    make_project.py [golden|application]

Without a role: tz100_soc.xml, the project the IP generator and Interface Designer work on (build.sh peri). With
one: tz100_soc_<role>.xml, the image of that role (fpga/psu/remote_update), compiled by build.sh into
outflow_<role>/: its own interface file (a copy of tz100_soc.peri.xml under the project's name, or the bitstream
lacks the remote update settings), build_info_pkg_<role>.vhd and work directories, so both roles can build at once.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BASE = "tz100_soc"
ROLE = sys.argv[1] if len(sys.argv) > 1 else None
assert ROLE in (None, "golden", "application"), "make_project.py [golden|application]"
NAME = f"{BASE}_{ROLE}" if ROLE else BASE
SUFFIX = f"_{ROLE}" if ROLE else ""
# the placer's seed: PNR_SEED in the environment (default 1), to build the same design to another bitstream
SEED = int(os.environ.get("PNR_SEED", "1"))
sys.path.insert(0, HERE)
from fpga_device import DEVICE, FAMILY, SPEED as TIMING_MODEL  # noqa: E402  (FPGA_DEVICE)
TOP = "tz100_soc_top"

# sources, relative to this directory: the top level, then Efinix's Ethernet, eMMC and common modules from the
# unified hardware design (fpga/efinix_ess, by its own file lists: Efinix's licence, not copied here)
SOURCES = [
    "tz100_soc_platform.v",
    # the PSU logic (fpga/psu/psu_core.vhd), in ti60_ac_inout_psu's tsemac_soc.xml order
    "../source/fpga_communication/hVHDL_fpga_interconnect/fpga_interconnect_generic_pkg.vhd",
    "../source/fpga_communication/fpga_interconnect_16bit_pkg.vhd",
    "../psu/fpga_registers_pkg.vhd",
    f"build_info_pkg{SUFFIX}.vhd",
    "../source/fpga_scope/source/scope_pkg.vhd",
    "../source/fpga_scope/source/sine_table_pkg.vhd",
    "../source/fpga_scope/source/test_signal_generator.vhd",
    "../source/fpga_scope/source/scope_capture.vhd",
    "../source/common/async_fifo_pkg.vhd",
    "../source/common/async_fifo.vhd",
    "../source/common/axi_stream_pkg.vhd",
    "../source/adc/ads7056_pkg.vhd",
    "../source/adc/ads7056.vhd",
    "../source/adc/board_adc_pkg.vhd",
    "../source/adc/board_adc.vhd",
    "../source/inverter/output_bridge_pkg.vhd",
    "../source/adc/sdm_adc_pkg.vhd",
    "../source/adc/sdm_adc.vhd",
    "../source/fpga_scope/source/apb_bus_bridge.vhd",
    "../source/fpga_scope/source/scope_fifo.vhd",
    "../psu/ad_subsystem_pkg.vhd",
    "../source/axi_master/axi_master_pkg.vhd",
    "../source/axi_master/axi_master.vhd",
    "../source/axi_master/memory_access_cdc.vhd",
    "../source/axi_master/ring_writer_pkg.vhd",
    "../source/axi_master/ring_writer.vhd",
    "../psu/scope/scope_subsystem_pkg.vhd",
    "../psu/scope/scope_subsystem.vhd",
    "../psu/link_reading.vhd",
    "../psu/ad_subsystem.vhd",
    "../psu/gate_power_pkg.vhd",
    "../psu/gate_power.vhd",
    "../source/hVHDL_fixed_point/fixed_dsp/fixed_dsp.vhd",
    "../source/hVHDL_fixed_point/fixed_dsp/arch_rtl_fixed_dsp.vhd",
    "../source/hVHDL_memory_library/vhdl2008/dp_ram_w_configurable_records.vhd",
    "../source/hVHDL_memory_library/vhdl2008/arch_rtl_dp_ram_w_configurable_records.vhd",
    "../source/hVHDL_memory_library/vhdl2008/sdp_ram_w_configurable_records.vhd",
    "../source/measurements/fixed_format_pkg.vhd",
    "../source/measurements/measurement_scaler_pkg.vhd",
    "../source/measurements/scaler_channels_pkg.vhd",
    "../source/measurements/measurement_scaler.vhd",
    "../source/measurements/measurement_logger_pkg.vhd",
    "../source/measurements/measurement_logger.vhd",
    "../source/control/pi_controller_pkg.vhd",
    "../source/control/pi_controller.vhd",
    "../source/dhb/dhb_modulator_pkg.vhd",
    "../source/dhb/dhb_bridge_pkg.vhd",
    "../source/dhb/dhb_modulator.vhd",
    "../source/dhb/bridge_carrier_pkg.vhd",
    "../source/dhb/bridge_carrier.vhd",
    "../source/dhb/dhb_deadtime_pkg.vhd",
    "../source/dhb/dhb_deadtime.vhd",
    "../source/dhb/dhb_precharge_pkg.vhd",
    "../source/dhb/dhb_precharge.vhd",
    "../source/dhb/dhb_bridge.vhd",
    "../source/dhb/dhb_driver_pkg.vhd",
    "../source/dhb/dhb_driver.vhd",
    "../psu/dhb_test_pkg.vhd",
    "../psu/dhb_test.vhd",
    "../source/control/dhb_voltage_controller_pkg.vhd",
    "../source/control/dhb_voltage_controller.vhd",
    "../source/control/dhb_protection_pkg.vhd",
    "../source/control/dhb_protection.vhd",
    "../source/control/output_observer_pkg.vhd",
    "../source/control/output_voltage_control_pkg.vhd",
    "../source/hVHDL_memory_library/vhdl2008/mpram_w_configurable_records.vhd",
    "../source/hVHDL_microprogram_processor/rtl/generic_microinstruction_pkg.vhd",
    "../source/hVHDL_microprogram_processor/rtl/microinstruction_pkg.vhd",
    "../source/hVHDL_microprogram_processor/rtl/microprogram_interface_pkg.vhd",
    "../source/hVHDL_microprogram_processor/rtl/execution_unit.vhd",
    "../source/hVHDL_microprogram_processor/rtl/microprogram_sequencer.vhd",
    "../source/hVHDL_microprogram_processor/rtl/microprogram_assembler_pkg.vhd",
    "../source/hVHDL_microprogram_processor/rtl/microprogram_core.vhd",
    "../source/hVHDL_microprogram_processor/rtl/arch_fixed_mult_add.vhd",
    "../source/control/output_control_program_pkg.vhd",
    "../source/control/boost_step_pkg.vhd",
    "../source/control/output_control_processor_pkg.vhd",
    "../source/control/output_control_processor.vhd",
    "../source/inverter/full_bridge_modulator_pkg.vhd",
    "../source/inverter/full_bridge_modulator.vhd",
    "../source/inverter/full_bridge_pkg.vhd",
    "../source/inverter/full_bridge.vhd",
    "../source/hVHDL_fixed_point/lut_interpolation/lut_reciprocal_pkg.vhd",
    "../source/hVHDL_fixed_point/leading_zeros/leading_zeros_pkg.vhd",
    "../source/hVHDL_fixed_point/reciprocal_calculator/reciprocal_calculator.vhd",
    "../source/hVHDL_fixed_point/lut_divider/lut_divider.vhd",
    "../source/inverter/voltage_modulator_pkg.vhd",
    "../source/inverter/voltage_modulator.vhd",
    "../source/inverter/waveform_player_pkg.vhd",
    "../source/inverter/waveform_player.vhd",
    "../psu/output_bridge_test_pkg.vhd",
    "../source/inverter/output_bridge_driver_pkg.vhd",
    "../source/inverter/output_bridge_driver.vhd",
    "../psu/output_bridge_test.vhd",
    "../source/control/input_boost_control_pkg.vhd",
    "../source/control/input_boost_control.vhd",
    "../psu/supply_sequencer_pkg.vhd",
    "../psu/relay_guard.vhd",
    "../psu/output_low_hold.vhd",
    "../psu/supply_sequencer.vhd",
    "../psu/link_sync.vhd",
    "../source/lcd/lcd_font_pkg.vhd",
    "../source/lcd/lcd_display_pkg.vhd",
    "../source/lcd/console_terminal.vhd",
    "../source/lcd/lcd_display.vhd",
    "../source/lcd/touch_reader_pkg.vhd",
    "../source/lcd/touch_reader.vhd",
    "../psu/remote_update/remote_update_pkg.vhd",
    "../psu/remote_update/remote_update.vhd",
    "../psu/apb_pkg.vhd",
    "../psu/apb_cdc.vhd",
    "../psu/memory_access_test.vhd",
    "../psu/psu_core_pkg.vhd",
    "../psu/psu_core.vhd",
    "tz100_soc_top.vhd",
    # the eMMC host of our own (EMMC_HOST_PLAN.md), beside Efinix's
    "../source/emmc_host/emmc_host_pkg.vhd",
    "../source/emmc_host/emmc_clock.vhd",
    "../source/emmc_host/emmc_sampler.vhd",
    "../source/emmc_host/emmc_rx_sync.vhd",
    "../source/emmc_host/emmc_pll_shift.vhd",
    "../source/emmc_host/emmc_command.vhd",
    "../source/emmc_host/emmc_data_out.vhd",
    "../source/emmc_host/emmc_data_in.vhd",
    "../source/emmc_host/emmc_fifo.vhd",
    "../source/emmc_host/emmc_adma.vhd",
    "../source/emmc_host/emmc_sdhci.vhd",
    "../source/emmc_host/emmc_host.vhd",
    "../source/emmc_host/emmc_bus_axi.vhd",
    "../source/emmc_host/emmc_axi_bridge.vhd",
    "../source/emmc_host/emmc_host_soc.vhd",
    # the Ethernet transmit path (the Ti60 card's checksum inserter, the segmenter)
    "../source/ethernet/eth_stream_pkg.vhd",
    "../source/ethernet/tx_checksum_inserter.vhd",
    "../source/ethernet/tx_tso_segmenter.vhd",
    "../source/ethernet/eth_tx_path.vhd",
    # the Ethernet MAC: hVHDL_gigabit_ethernet's
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/ethernet_pkg.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/mdio_pkg.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/mdio_driver.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/cdc_pulse.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/cdc_snapshot.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/rgmii_rx.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/rgmii_tx.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/ethernet_mac_rx.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/ethernet_mac_tx.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/gmii_share.vhd",
    "../source/hVHDL_gigabit_ethernet/ethernet_mac/ethernet_mac.vhd",
    "../source/ethernet/eth_mac_soc.vhd",
]
FILE_LISTS = [
    "../efinix_ess/source/submodules/emmc.f",
    "../efinix_ess/source/submodules/common.f",
]

# IP instance -> its generated top file (ip/<instance>/)
IPS = {
    "hard_soc": "hard_soc.v",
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
<efx:project name="{NAME}" description="the card ({DEVICE} {TIMING_MODEL}): hard RISC-V SoC for Linux" sw_version="2026.2.305" xmlns:efx="http://www.efinixinc.com/enf_proj" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://www.efinixinc.com/enf_proj enf_proj.xsd">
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
        <efx:sdc_file name="{BASE}.sdc" />
        <efx:inter_file name="" />
    </efx:constraint_info>
    <efx:sim_info />
    <efx:misc_info />
    <efx:ooc_info />
    <efx:ip_info>
{ip_files()}
    </efx:ip_info>
    <efx:synthesis tool_name="efx_map">
        <efx:param name="work_dir" value="work_syn{SUFFIX}" value_type="e_string" />
        <efx:param name="write_efx_verilog" value="on" value_type="e_bool" />
        <efx:param name="mode" value="speed" value_type="e_option" />
        <efx:param name="hdl-compile-unit" value="1" value_type="e_option" />
        <efx:param name="max_threads" value="-1" value_type="e_integer" />
    </efx:synthesis>
    <efx:place_and_route tool_name="efx_pnr">
        <efx:param name="work_dir" value="work_pnr{SUFFIX}" value_type="e_string" />
        <efx:param name="verbose" value="off" value_type="e_bool" />
        <efx:param name="optimization_level" value="TIMING_2" value_type="e_option" />
        <efx:param name="seed" value="{SEED}" value_type="e_integer" />
        <efx:param name="max_threads" value="-1" value_type="e_integer" />
        <efx:param name="print_critical_path" value="10" value_type="e_integer" />
    </efx:place_and_route>
    <efx:bitstream_generation tool_name="efx_pgm">
        <efx:param name="mode" value="active" value_type="e_option" />
        <efx:param name="width" value="4" value_type="e_option" />
        <efx:param name="enable_roms" value="smart" value_type="e_option" />
        <!-- the flash left awake after configuration: an image whose processor does not start never wakes it,
             and its fallback timer's reload to the golden image then cannot read the flash (issues.md 12) -->
        <efx:param name="spi_low_power_mode" value="off" value_type="e_bool" />
        <efx:param name="io_weak_pullup" value="on" value_type="e_bool" />
        <efx:param name="oscillator_clock_divider" value="DIV8" value_type="e_option" />
        <efx:param name="bitstream_compression" value="on" value_type="e_bool" />
    </efx:bitstream_generation>
    <efx:debugger>
        <efx:param name="work_dir" value="work_dbg{SUFFIX}" value_type="e_string" />
        <efx:param name="auto_instantiation" value="off" value_type="e_bool" />
        <efx:param name="profile" value="NONE" value_type="e_string" />
    </efx:debugger>
</efx:project>
"""
open(os.path.join(HERE, NAME + ".xml"), "w").write(xml)
print("wrote", NAME + ".xml")
