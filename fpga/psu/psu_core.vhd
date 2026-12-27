library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.fpga_registers_pkg.all;
    use work.scope_pkg.all;
    use work.build_info_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.fixed_format_pkg.all;
    use work.measurement_scaler_pkg.all;
    use work.ad_subsystem_pkg.all;
    use work.supply_sequencer_pkg.all;
    use work.dhb_test_pkg.all;
    use work.output_bridge_test_pkg.all;
    use work.scope_subsystem_pkg.all;
    use work.scaler_channels_pkg.all;
    use work.boost_step_pkg.all;
    use work.waveform_player_pkg.all;
    use work.dhb_voltage_controller_pkg.all;
    use work.dhb_protection_pkg.all;
    use work.gate_power_pkg.all;
    use work.lcd_display_pkg.all;
    use work.touch_reader_pkg.all;
    use work.output_control_processor_pkg.all;
    use work.input_boost_control_pkg.all;
    use work.psu_core_pkg.all;
    use work.axi_master_pkg.all;
    use work.remote_update_pkg.all;

-- The AC in/out power supply's logic, as ti60_ac_inout_psu's tsemac_soc_top.vhd has it, without the Ti60's SoC,
-- HyperRAM and Ethernet: on the Tz100 card the hard RISC-V runs Linux and the
-- daemon (daemon/, psud) reaches this through
--   the register bus  an APB slave (apb_bus_bridge: register r at byte offset 4 r), in clock's domain; the card's
--                     top level brings the SoC's APB slave 0 to it across a clock domain crossing (apb_cdc)
--   the scope's ring  scope_subsystem writes its records around the capture ring in the SoC's memory itself,
--                     through an AXI4 master port of its own in the memory port's clock (ring_writer)
-- and the power stage's pins, by the Ti60 design's names (the card's top level maps them to the J3 nets).
--
-- Register blocks (fpga_registers_pkg): scope 600, ADCs 700 (sec) and 720 (pri), sigma-delta 740, gate driver
-- supplies 760, DHB test 780, scaler 900, DHB control 1100, protection 1120, output bridge 1140, observer 1160,
-- output control 1180, waveform 1200, input boost 1260, LCD 1300, touch 1320, version 1335, sequencer 1340, LCD
-- buttons 1360, remote update 800 (remote_update/remote_update.vhd: the golden or application image, from
-- build_info_pkg's image_role, and switching between them through the FPGA's internal reconfiguration, cfg_*).
--
-- Clocks: clock 125 MHz (the scope, the register bus, the controls, as the Ti60's io_tseClk), clock_200 200 MHz
-- from the same PLL (the ADCs, 50 MHz SCLK; the DHB's modulator, 160 kHz with 100 ns dead time).
--
-- The J3 translators: outputs_enable goes high 10 ms after start, the gate drives driven low by then. The card
-- holds the translators off (10 k pull-up on OE#) until the FPGA is configured.
entity psu_core is
    generic (
        -- where the scope's ring may be (ring_writer's window): the memory set aside for the FPGA
        g_ring_first_address : unsigned(31 downto 0) := x"00000000"
        ;g_ring_last_address : unsigned(31 downto 0) := x"ffffffff"
    );
    port (
        clock        : in std_logic
        ;clock_200   : in std_logic
        -- psu_core_pkg's records: the register bus (an APB slave in clock's domain), the pins
        ;apb_in      : in psu_apb_in_record
        ;apb_out     : out psu_apb_out_record
        ;pins_in     : in psu_pins_in_record
        ;pins_out    : out psu_pins_out_record
        -- the scope's AXI4 master into the memory port (axi_master_pkg), in axi_clock's domain
        ;axi_clock     : in std_logic
        ;axi_reset     : in std_logic
        ;scope_axi_out : out axi_master_out_record
        ;scope_axi_in  : in axi_master_in_record
        -- the measurement log's AXI4 master into the memory port (axi_master_pkg), in axi_clock's domain
        ;log_axi_out   : out axi_master_out_record
        ;log_axi_in    : in axi_master_in_record
        -- for the scope's status source
        ;status_in   : in std_logic_vector(15 downto 0)
        -- the logic's access to the SoC's memory (axi_master_pkg), in clock's domain
        ;memory_request  : out memory_request_record
        ;memory_response : in memory_response_record
    );
end entity psu_core;

architecture rtl of psu_core is

    signal bus_to_slaves   : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_slaves : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_scope  : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_adc    : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_gate_power : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_dhb    : fpga_interconnect_record := init_fpga_interconnect;
    signal dhb_probe       : scope_sample;
    signal dhb_primary_gates   : dhb_leg_gates;
    signal dhb_secondary_gates : dhb_leg_gates;

    -- ad_subsystem's ports (ad_subsystem_pkg)
    signal adc_sync           : ad_sync_record := ad_sync_init;
    signal adc_scope          : ad_scope_record;
    signal adc_measurements   : ad_measurements_record;
    signal adc_pins_in        : ad_pins_in_record;
    signal adc_pins_out       : ad_pins_out_record;
    signal scaled             : scaled_measurements_record(values(0 to scaler_channels - 1));
    signal to_scaler          : raw_measurements_record(values(0 to scaler_channels - 1), ready(0 to scaler_channels - 1));
    signal bus_from_scaler    : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_dhb_control : fpga_interconnect_record := init_fpga_interconnect;
    signal dhb_phase_command    : dhb_phase;
    signal dhb_secondary_filtered : fixed_number;
    signal bus_from_protection  : fpga_interconnect_record := init_fpga_interconnect;
    signal dhb_trip             : boolean;
    signal dhb_running          : boolean;
    signal bus_from_output      : fpga_interconnect_record := init_fpga_interconnect;
    signal output_leg1, output_leg2 : dhb_leg_gates;
    signal output_leg1_held, output_leg2_held : dhb_leg_gates;   -- to the pins: the low sides held on in them
    signal filter_quiet : boolean;
    signal output_probe         : scope_sample;
    signal bus_from_output_control : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_waveform    : fpga_interconnect_record := init_fpga_interconnect;
    signal output_active        : boolean;
    signal input_leg1, input_leg2 : dhb_leg_gates;
    signal input_probe          : scope_sample;
    signal bus_from_boost       : fpga_interconnect_record := init_fpga_interconnect;
    signal boost_leg1, boost_leg2 : dhb_leg_gates;
    signal boost_probe          : scope_sample;
    signal boost_step           : boost_step_request_record;
    signal boost_result         : boost_step_result_record;
    signal boost_running        : boolean;
    signal bus_from_lcd         : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_touch       : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_version     : fpga_interconnect_record := init_fpga_interconnect;
    constant panel_hold_clocks  : natural := 12500000;     -- 100 ms
    signal panel_stop, panel_stopping, panel_stop_dhb : boolean := false;
    signal touch_stop           : boolean;
    signal bus_from_sequencer   : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_relay_guard : fpga_interconnect_record := init_fpga_interconnect;
    signal relay_quiet          : boolean;
    signal bus_from_memory      : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_log         : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_update      : fpga_interconnect_record := init_fpga_interconnect;
    signal gates_all_on, boost_at_reference : boolean;
    signal bus_from_link_sync : fpga_interconnect_record := init_fpga_interconnect;
    signal link_request, link_request_secondary, link_enabled, link_blank : boolean;
    signal link_recent_clocks : natural range 0 to 2**20-1;
    signal link_output_gates, link_made : std_logic_vector(1 downto 0);
    signal sequencer_in       : supply_sequencer_in_record := supply_sequencer_in_init;
    signal sequencer_out      : supply_sequencer_out_record;
    signal scope_probes       : scope_probes_record;
    signal panel_count          : natural range 0 to panel_hold_clocks := 0;
    signal boost_inhibit        : boolean;
    signal waveform_ref         : fixed_number;
    signal waveform_finished, waveform_start, waveform_step : boolean;
    signal output_running       : boolean;
    signal output_reference     : fixed_number;
    signal observer_probes      : scope_sample_array(0 to 3);
    signal closed_loop, output_period_start, control_ready : boolean;
    signal square_reference, control_u : fixed_number;
    signal control_probes       : scope_sample_array(0 to 1);
    signal output_sample                : boolean;
    signal output_adc_request           : boolean;
    signal output_mid_request           : boolean;
    signal output_mid_is_middle         : boolean;

    -- the J3 translators: 10 ms after start
    constant enable_delay : natural := 1_250_000;
    signal enable_count   : natural range 0 to enable_delay := 0;

    -- the bridge drivers' ports (dhb_test_pkg, output_bridge_test_pkg)
    signal dhb_in     : dhb_test_in_record := dhb_test_in_init;
    signal dhb_out    : dhb_test_out_record;
    signal output_in  : output_bridge_test_in_record := output_bridge_test_in_init;
    signal output_out : output_bridge_test_out_record;

    -- waveform_player's ports (waveform_player_pkg)
    signal waveform_in  : waveform_player_in_record := waveform_player_in_init;
    signal waveform_out : waveform_player_out_record;

    -- dhb_voltage_controller's ports (dhb_voltage_controller_pkg)
    signal dhb_controller_in  : dhb_voltage_controller_in_record := dhb_voltage_controller_in_init;
    signal dhb_controller_out : dhb_voltage_controller_out_record;

    -- dhb_protection's ports (dhb_protection_pkg)
    signal protection_in  : dhb_protection_in_record := dhb_protection_in_init;
    signal protection_out : dhb_protection_out_record;

    -- gate_power's ports (gate_power_pkg)
    signal gate_supplies_in  : gate_power_in_record := gate_power_in_init;
    signal gate_supplies_out : gate_power_out_record;

    -- lcd_display's ports (lcd_display_pkg)
    signal lcd_out : lcd_display_out_record;

    -- touch_reader's ports (touch_reader_pkg)
    signal touch_in  : touch_reader_in_record := touch_reader_in_init;
    signal touch_out : touch_reader_out_record;

    -- output_control_processor's ports (output_control_processor_pkg)
    signal output_control_in  : output_control_processor_in_record := output_control_processor_in_init;
    signal output_control_out : output_control_processor_out_record;

    -- input_boost_control's ports (input_boost_control_pkg)
    signal input_boost_in  : input_boost_control_in_record := input_boost_control_in_init;
    signal input_boost_out : input_boost_control_out_record;

    -- outputs of instances that go to the ports: signals of their own, the ports assigned from them (Efinity
    -- mishandles a port's field as an instance's actual: build 6c7d255 could not stop its fallback timer)
    signal apb_prdata : std_logic_vector(31 downto 0);
    signal apb_pready, apb_pslverror : std_logic;
    signal cfg_out : reconfiguration_out_record;

begin

    dhb_in <= (phase => dhb_phase_command, trip => dhb_trip or sequencer_out.output.discharge,   -- kept off in a discharge
               -- vdc_in and vdc_out, the same scaling, as the scaler has them: with link_sync on its conversions, which
               -- take the free running ones' time while the DHB switches
               primary_voltage => std_logic_vector(adc_measurements.values(9)(15 downto 0)),
               secondary_voltage => std_logic_vector(adc_measurements.values(0)(15 downto 0)),
               hold => sequencer_out.dhb.hold or output_active, stop => panel_stop_dhb,
               start => sequencer_out.dhb.start,
               align => output_out.timer_period_end);   -- the 40 kHz sample timer's (the boost's period is the same count)
    dhb_probe           <= dhb_out.probe;
    dhb_running         <= dhb_out.bridge_running;
    dhb_primary_gates   <= dhb_out.primary_gates;
    dhb_secondary_gates <= dhb_out.secondary_gates;

    output_in <= (allowed => (dhb_running and sequencer_out.output_allowed) or sequencer_out.output.discharge, trip => dhb_trip, dc_voltage => dhb_secondary_filtered,
                  control_u => control_u, control_ready => control_ready, waveform_ref => waveform_ref,
                  waveform_finished => waveform_finished, stop => panel_stop or sequencer_out.output.stop,
                  arm => sequencer_out.output.arm, discharge => sequencer_out.output.discharge,
                  filter_voltage => scaled.values(scaled_vfilt_out));
    output_leg1         <= output_out.leg1;
    output_leg2         <= output_out.leg2;
    output_sample       <= output_out.sample;
    output_adc_request  <= output_out.adc_request;
    output_mid_request  <= output_out.mid_request;
    output_mid_is_middle <= output_out.mid_is_middle;
    output_running      <= output_out.running;
    output_reference    <= output_out.applied_reference;
    closed_loop         <= output_out.closed_loop;
    output_active       <= output_out.active;
    square_reference    <= output_out.voltage_reference;
    output_period_start <= output_out.period_start;
    waveform_start      <= output_out.waveform_start;
    waveform_step       <= output_out.waveform_step;
    output_probe        <= output_out.probe;

    -- the sequencer's and the scope's ports (their packages' records)
    sequencer_in <= (trip => dhb_trip, gates_all_on => gates_all_on,
                     boost => (running => boost_running, at_reference => boost_at_reference),
                     dhb => (running => dhb_running),
                     output => (running => output_running, active => output_active,
                                relay_quiet => relay_quiet, filter_quiet => filter_quiet, discharge_at_zero => output_out.discharge_at_zero),
                     secondary_voltage => dhb_secondary_filtered, stop => touch_stop);
    scope_probes <= (status => status_in, adc => adc_scope, observer_probes => observer_probes,
                     control_probes => control_probes, dhb_probe => dhb_probe, output_probe => output_probe,
                     input_probe => input_probe);

------------------------------------------------------------------------
    u_register_bus : entity work.apb_bus_bridge
    port map(
        clock      => clock
        ,psel      => apb_in.psel
        ,penable   => apb_in.penable
        ,pwrite    => apb_in.pwrite
        ,paddr     => apb_in.paddr
        ,pwdata    => apb_in.pwdata
        ,prdata    => apb_prdata
        ,pready    => apb_pready
        ,pslverror => apb_pslverror
        ,bus_out   => bus_to_slaves
        ,bus_in    => bus_from_slaves
    );
    bus_from_slaves <= bus_from_scope and bus_from_adc and bus_from_gate_power
                       and bus_from_dhb and bus_from_scaler and bus_from_dhb_control
                       and bus_from_protection and bus_from_output and bus_from_output_control
                       and bus_from_waveform and bus_from_boost
                       and bus_from_lcd and bus_from_touch and bus_from_version
                       and bus_from_sequencer and bus_from_relay_guard and bus_from_update and bus_from_memory
                       and bus_from_log and bus_from_link_sync;
------------------------------------------------------------------------
    u_scope : entity work.scope_subsystem
    generic map(g_first_address => g_ring_first_address, g_last_address => g_ring_last_address)
    port map(
        clock          => clock
        ,bus_in        => bus_to_slaves
        ,bus_out       => bus_from_scope
        ,sources       => scope_probes
        ,axi_clock     => axi_clock
        ,axi_reset     => axi_reset
        ,axi_out       => scope_axi_out
        ,axi_in        => scope_axi_in
    );
------------------------------------------------------------------------
    u_adc : entity work.ad_subsystem
    generic map(g_sec_address => secondary_adc_registers.base, g_pri_address => primary_adc_registers.base,
                g_sdm_address => sdm_adc_registers.base)
    port map(
        clock      => clock
        ,adc_clock => clock_200    -- 50 MHz SCLK, 2.5 MS/s
        ,bus_in    => bus_to_slaves
        ,bus_out   => bus_from_adc
        ,sync         => adc_sync
        ,scope        => adc_scope
        ,measurements => adc_measurements
        ,link_made    => link_made
        ,pins_in      => adc_pins_in
        ,pins_out     => adc_pins_out
    );
    -- the ADCs' pins by the entity's port names, the modulator's strobes
    adc_pins_in  <= (sec_sdo => pins_in.adc.sec_sdo, pri_sdo => pins_in.adc.pri_sdo,
                     sdm_data => (pins_in.adc.sdm_data(0), pins_in.adc.sdm_data(1), pins_in.adc.sdm_data(2)));
    pins_out.adc.sec.sclk  <= adc_pins_out.sec.sclk;
    pins_out.adc.sec.cs_n  <= adc_pins_out.sec.cs_n;
    pins_out.adc.sec.mux   <= adc_pins_out.sec.mux;
    pins_out.adc.pri.sclk  <= adc_pins_out.pri.sclk;
    pins_out.adc.pri.cs_n  <= adc_pins_out.pri.cs_n;
    pins_out.adc.pri.mux   <= adc_pins_out.pri.mux;
    pins_out.adc.sdm_clock <= adc_pins_out.sdm_clock;
    adc_sync     <= (sdm_sample => output_sample, sdm_marker => output_leg1.high, sdm_period_start => output_period_start,
                     adc_request => output_adc_request, adc_after_edge => output_out.adc_after_edge,
                     adc_after_rising => output_out.adc_after_rising,
                     sync_offset_rising => output_out.sync_offset_rising,
                     sync_offset_falling => output_out.sync_offset_falling,
                     mid_request => output_mid_request, mid_is_middle => output_mid_is_middle,
                     mid_start_weight => output_out.mid_start_weight,
                     link_request => link_request, link_request_secondary => link_request_secondary,
                     link_blank => link_blank, link_recent_clocks => link_recent_clocks,
                     link_enabled => link_enabled);
------------------------------------------------------------------------
    -- every measurement scaled to fixed point as it arrives (registers 900..)
    scaler_inputs : for c in 0 to scaler_channels - 1 generate
        to_scaler.values(c) <= adc_measurements.values(measurement_of(c));
        to_scaler.ready(c)  <= adc_measurements.ready(measurement_of(c));
    end generate;

    u_scaler : entity work.measurement_scaler
    generic map(g_base_address => scaler_registers.base, g_channels => scaler_channels)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_scaler
        ,measurements   => to_scaler
        ,scaled         => scaled
    );

    -- every scaled measurement as it comes, into a ring in the SoC's memory the software gives (registers 1400..)
    u_measurement_logger : entity work.measurement_logger
    generic map(g_base_address => measurement_log_registers.base, g_channels => scaler_channels,
                g_first_address => g_ring_first_address, g_last_address => g_ring_last_address)
    port map(
        clock          => clock
        ,bus_in        => bus_to_slaves
        ,bus_out       => bus_from_log
        ,scaled        => scaled
        ,axi_clock     => axi_clock
        ,axi_reset     => axi_reset
        ,axi_out       => log_axi_out
        ,axi_in        => log_axi_in
    );

    dhb_controller_in <= (run => dhb_running);
    dhb_phase_command <= dhb_controller_out.phase;
    dhb_secondary_filtered <= dhb_controller_out.secondary_voltage;
u_dhb_control : entity work.dhb_voltage_controller
    generic map(g_base_address => dhb_control_registers.base, g_primary_channel => scaled_vdc_in, g_secondary_channel => scaled_vdc_out)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_dhb_control
        ,scaled         => scaled
        ,controller_in => dhb_controller_in
        ,controller_out => dhb_controller_out
    );

    protection_in <= (clear => sequencer_out.clear_trip);
    dhb_trip <= protection_out.trip;
u_dhb_protection : entity work.dhb_protection
    generic map(g_base_address => dhb_protection_registers.base, g_current_channel => scaled_i_dab, g_output_current_channel => scaled_iac_out,
                g_primary_channel => scaled_vdc_in, g_secondary_channel => scaled_vdc_out)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_protection
        ,scaled         => scaled
        ,protection_in => protection_in
        ,protection_out => protection_out
    );
------------------------------------------------------------------------
    gate_supplies_in <= (force_on => sequencer_out.gates_on);
    pins_out.gate_power_pwm <= gate_supplies_out.pwm;
    gates_all_on <= gate_supplies_out.all_on;
u_gate_power : entity work.gate_power
    generic map(g_base_address => gate_power_registers.base)
    port map(
        clock    => clock
        ,bus_in  => bus_to_slaves
        ,bus_out => bus_from_gate_power
        ,supplies_in => gate_supplies_in
        ,supplies_out => gate_supplies_out
    );

    u_dhb_test : entity work.dhb_test
    generic map(g_base_address => dhb_test_registers.base)
    port map(
        clock          => clock
        ,bus_in        => bus_to_slaves
        ,bus_out       => bus_from_dhb
        ,dhb_clock     => clock_200    -- 160 kHz, 100 ns dead time
        ,test_in       => dhb_in
        ,test_out      => dhb_out
    );

    u_output_test : entity work.output_bridge_test
    generic map(g_base_address => output_bridge_registers.base)
    port map(
        clock    => clock
        ,bus_in  => bus_to_slaves
        ,bus_out => bus_from_output
        ,test_in => output_in
        ,test_out => output_out
    );

    input_boost_in <= (trip => dhb_trip, inhibit => boost_inhibit, start => sequencer_out.boost.start);
    boost_running <= input_boost_out.running;
    boost_at_reference <= input_boost_out.at_reference;
    boost_leg1 <= input_boost_out.leg1;
    boost_leg2 <= input_boost_out.leg2;
    boost_probe <= input_boost_out.probe;
u_input_boost : entity work.input_boost_control
    generic map(g_base_address => input_boost_registers.base)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_boost
        ,scaled         => scaled
        ,step           => boost_step
        ,step_result    => boost_result
        ,boost_in => input_boost_in
        ,boost_out => input_boost_out
    );

    pins_out.lcd.cs    <= lcd_out.cs;
    pins_out.lcd.reset <= lcd_out.reset;
    pins_out.lcd.dc    <= lcd_out.dc;
    pins_out.lcd.sck   <= lcd_out.sck;
    pins_out.lcd.mosi  <= lcd_out.mosi;
    pins_out.lcd.led   <= lcd_out.led;
u_lcd : entity work.lcd_display
    -- SCK at 62.5 MHz (half period 1): a screen ~65 ms; the panel draws it cleanly on the bench (2026-12-07),
    -- far past the ILI9488's specified ~20 MHz write cycle: register 1315 slows it if a panel does not
    generic map(g_base_address => lcd_registers.base, g_buttons_address => lcd_button_registers.base,
                g_console => true, g_half_period => 1)
    port map(
        clock      => clock
        ,bus_in    => bus_to_slaves
        ,bus_out   => bus_from_lcd
        ,pins => lcd_out
        ,console_rx => pins_in.console_rx
        ,soc_reset  => pins_in.soc_reset
    );

    -- the commit this image was built from (build_info_pkg, written by fpga/tz100_soc/build.sh), register 1335:
    -- bits 27..0 its hash's first 7 hex digits, bit 31 the tree had changes
    process(clock)
    begin
        if rising_edge(clock) then
            init_bus(bus_from_version);
            connect_read_only_data_to_address(bus_to_slaves, bus_from_version, version_register,
                std_logic_vector(to_unsigned(build_git_dirty * 8, 4)) & std_logic_vector(to_unsigned(build_git_hash, 28)));
            -- register 1336, the capabilities (fpga_registers_pkg)
            connect_read_only_data_to_address(bus_to_slaves, bus_from_version, capability_register, x"000000FF");
        end if;
    end process;

    touch_in <= (dout => pins_in.touch_dout);
    pins_out.touch_cs  <= touch_out.cs;
    pins_out.touch_clk <= touch_out.clk;
    pins_out.touch_din <= touch_out.din;
    touch_stop <= touch_out.stop;
u_touch : entity work.touch_reader
    generic map(g_base_address => touch_registers.base)
    port map(
        clock    => clock
        ,bus_in  => bus_to_slaves
        ,bus_out => bus_from_touch
        ,touch_in => touch_in
        ,touch_out => touch_out
    );

    -- no voltage over the output relay: vfilt_out and vac_out as the board ADC reads them (ad_subsystem's channels)
    u_relay_guard : entity work.relay_guard
    generic map(g_base_address => relay_guard_registers.base)
    port map(clock => clock, bus_in => bus_to_slaves, bus_out => bus_from_relay_guard, bridge_running => output_running,
             filter => adc_measurements.values(2), filter_ready => adc_measurements.ready(2),
             terminal => adc_measurements.values(1), terminal_ready => adc_measurements.ready(1), quiet => relay_quiet, filter_quiet => filter_quiet);

    -- the output bridge's gates to the pins, its low sides held on while the output relay closes
    u_output_low_hold : entity work.output_low_hold
    port map(clock => clock, leg1_in => output_leg1, leg2_in => output_leg2, hold => sequencer_out.output.hold_low,
             trip => dhb_trip, leg1_out => output_leg1_held, leg2_out => output_leg2_held, held => open);

    u_sequencer : entity work.supply_sequencer
    generic map(g_base_address => sequencer_registers.base)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_sequencer
        ,sequencer_in   => sequencer_in
        ,sequencer_out  => sequencer_out
    );
    panel_stop <= touch_stop or sequencer_out.stop;

    -- the DC links' readings at a set place of the DHB's period (off by default); the probe's
    -- lane 1 is the DHB primary's high side gate, in this clock's domain
    link_output_gates <= output_leg2.high & output_leg1.high;
    u_link_sync : entity work.link_sync
    generic map(g_base_address => link_sync_registers.base)
    port map(
        clock         => clock
        ,bus_in       => bus_to_slaves
        ,bus_out      => bus_from_link_sync
        ,gate         => dhb_probe(1)
        ,request      => link_request
        ,request_secondary => link_request_secondary
        ,output_gates  => link_output_gates
        ,blank         => link_blank
        ,recent_clocks => link_recent_clocks
        ,made          => link_made
        ,enabled      => link_enabled
    );

    -- the face panel's stop, whatever the software does: the output stopped, the DHB once the output has
    -- stopped (or after 50 ms at most), the input boost held off for 100 ms
    process(clock)
    begin
        if rising_edge(clock) then
            if panel_stop then
                panel_stopping <= true;
                panel_count    <= 0;
            elsif panel_stopping then
                if panel_count < panel_hold_clocks then
                    panel_count <= panel_count + 1;
                else
                    panel_stopping <= false;
                end if;
            end if;
            panel_stop_dhb <= panel_stopping and (not output_active or panel_count >= panel_hold_clocks / 2);
        end if;
    end process;
    boost_inhibit <= panel_stopping or sequencer_out.boost.hold_off or sequencer_out.output.discharge;
    input_leg1  <= boost_leg1;
    input_leg2  <= boost_leg2;
    input_probe <= boost_probe;

    waveform_in <= (start => waveform_start, step => waveform_step, running => closed_loop);
    waveform_ref <= waveform_out.v_ref;
    waveform_finished <= waveform_out.finished;
u_waveform : entity work.waveform_player
    generic map(g_base_address => waveform_registers.base, g_points => 16384)
    port map(
        clock     => clock
        ,bus_in   => bus_to_slaves
        ,bus_out  => bus_from_waveform
        ,player_in => waveform_in
        ,player_out => waveform_out
    );

    output_control_in <= (run => output_running, u => output_reference, closed_loop => closed_loop, v_ref => square_reference,
                          -- the current's sample: the period's start's (sdm_adc's mean of both parts)
                          period_start => output_period_start, mid_at_middle => false);
    control_u <= output_control_out.u_ref;
    control_ready <= output_control_out.ready;
    observer_probes <= output_control_out.observer_probes;
    control_probes <= output_control_out.control_probes;
u_output_control : entity work.output_control_processor
    generic map(g_observer_address => observer_registers.base, g_control_address => output_control_registers.base,
                g_loader_address => program_loader_registers.base,
                g_current_channel => scaled_iac_out_sampled, g_voltage_channel => scaled_vfilt_out)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_output_control
        ,scaled         => scaled
        ,boost_step      => boost_step
        ,boost_result    => boost_result
        ,control_in => output_control_in
        ,control_out => output_control_out
    );
    pins_out.output_leg1.high <= output_leg1_held.high;
    pins_out.output_leg1.low  <= output_leg1_held.low;
    pins_out.output_leg2.high <= output_leg2_held.high;
    pins_out.output_leg2.low  <= output_leg2_held.low;

    pins_out.dhb_primary.high       <= dhb_primary_gates.high;
    pins_out.dhb_primary.low        <= dhb_primary_gates.low;
    pins_out.dhb_secondary.high     <= dhb_secondary_gates.high;
    pins_out.dhb_secondary.low      <= dhb_secondary_gates.low;
    pins_out.input_leg1.high        <= input_leg1.high;
    pins_out.input_leg1.low         <= input_leg1.low;
    pins_out.input_leg2.high        <= input_leg2.high;
    pins_out.input_leg2.low         <= input_leg2.low;
    -- the precharge resistor's bypass relay, the sequencer's
    pins_out.precharge_bypass_relay <= '1' when sequencer_out.bypass_relay else '0';
    -- the output filter's to the terminal, closed for the output and in a discharge
    pins_out.output_relay           <= '1' when sequencer_out.output_relay else '0';

    -- the J3 translators enabled once every gate drive has been driven (low) for 10 ms
    process(clock)
    begin
        if rising_edge(clock) then
            if enable_count < enable_delay then
                enable_count <= enable_count + 1;
            end if;
        end if;
    end process;
    apb_out <= (prdata => apb_prdata, pready => apb_pready, pslverror => apb_pslverror);
    pins_out.cfg <= cfg_out;
    pins_out.outputs_enable <= '1' when enable_count = enable_delay else '0';
------------------------------------------------------------------------
    -- the golden or application image (build_info_pkg, written by fpga/tz100_soc/build.sh), and switching between
    -- them, registers at 800..; the application image goes back to the golden one unless psud stops its fallback
    -- timer within image_fallback_seconds (once its network works)
    u_remote_update : entity work.remote_update
    generic map(g_base_address => remote_update_registers.base, g_role => image_role,
                g_fallback_seconds => image_fallback_seconds, g_clock_frequency => 125_000_000)
    port map(
        clock       => clock
        ,bus_in     => bus_to_slaves
        ,bus_out    => bus_from_update
        ,cfg_out    => cfg_out
        ,cfg_in     => pins_in.cfg
    );
------------------------------------------------------------------------
    -- a word of the SoC's memory written or read from the register bus (registers 1380..): the logic's memory
    -- access tried, and the example of its use
    u_memory_access_test : entity work.memory_access_test
    generic map(g_base_address => memory_access_registers.base)
    port map(
        clock            => clock
        ,bus_in          => bus_to_slaves
        ,bus_out         => bus_from_memory
        ,memory_request  => memory_request
        ,memory_response => memory_response
    );
------------------------------------------------------------------------
end rtl;
