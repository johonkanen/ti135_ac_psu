#!/usr/bin/env python3
# VUnit testbenches of the FPGA sources (fpga/), from the root of the repository:
#   python3 vunit_run.py [test pattern] [-p N]
# Uses nvc unless VUNIT_SIMULATOR is set; the output goes to vunit_out/ here.
#
# Taken from ti60_ac_inout_psu without its HyperRAM and Ethernet sources: on the Tz100 card
# the hard SoC's LPDDR4 is the memory and Linux drives Efinix's TSEMAC.
import os
from pathlib import Path
from vunit import VUnit

os.environ.setdefault("VUNIT_SIMULATOR", "nvc")
root = Path(__file__).parent / "fpga"
source = root / "source"
psu = root / "psu"

vu = VUnit.from_argv(compile_builtins=False)
vu.add_vhdl_builtins()
lib = vu.add_library("lib")

comm = source / "fpga_communication"
lib.add_source_files(comm / "hVHDL_fpga_interconnect" / "fpga_interconnect_generic_pkg.vhd")
lib.add_source_files(comm / "fpga_interconnect_16bit_pkg.vhd")

# the oscilloscope (fpga_scope): its sources and testbenches, on this project's register bus
# and memory library
scope = source / "fpga_scope"
lib.add_source_files(scope / "source" / "*.vhd")
lib.add_source_files(scope / "testbench" / "*_tb.vhd")
lib.add_source_files(source / "common" / "*.vhd")
lib.add_source_files(source / "adc" / "*.vhd")
lib.add_source_files(source / "adc" / "sim" / "*.vhd")
fixed_point = source / "hVHDL_fixed_point"
lib.add_source_files(fixed_point / "fixed_dsp" / "fixed_dsp.vhd")
lib.add_source_files(fixed_point / "fixed_dsp" / "arch_rtl_fixed_dsp.vhd")
# the lookup table divider (voltage_modulator) and what it needs
lib.add_source_files(fixed_point / "lut_interpolation" / "lut_reciprocal_pkg.vhd")
lib.add_source_files(fixed_point / "leading_zeros" / "leading_zeros_pkg.vhd")
lib.add_source_files(fixed_point / "reciprocal_calculator" / "reciprocal_calculator.vhd")
lib.add_source_files(fixed_point / "lut_divider" / "lut_divider.vhd")
memory = source / "hVHDL_memory_library" / "vhdl2008"
lib.add_source_files(memory / "dp_ram_w_configurable_records.vhd")
lib.add_source_files(memory / "arch_rtl_dp_ram_w_configurable_records.vhd")
lib.add_source_files(memory / "sdp_ram_w_configurable_records.vhd")
lib.add_source_files(memory / "mpram_w_configurable_records.vhd")
# hVHDL_microprogram_processor: the core and its fixed point multiply-add (output_control_processor)
mproc = source / "hVHDL_microprogram_processor" / "rtl"
for name in ["execution_unit", "microprogram_sequencer", "generic_microinstruction_pkg", "microinstruction_pkg",
             "microprogram_assembler_pkg", "microprogram_interface_pkg", "microprogram_core", "arch_fixed_mult_add"]:
    lib.add_source_files(mproc / (name + ".vhd"))
lib.add_source_files(source / "measurements" / "*.vhd")
lib.add_source_files(source / "measurements" / "sim" / "*.vhd")
lib.add_source_files(source / "control" / "*.vhd")
lib.add_source_files(source / "control" / "sim" / "*.vhd")
# hVHDL_ode's solvers, for the plant models
ode = source / "hVHDL_ode" / "ode_solvers"
lib.add_source_files(ode / "real_vector_pkg.vhd")
lib.add_source_files(ode / "linalg_pkg.vhd")
lib.add_source_files(ode / "ode_pkg.vhd")
lib.add_source_files(source / "inverter" / "*.vhd")
# hVHDL_gigabit_ethernet's MAC (eth_mac_soc); its own tests: vunit_run_ethernet_mac.py in the submodule
mac = source / "hVHDL_gigabit_ethernet" / "ethernet_mac"
for name in ["ethernet_pkg", "mdio_pkg", "mdio_driver", "cdc_pulse", "cdc_snapshot", "rgmii_rx", "rgmii_tx",
             "ethernet_mac_rx", "ethernet_mac_tx", "gmii_share", "ethernet_mac", "sim/mdio_phy_model"]:
    lib.add_source_files(mac / (name + ".vhd"))
lib.add_source_files(source / "ethernet" / "*.vhd")
lib.add_source_files(source / "axi_master" / "*.vhd")
lib.add_source_files(source / "axi_master" / "sim" / "*.vhd")
lib.add_source_files(source / "ethernet" / "sim" / "*.vhd")
lib.add_source_files(source / "inverter" / "sim" / "*.vhd")
lib.add_source_files(source / "lcd" / "*.vhd")
lib.add_source_files(source / "lcd" / "sim" / "*.vhd")
lib.add_source_files(source / "dhb" / "*.vhd")
lib.add_source_files(source / "dhb" / "sim" / "*.vhd")
# the eMMC host of our own (EMMC_HOST_PLAN.md)
lib.add_source_files(source / "emmc_host" / "*.vhd")
lib.add_source_files(source / "emmc_host" / "sim" / "*.vhd")
# the PSU logic around the SoC
lib.add_source_files(psu / "fpga_registers_pkg.vhd")
lib.add_source_files(psu / "ad_subsystem_pkg.vhd")
lib.add_source_files(psu / "link_reading.vhd")
lib.add_source_files(psu / "ad_subsystem.vhd")
lib.add_source_files(psu / "gate_power_pkg.vhd")
lib.add_source_files(psu / "gate_power.vhd")
lib.add_source_files(psu / "dhb_test_pkg.vhd")
lib.add_source_files(psu / "dhb_test.vhd")
lib.add_source_files(psu / "supply_sequencer_pkg.vhd")
lib.add_source_files(psu / "relay_guard.vhd")
lib.add_source_files(psu / "output_low_hold.vhd")
lib.add_source_files(psu / "supply_sequencer.vhd")
lib.add_source_files(psu / "link_sync.vhd")
lib.add_source_files(psu / "output_bridge_test_pkg.vhd")
lib.add_source_files(psu / "output_bridge_test.vhd")
lib.add_source_files(psu / "sim" / "*.vhd")
lib.add_source_files(psu / "scope" / "*.vhd")
lib.add_source_files(psu / "scope" / "sim" / "*.vhd")
lib.add_source_files(psu / "remote_update" / "*.vhd")
lib.add_source_files(psu / "remote_update" / "sim" / "*.vhd")
# the card's PSU logic and its register bus crossing; build_info_pkg as fpga/tz100_soc/build.sh writes it, fixed
(Path(__file__).parent / "vunit_out").mkdir(exist_ok=True)
build_info = Path(__file__).parent / "vunit_out" / "build_info_pkg.vhd"
build_info.write_text("package build_info_pkg is\n    constant build_git_hash : natural := 16#1234567#;\n"
                      "    constant build_git_dirty : natural := 0;\n"
                      "    constant image_role : natural := 1;\n"
                      "    constant image_fallback_seconds : natural := 180;\nend package build_info_pkg;\n")
lib.add_source_files(build_info)
lib.add_source_files(root / "source" / "lcd" / "lcd_font_pkg.vhd", allow_empty=True)
lib.add_source_files(psu / "memory_access_test.vhd")
lib.add_source_files(psu / "apb_pkg.vhd")
lib.add_source_files(psu / "apb_cdc.vhd")
lib.add_source_files(psu / "psu_core_pkg.vhd")
lib.add_source_files(psu / "psu_core.vhd")
# work.fpga_registers_pkg.<name> written as a selected name is not seen by VUnit's dependency scan
registers_pkg = lib.get_source_file(str(psu / "fpga_registers_pkg.vhd"))
for user in (psu / "scope" / "scope_subsystem.vhd", psu / "sim" / "fpga_registers_tb.vhd"):
    lib.get_source_file(str(user)).add_dependency_on(registers_pkg)

# the output filter's model fitted to a measured step: the data and the fit next to the testbench
fit_data = (source / "inverter" / "sim" / "data").resolve()
lib.test_bench("output_filter_fit_tb").set_generic("g_data_file", str(fit_data / "output_step_m25_p25.csv"))
lib.test_bench("output_filter_fit_tb").set_generic("g_out_file", str(fit_data / "output_filter_fit.csv"))
lib.test_bench("output_control_processor_tb").set_generic("g_data_file", str(fit_data / "output_step_m25_p25.csv"))
lib.test_bench("output_control_processor_tb").set_generic("g_out_file", str(fit_data / "output_observer_replay.csv"))
lib.test_bench("output_voltage_control_tb").set_generic("g_out_file", str(fit_data / "output_voltage_control.csv"))
for name, value in (("g_bench_plant", True), ("g_amplitude", 10.0), ("g_both_edges", True),
                    ("g_observer_voltage_hz", 200.0)):
    lib.test_bench("output_voltage_control_tb").test("the_bench_control_sweep").set_generic(name, value)
# the_bench: the plant and readings fitted to the bench, its +-10 V square wave; the bench's model with the readings taken after both edges, and the observer's voltage loop at 100 / 300 Hz
tb_ovc = lib.test_bench("output_voltage_control_tb")
for both in (False, True):
    for fv in (100.0, 200.0, 300.0):
        tb_ovc.test("the_bench").add_config(
            name=f"{'both_edges' if both else 'one_edge'}_observer_{int(fv)}_hz",
            generics=dict(g_bench_plant=True, g_amplitude=10.0, g_both_edges=both, g_observer_voltage_hz=fv,
                          g_out_file=str(fit_data / f"output_voltage_control_bench_{'both' if both else 'one'}_{int(fv)}.csv")))
# the 50 Hz sine with the current's mid samples as the bench has them, weighted by the parts' widths and as before
for volts in (50.0, 75.0, 100.0):
    for weighted in (True, False):
        lib.test_bench("output_sine_tb").test("sine").add_config(
            name=f"{int(volts)}_v_{'weighted' if weighted else 'half_each'}", generics=dict(g_amplitude=volts, g_weighted=weighted))
# the secondary link's discharge from an empty output filter and from one a trip left charged
for volts in (0.0, 100.0, -100.0):
    lib.test_bench("secondary_discharge_tb").add_config(name=f"filter_{int(volts)}_v", generics=dict(g_filter=volts))
# the control programs of this source as the file the PSU daemon loads into the FPGA (daemon/programs/control.prog,
# into the root filesystem with psud): a run of the testbench brings the file up to date
lib.test_bench("control_program_dump_tb").set_generic(
    "g_file", str((Path(__file__).parent / "daemon" / "programs" / "control.prog").resolve()))

# the links' synchronous readings beside the output bridge, by the DHB's place against it (5 ns clocks): the sweep of
# duties, and as it was; a duty held where every conversion was blanked
tb_fallback = lib.test_bench("link_fallback_tb")
for offset in range(0, 1250, 125):
    tb_fallback.test("sweep").add_config(name=f"offset_{offset}", generics=dict(g_gate_offset=offset))
tb_fallback.test("sweep").add_config(name="as_before_offset_750", generics=dict(g_gate_offset=750, g_patience=0, g_expect_blocked=True))
for name, patience, trip in (("other_ways", 6250, False), ("as_before", 0, True)):
    tb_fallback.test("held_duty").add_config(
        name=name, generics=dict(g_duty=0.56, g_gate_offset=750, g_patience=patience, g_expect_trip=trip))
# the card's alignment, the DHB's gate rising with the output's edges at a duty of 0.5: every duty read right, and the
# bench's fault of 2026-12-23 with the place before it (6.16 us)
for offset in (1220, 0, 30):
    tb_fallback.test("sweep").add_config(name=f"card_{offset}", generics=dict(g_gate_offset=offset, g_max_error=1.0))
    tb_fallback.test("held_duty").add_config(name=f"card_{offset}", generics=dict(g_duty=0.5, g_gate_offset=offset, g_max_error=1.0))
tb_fallback.test("held_duty").add_config(
    name="card_place_before", generics=dict(g_duty=0.5, g_gate_offset=30, g_delay=395, g_error_above=2.0))

# the burst's limit at 1000 periods, not the design's 75000 (500 ms): seen in 6.7 ms
lib.test_bench("dhb_test_tb").test("a_short_burst_and_limits").set_generic("max_periods", 1000)
# the run's limit at 3000 periods, not the design's 1500000 (10 s): seen in 20 ms
lib.test_bench("dhb_test_tb").test("the_run_limited").set_generic("max_run_periods", 3000)

# the LCD's tests of several screens on a screen of 96 rows, each 2.2 M clocks (the panel's 320: 7.4 M)
for test in ("draws_written_text_in_its_colours", "draws_the_other_buttons", "a_draw_asked_for_during_a_draw_follows_it"):
    lib.test_bench("lcd_display_tb").test(test).set_generic("height", 96)
# the console: the font unscaled (48 columns, the checker's at scale 1), on 96 rows (six of text)
for name, value in (("height", 96), ("scale_g", 1), ("console", True)):
    lib.test_bench("lcd_display_tb").test("shows_the_console").set_generic(name, value)

update_tb = lib.test_bench("remote_update_tb")
update_tb.test("commands_reconfigure").add_config(name="no_fallback", generics=dict(fallback_seconds=0))
for test in ("the_fallback_timer_stopped_in_time_does_nothing", "the_fallback_timer_not_stopped_reloads_the_golden_image"):
    update_tb.test(test).add_config(name="fallback_5", generics=dict(fallback_seconds=5))

adc_tb = lib.test_bench("board_adc_tb")
for delay in (6.0, 9.0):   # the board: SDO 5..10 ns after the SCLK rising edges
    adc_tb.add_config(name=f"sdo_delay_{delay}", generics=dict(output_delay_ns=delay))
sdm_tb = lib.test_bench("sdm_adc_tb")
for delay in (10.0, 30.0):  # the isolated modulators' data after the clock's rising edge
    sdm_tb.add_config(name=f"data_delay_{delay}", generics=dict(output_delay_ns=delay))

vu.set_compile_option("nvc.a_flags", ["--relaxed"])
vu.main()
