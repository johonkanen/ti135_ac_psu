library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.fpga_registers_pkg.all;
    use work.scope_pkg.all;
    use work.build_info_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.fixed_format_pkg.all;
    use work.scaler_channels_pkg.all;
    use work.output_control_program_pkg.boost_max_readings;

-- The AC in/out power supply's logic, as ti60_ac_inout_psu's tsemac_soc_top.vhd (fpga/psu/reference_ti60_top.vhd)
-- has it, without the Ti60's SoC, HyperRAM and Ethernet: on the Tz100 card the hard RISC-V runs Linux and the
-- daemon (daemon/, psud) reaches this through
--   the register bus  an APB slave (apb_bus_bridge: register r at byte offset 4 r), in clock's domain; the card's
--                     top level brings the SoC's APB slave 0 to it across a clock domain crossing (apb_cdc)
--   the scope stream  scope_subsystem's 64 bit AXI stream of records, for the scope's DMA into the capture ring
-- and the power stage's pins, by the Ti60 design's names (the card's top level maps them to the J3 nets).
--
-- Register blocks (fpga_registers_pkg): scope 600, ADCs 700 (sec) and 720 (pri), sigma-delta 740, gate driver
-- supplies 760, DHB test 780, scaler 900, DHB control 1100, protection 1120, output bridge 1140, observer 1160,
-- output control 1180, waveform 1200, input boost 1260, LCD 1300, touch 1320, version 1335, sequencer 1340, LCD
-- buttons 1360, remote update 800 (remote_update/remote_update.vhd: the golden or application image, from
-- build_info_pkg's image_role, and switching between them through the FPGA's internal reconfiguration, cfg_*).
--
-- Clocks: clock 125 MHz (the scope, the register bus, the controls, as the Ti60's io_tseClk), clock_200 200 MHz
-- from the same PLL (the ADCs, 50 MHz SCLK; the DHB's modulator, 150 kHz with 100 ns dead time).
--
-- The J3 translators: outputs_enable goes high 10 ms after start, the gate drives driven low by then. The card
-- holds the translators off (10 k pull-up on OE#) until the FPGA is configured.
entity psu_core is
    port (
        clock     : in std_logic
        ;clock_200 : in std_logic

        -- the register bus, APB, in clock's domain
        ;psel      : in std_logic
        ;penable   : in std_logic
        ;pwrite    : in std_logic
        ;paddr     : in std_logic_vector(15 downto 0)
        ;pwdata    : in std_logic_vector(31 downto 0)
        ;prdata    : out std_logic_vector(31 downto 0)
        ;pready    : out std_logic
        ;pslverror : out std_logic

        -- the scope's records, to its DMA
        ;scope_tvalid : out std_logic
        ;scope_tready : in std_logic
        ;scope_tdata  : out std_logic_vector(63 downto 0)
        ;scope_tkeep  : out std_logic_vector(7 downto 0)
        ;scope_tlast  : out std_logic
        -- digital probes of the scope (its status lane)
        ;status_in    : in std_logic_vector(15 downto 0)

        -- the two ADS7056 and their input muxes: sec (on the card) and pri (the power board's, isolated)
        ;adc_sclk, adc_cs_n : out std_logic
        ;adc_sdo  : in std_logic
        ;adc_mux  : out std_logic_vector(2 downto 0)
        ;adc_pri_sclk, adc_pri_cs_n : out std_logic
        ;adc_pri_sdo : in std_logic
        ;adc_pri_mux : out std_logic_vector(2 downto 0)

        -- the power stage
        ;dab_primary_hi, dab_primary_low, dab_secondary_hi, dab_secondary_low : out std_logic
        ;output_inu_leg1_hi, output_inu_leg1_low, output_inu_leg2_hi, output_inu_leg2_low : out std_logic
        ;grid_inu_leg1_hi, grid_inu_leg1_low, grid_inu_leg2_hi, grid_inu_leg2_low : out std_logic
        ;primary_bypass_relay, secondary_bypass_relay : out std_logic
        ;gate_power_pwm : out std_logic_vector(1 to 6)
        -- the isolated sigma-delta current modulators: a common clock, their data
        ;sdm_clock : out std_logic
        ;grid_inu_sdm_data, output_inu_sdm_data, dab_sdm_data : in std_logic
        -- the face panel's LCD (ILI9488 over SPI, written only) and its touch controller (XPT2046, polled)
        ;lcd_cs, lcd_reset, lcd_dc, lcd_sck, lcd_mosi, lcd_led : out std_logic
        ;touch_cs, touch_clk, touch_din : out std_logic
        ;touch_dout : in std_logic

        -- the J3 translators may be enabled
        ;outputs_enable : out std_logic

        -- the FPGA's internal reconfiguration (remote update): levels, steady long before they matter
        ;cfg_CBSEL  : out std_logic_vector(1 downto 0)
        ;cfg_ENA    : out std_logic
        ;cfg_CONFIG : out std_logic
        ;cfg_ERROR  : in std_logic

        -- diagnostic counters from the top level, steady between their updates (the Ethernet transmit path's:
        -- tz100_soc_top.v), read through registers 1337 (index) and 1338
        ;diagnostics : in std_logic_vector(6*32-1 downto 0) := (others => '0')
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

    signal sec_latest, pri_latest       : scope_sample;
    signal sec_positions, pri_positions : scope_sample_array(0 to 7);
    signal measurements       : fixed_array(0 to 25);
    signal measurements_ready : std_logic_vector(0 to 25);
    signal scaled             : fixed_array(0 to scaler_channels - 1);
    signal scaler_raw         : fixed_array(0 to scaler_channels - 1);
    signal scaler_ready       : std_logic_vector(0 to scaler_channels - 1);
    signal scaled_ready       : boolean;
    signal scaled_channel     : natural range 0 to scaler_channels - 1;
    signal bus_from_scaler    : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_dhb_control : fpga_interconnect_record := init_fpga_interconnect;
    signal dhb_phase_command    : dhb_phase;
    signal dhb_secondary_filtered : fixed_number;
    signal bus_from_protection  : fpga_interconnect_record := init_fpga_interconnect;
    signal dhb_trip             : boolean;
    signal dhb_running          : boolean;
    signal bus_from_output      : fpga_interconnect_record := init_fpga_interconnect;
    signal output_leg1, output_leg2 : dhb_leg_gates;
    signal output_probe         : scope_sample;
    signal bus_from_output_control : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_waveform    : fpga_interconnect_record := init_fpga_interconnect;
    signal output_active        : boolean;
    signal input_leg1, input_leg2 : dhb_leg_gates;
    signal input_probe          : scope_sample;
    signal bus_from_boost       : fpga_interconnect_record := init_fpga_interconnect;
    signal boost_leg1, boost_leg2 : dhb_leg_gates;
    signal boost_probe          : scope_sample;
    signal boost_request, boost_reset, boost_ready : boolean;
    signal boost_v_sum, boost_v_ref, boost_ramp, boost_d_half : fixed_number;
    signal boost_count          : natural range 0 to boost_max_readings;
    signal boost_kp, boost_ki, boost_alpha : signed(31 downto 0);
    signal boost_duty, boost_on_half, boost_target, boost_v : fixed_number;
    signal boost_running        : boolean;
    signal bus_from_lcd         : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_touch       : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_version     : fpga_interconnect_record := init_fpga_interconnect;
    signal diagnostic_index     : integer range 0 to 2**16-1 := 0;
    signal diagnostic_word      : std_logic_vector(31 downto 0) := (others => '0');
    constant panel_hold_clocks  : natural := 12500000;     -- 100 ms
    signal panel_stop, panel_stopping, panel_stop_dhb : boolean := false;
    signal touch_stop           : boolean;
    signal bus_from_sequencer   : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_from_update      : fpga_interconnect_record := init_fpga_interconnect;
    signal seq_gates_on, gates_all_on, seq_clear_trip, seq_dhb_start, seq_output_arm, seq_stop : boolean;
    signal seq_boost_start, seq_dhb_hold, seq_output_stop, boost_at_reference : boolean;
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
    signal sdm_results                  : scope_sample_array(0 to 2);
    signal sdm_means                    : scope_sample_array(0 to 2);
    signal sdm_sampled                  : scope_sample_array(0 to 2);
    signal output_sample                : boolean;
    signal sdm_raw_bits                 : scope_sample;
    signal sdm_midpoint                 : scope_sample;
    signal sdm_data                     : std_logic_vector(0 to 2);

    -- the J3 translators: 10 ms after start
    constant enable_delay : natural := 1_250_000;
    signal enable_count   : natural range 0 to enable_delay := 0;

begin

------------------------------------------------------------------------
    u_register_bus : entity work.apb_bus_bridge
    port map(
        clock      => clock
        ,psel      => psel
        ,penable   => penable
        ,pwrite    => pwrite
        ,paddr     => paddr
        ,pwdata    => pwdata
        ,prdata    => prdata
        ,pready    => pready
        ,pslverror => pslverror
        ,bus_out   => bus_to_slaves
        ,bus_in    => bus_from_slaves
    );
    bus_from_slaves <= bus_from_scope and bus_from_adc and bus_from_gate_power
                       and bus_from_dhb and bus_from_scaler and bus_from_dhb_control
                       and bus_from_protection and bus_from_output and bus_from_output_control
                       and bus_from_waveform and bus_from_boost
                       and bus_from_lcd and bus_from_touch and bus_from_version
                       and bus_from_sequencer and bus_from_update;
------------------------------------------------------------------------
    u_scope : entity work.scope_subsystem
    port map(
        clock          => clock
        ,bus_in        => bus_to_slaves
        ,bus_out       => bus_from_scope
        ,tvalid        => scope_tvalid
        ,tready        => scope_tready
        ,tdata         => scope_tdata
        ,tkeep         => scope_tkeep
        ,tlast         => scope_tlast
        ,status        => status_in
        ,sec_positions => sec_positions
        ,pri_positions => pri_positions
        ,sdm_results   => sdm_results
        ,sdm_means     => sdm_means
        ,sdm_sampled   => sdm_sampled
        ,observer_probes => observer_probes
        ,control_probes  => control_probes
        ,sdm_midpoint    => sdm_midpoint
        ,dhb_probe     => dhb_probe
        ,output_probe  => output_probe
        ,input_probe   => input_probe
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
        ,sec_latest    => sec_latest
        ,sec_positions => sec_positions
        ,pri_latest    => pri_latest
        ,pri_positions => pri_positions
        ,sec_sclk  => adc_sclk
        ,sec_cs_n  => adc_cs_n
        ,sec_sdo   => adc_sdo
        ,sec_mux   => adc_mux
        ,pri_sclk  => adc_pri_sclk
        ,pri_cs_n  => adc_pri_cs_n
        ,pri_sdo   => adc_pri_sdo
        ,pri_mux   => adc_pri_mux
        ,sdm_results => sdm_results
        ,sdm_means   => sdm_means
        ,sdm_sample  => output_sample
        ,sdm_marker  => output_leg1.high
        ,sdm_raw_bits => sdm_raw_bits
        ,sdm_period_start => output_period_start
        ,sdm_midpoint     => sdm_midpoint
        ,sdm_sampled => sdm_sampled
        ,measurements       => measurements
        ,measurements_ready => measurements_ready
        ,sdm_clock => sdm_clock
        ,sdm_data  => sdm_data
    );
    sdm_data <= (grid_inu_sdm_data, output_inu_sdm_data, dab_sdm_data);
------------------------------------------------------------------------
    -- every measurement scaled to fixed point as it arrives (registers 900..)
    scaler_inputs : for c in 0 to scaler_channels - 1 generate
        scaler_raw(c)   <= measurements(measurement_of(c));
        scaler_ready(c) <= measurements_ready(measurement_of(c));
    end generate;

    u_scaler : entity work.measurement_scaler
    generic map(g_base_address => scaler_registers.base, g_channels => scaler_channels)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_scaler
        ,raw            => scaler_raw
        ,ready          => scaler_ready
        ,scaled         => scaled
        ,scaled_ready   => scaled_ready
        ,scaled_channel => scaled_channel
    );

    u_dhb_control : entity work.dhb_voltage_controller
    generic map(g_base_address => dhb_control_registers.base, g_primary_channel => scaled_vdc_in, g_secondary_channel => scaled_vdc_out)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_dhb_control
        ,scaled         => scaled
        ,scaled_ready   => scaled_ready
        ,scaled_channel => scaled_channel
        ,run            => dhb_running
        ,phase          => dhb_phase_command
        ,secondary_voltage => dhb_secondary_filtered
    );

    u_dhb_protection : entity work.dhb_protection
    generic map(g_base_address => dhb_protection_registers.base, g_current_channel => scaled_i_dab, g_output_current_channel => scaled_iac_out,
                g_primary_channel => scaled_vdc_in, g_secondary_channel => scaled_vdc_out)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_protection
        ,scaled         => scaled
        ,scaled_ready   => scaled_ready
        ,scaled_channel => scaled_channel
        ,trip           => dhb_trip
        ,clear_in       => seq_clear_trip
    );
------------------------------------------------------------------------
    u_gate_power : entity work.gate_power
    generic map(g_base_address => gate_power_registers.base)
    port map(
        clock    => clock
        ,bus_in  => bus_to_slaves
        ,bus_out => bus_from_gate_power
        ,pwm     => gate_power_pwm
        ,force_on => seq_gates_on
        ,all_on   => gates_all_on
    );

    u_dhb_test : entity work.dhb_test
    generic map(g_base_address => dhb_test_registers.base)
    port map(
        clock          => clock
        ,bus_in        => bus_to_slaves
        ,bus_out       => bus_from_dhb
        ,probe         => dhb_probe
        ,phase         => dhb_phase_command
        ,trip          => dhb_trip
        ,bridge_running => dhb_running
        ,hold          => seq_dhb_hold or output_active
        ,stop_in       => panel_stop_dhb
        ,start_in      => seq_dhb_start
        ,primary_voltage   => pri_positions(1)   -- vdc_in
        ,secondary_voltage => sec_positions(0)   -- vdc_out, the same scaling
        ,dhb_clock     => clock_200    -- 150 kHz, 100 ns dead time
        ,primary_gates   => dhb_primary_gates
        ,secondary_gates => dhb_secondary_gates
    );

    u_output_test : entity work.output_bridge_test
    generic map(g_base_address => output_bridge_registers.base)
    port map(
        clock    => clock
        ,bus_in  => bus_to_slaves
        ,bus_out => bus_from_output
        ,allowed => dhb_running
        ,trip    => dhb_trip
        ,dc_voltage => dhb_secondary_filtered
        ,leg1    => output_leg1
        ,leg2    => output_leg2
        ,sample  => output_sample
        ,running_out       => output_running
        ,applied_reference => output_reference
        ,closed_loop_out   => closed_loop
        ,active_out        => output_active
        ,voltage_reference => square_reference
        ,period_start_out  => output_period_start
        ,control_u         => control_u
        ,control_ready     => control_ready
        ,waveform_ref      => waveform_ref
        ,waveform_finished => waveform_finished
        ,waveform_start    => waveform_start
        ,waveform_step     => waveform_step
        ,probe   => output_probe
        ,stop_in => panel_stop or seq_output_stop
        ,arm_in  => seq_output_arm
    );

    u_input_boost : entity work.input_boost_control
    generic map(g_base_address => input_boost_registers.base)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_boost
        ,scaled         => scaled
        ,scaled_ready   => scaled_ready
        ,scaled_channel => scaled_channel
        ,trip           => dhb_trip
        ,inhibit        => boost_inhibit
        ,running_out    => boost_running
        ,start_in       => seq_boost_start
        ,at_reference   => boost_at_reference
        ,leg1           => boost_leg1
        ,leg2           => boost_leg2
        ,request        => boost_request
        ,reset          => boost_reset
        ,v_sum          => boost_v_sum
        ,v_count        => boost_count
        ,v_ref          => boost_v_ref
        ,ramp           => boost_ramp
        ,d_half         => boost_d_half
        ,kp             => boost_kp
        ,ki             => boost_ki
        ,alpha          => boost_alpha
        ,ready          => boost_ready
        ,duty_in        => boost_duty
        ,on_half        => boost_on_half
        ,target_in      => boost_target
        ,v_mean_in      => boost_v
        ,probe          => boost_probe
    );

    u_lcd : entity work.lcd_display
    generic map(g_base_address => lcd_registers.base, g_buttons_address => lcd_button_registers.base)
    port map(
        clock      => clock
        ,bus_in    => bus_to_slaves
        ,bus_out   => bus_from_lcd
        ,lcd_cs    => lcd_cs
        ,lcd_reset => lcd_reset
        ,lcd_dc    => lcd_dc
        ,lcd_sck   => lcd_sck
        ,lcd_mosi  => lcd_mosi
        ,lcd_led   => lcd_led
    );

    -- the commit this image was built from (build_info_pkg, written by fpga/tz100_soc/build.sh), register 1335:
    -- bits 27..0 its hash's first 7 hex digits, bit 31 the tree had changes
    process(clock)
    begin
        if rising_edge(clock) then
            init_bus(bus_from_version);
            connect_read_only_data_to_address(bus_to_slaves, bus_from_version, version_register,
                std_logic_vector(to_unsigned(build_git_dirty * 8, 4)) & std_logic_vector(to_unsigned(build_git_hash, 28)));
            -- register 1336, the capabilities: bit 0 the transmit checksum inserter in the top level's Ethernet path
            connect_read_only_data_to_address(bus_to_slaves, bus_from_version, capability_register, x"00000001");
            -- 1337 RW the index of a diagnostic counter (0..5), 1338 R its value
            connect_data_to_address(bus_to_slaves, bus_from_version, version_register + 2, diagnostic_index);
            connect_read_only_data_to_address(bus_to_slaves, bus_from_version, version_register + 3, diagnostic_word);
            case diagnostic_index mod 6 is
                when 0 => diagnostic_word <= diagnostics(31 downto 0);
                when 1 => diagnostic_word <= diagnostics(63 downto 32);
                when 2 => diagnostic_word <= diagnostics(95 downto 64);
                when 3 => diagnostic_word <= diagnostics(127 downto 96);
                when 4 => diagnostic_word <= diagnostics(159 downto 128);
                when others => diagnostic_word <= diagnostics(191 downto 160);
            end case;
        end if;
    end process;

    u_touch : entity work.touch_reader
    generic map(g_base_address => touch_registers.base)
    port map(
        clock    => clock
        ,bus_in  => bus_to_slaves
        ,bus_out => bus_from_touch
        ,t_cs    => touch_cs
        ,t_clk   => touch_clk
        ,t_din   => touch_din
        ,t_dout  => touch_dout
        ,stop_out => touch_stop
    );

    u_sequencer : entity work.supply_sequencer
    generic map(g_base_address => sequencer_registers.base)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_sequencer
        ,trip           => dhb_trip
        ,gates_all_on   => gates_all_on
        ,boost_running  => boost_running
        ,boost_at_reference => boost_at_reference
        ,dhb_running    => dhb_running
        ,output_running => output_running
        ,output_active  => output_active
        ,stop_in        => touch_stop
        ,gates_on       => seq_gates_on
        ,clear_trip     => seq_clear_trip
        ,boost_start    => seq_boost_start
        ,dhb_start      => seq_dhb_start
        ,dhb_hold       => seq_dhb_hold
        ,output_arm     => seq_output_arm
        ,output_stop    => seq_output_stop
        ,stop_out       => seq_stop
    );
    panel_stop <= touch_stop or seq_stop;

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
    boost_inhibit <= panel_stopping;
    input_leg1  <= boost_leg1;
    input_leg2  <= boost_leg2;
    input_probe <= boost_probe;

    u_waveform : entity work.waveform_player
    generic map(g_base_address => waveform_registers.base, g_points => 512)
    port map(
        clock     => clock
        ,bus_in   => bus_to_slaves
        ,bus_out  => bus_from_waveform
        ,start    => waveform_start
        ,step     => waveform_step
        ,running  => closed_loop
        ,v_ref    => waveform_ref
        ,finished => waveform_finished
    );

    u_output_control : entity work.output_control_processor
    generic map(g_observer_address => observer_registers.base, g_control_address => output_control_registers.base,
                g_current_channel => scaled_iac_out_sampled, g_voltage_channel => scaled_vfilt_out)
    port map(
        clock           => clock
        ,bus_in         => bus_to_slaves
        ,bus_out        => bus_from_output_control
        ,scaled         => scaled
        ,scaled_ready   => scaled_ready
        ,scaled_channel => scaled_channel
        ,run            => output_running
        ,u              => output_reference
        ,closed_loop    => closed_loop
        ,v_ref          => square_reference
        ,period_start   => output_period_start
        ,u_ref          => control_u
        ,ready          => control_ready
        ,observer_probes => observer_probes
        ,control_probes  => control_probes
        ,boost_request   => boost_request
        ,boost_reset     => boost_reset
        ,boost_v_sum     => boost_v_sum
        ,boost_count     => boost_count
        ,boost_v_ref     => boost_v_ref
        ,boost_ramp      => boost_ramp
        ,boost_d_half    => boost_d_half
        ,boost_kp        => boost_kp
        ,boost_ki        => boost_ki
        ,boost_alpha     => boost_alpha
        ,boost_ready     => boost_ready
        ,boost_duty      => boost_duty
        ,boost_on_half   => boost_on_half
        ,boost_target    => boost_target
        ,boost_v         => boost_v
    );
    output_inu_leg1_hi     <= output_leg1.high;
    output_inu_leg1_low    <= output_leg1.low;
    output_inu_leg2_hi     <= output_leg2.high;
    output_inu_leg2_low    <= output_leg2.low;

    dab_primary_hi         <= dhb_primary_gates.high;
    dab_primary_low        <= dhb_primary_gates.low;
    dab_secondary_hi       <= dhb_secondary_gates.high;
    dab_secondary_low      <= dhb_secondary_gates.low;
    grid_inu_leg1_hi       <= input_leg1.high;
    grid_inu_leg1_low      <= input_leg1.low;
    grid_inu_leg2_hi       <= input_leg2.high;
    grid_inu_leg2_low      <= input_leg2.low;
    primary_bypass_relay   <= '0';
    secondary_bypass_relay <= '0';

    -- the J3 translators enabled once every gate drive has been driven (low) for 10 ms
    process(clock)
    begin
        if rising_edge(clock) then
            if enable_count < enable_delay then
                enable_count <= enable_count + 1;
            end if;
        end if;
    end process;
    outputs_enable <= '1' when enable_count = enable_delay else '0';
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
        ,cfg_CBSEL  => cfg_CBSEL
        ,cfg_ENA    => cfg_ENA
        ,cfg_CONFIG => cfg_CONFIG
        ,cfg_ERROR  => cfg_ERROR
    );
------------------------------------------------------------------------
end rtl;
