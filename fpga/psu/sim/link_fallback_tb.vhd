library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library vunit_lib;
    context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.scope_pkg.all;
    use work.board_adc_pkg.all;
    use work.full_bridge_pkg.all;
    use work.fixed_format_pkg.all;
    use work.measurement_scaler_pkg.all;
    use work.dhb_protection_pkg.all;

-- The secondary DC link's synchronous readings beside the running output bridge, with the design's own parts:
-- full_bridge at 40 kHz, the DHB's gate at 160 kHz locked to it, link_sync, board_adc on an ADS7056 model,
-- link_reading and dhb_protection (150 V, 8 readings in a row, as on the card).
--
-- The link is at 130 V. The ADC reads it off by 27 V * exp(-t / 1.2 us) after each edge of the output's gates:
-- the bench's largest errors by the time from the edge (2026-12-10: 17 V in the first microsecond, 8 at 1 .. 2,
-- 2.8 at 2 .. 3, 1.5 at 3 .. 4), all taken upwards, the protection's worst. The free running reading is taken as
-- 157 V throughout, the most it read on the bench for 13 readings on end (2026-12-15), so the protection trips
-- if the fallback hands it on for 8.
--
--   sweep     - every duty from 0.05 to 0.95 at g_gate_offset, 500 us each: the
--               conversions in the last 300 us, and the error of the readings handed on
--   held_duty - one duty for 3 ms: g_expect_trip tells whether the protection is to trip (the link never
--               leaves 130 V, so it should not)
entity link_fallback_tb is
    generic (
        runner_cfg     : string;
        g_duty         : real := 0.5;
        g_gate_offset  : natural := 0;       -- the DHB's gate after the bridge's period start, 5 ns clocks
        g_expect_trip  : boolean := false;
        g_expect_blocked : boolean := false;  -- sweep: places without any conversion are expected
        g_patience     : natural := 6250;    -- link_sync's register 8; 0: one place and the whole blanking, as before it
        g_delay        : natural := 337;     -- link_sync's register 1
        g_error_above  : real := 0.0;        -- V: held_duty's largest error is to be more (the bench's fault shown)
        g_max_error    : real := 5.0         -- V, the readings handed on
    );
end;

architecture vunit_simulation of link_fallback_tb is

    constant sync_base : natural := 1420;
    constant volts_to_counts : real := 16.857480;        -- the card's link channels
    constant dwell : natural := 62500;                   -- 500 us: the last 300 us measured
    constant duties : natural := 91;

    signal clock, adc_clock : std_logic := '0';
    signal simulation_counter : natural := 0;
    signal bus_in, bus_from_sync, bus_from_adc, bus_from_protection : fpga_interconnect_record := init_fpga_interconnect;

    signal bridge_in  : full_bridge_in_record := (enable => false, period => 3125, duty => to_fixed(0.5),
                                                  deadtime => 13, mid_delay => 170);
    signal bridge_out : full_bridge_out_record;
    signal output_gates, output_gates_before : std_logic_vector(1 downto 0) := "00";

    signal period_toggle : std_logic := '0';
    signal toggle_sync   : std_logic_vector(2 downto 0) := "000";
    signal gate_offset   : natural := 0;
    signal gate_count    : natural := 0;
    signal gate, gate_1, gate_2 : std_logic := '0';

    signal request, request_secondary, enabled, blank : boolean;
    signal recent_clocks : natural range 0 to 2**20-1;
    signal made : std_logic_vector(1 downto 0) := "00";

    signal adc_in  : board_adc_in_record := board_adc_in_init;
    signal adc_out : board_adc_out_record;
    signal sdo, model_cs_n : std_logic;
    signal is_calibrated : boolean;
    signal frames : natural;
    signal edge_at : time := 0 ns;
    signal value : natural range 0 to 16383 := 0;
    signal taken_at, taken_edge_at : time := 0 ns;     -- the last frame on the link's position, and the edge before it

    signal sync_value, link_value : signed(31 downto 0);
    signal free_value : signed(31 downto 0);
    signal free_new, sync_used : boolean;
    signal link_ready : std_logic;
    signal scaled : scaled_measurements_record(values(0 to 20)) :=
        (values => (others => fixed_zero), ready => false, channel => 0);
    signal protection_out : dhb_protection_out_record;

    -- what is measured
    signal conversions, gap, worst_gap : natural := 0;
    signal worst_error : real := 0.0;
    signal measuring : boolean := false;
    signal blocked, places : natural := 0;
    signal sweep_done : boolean := false;
    signal free_handed_on : natural := 0;
    signal worst_place_gap : natural := 0;
    signal total_worst_error : real := 0.0;

begin

    clock     <= not clock after 4 ns;
    adc_clock <= not adc_clock after 2.5 ns;

    simtime : process
    begin
        test_runner_setup(runner, runner_cfg);
        if run("sweep") then
            wait until sweep_done;
            info(integer'image(blocked) & " of " & integer'image(places) & " places without a conversion; the longest gap "
                 & integer'image(worst_place_gap / 125) & " us; the largest error handed on "
                 & integer'image(integer(total_worst_error * 10.0)) & " x 0.1 V");
            if g_expect_blocked then
                check(blocked > 0, "places without a conversion were expected");
            else
                check_equal(blocked, 0, "places without a conversion");
                check(total_worst_error < g_max_error, "the error of the readings handed on");
            end if;
        elsif run("held_duty") then
            wait for 3 ms;
            info("the longest gap " & integer'image(worst_gap / 125) & " us, free running readings handed on "
                 & integer'image(free_handed_on) & ", the largest error handed on "
                 & integer'image(integer(worst_error * 10.0)) & " x 0.1 V");
            check(protection_out.trip = g_expect_trip, "the overvoltage protection");
            if not g_expect_trip then
                check_equal(free_handed_on, 0, "free running readings handed on");
                check(worst_error < g_max_error, "the error of the readings handed on");
                check(worst_error >= g_error_above, "a larger error was expected");
            end if;
        end if;
        test_runner_cleanup(runner);
        wait;
    end process;

    stimulus : process(clock)
        variable index : natural;
        variable error_v : real;
    begin
        if rising_edge(clock) then
            simulation_counter <= simulation_counter + 1;
            init_bus(bus_in);
            case simulation_counter is
                when 10 => write_data_to_address(bus_in, 1120 + 1, std_logic_vector(to_fixed(150.0)));
                when 20 => write_data_to_address(bus_in, sync_base, x"00010201");
                when 30 => write_data_to_address(bus_in, sync_base + 8, std_logic_vector(to_unsigned(g_patience, 32)));
                when 40 => write_data_to_address(bus_in, sync_base + 1, std_logic_vector(to_unsigned(g_delay, 32)));
                when others => null;
            end case;

            bridge_in.enable <= simulation_counter > 2500;    -- 20 us: the ADC calibrated
            if running_test_case = "sweep" then
                index := simulation_counter / dwell;
                if index < duties then
                    bridge_in.duty <= to_fixed(0.05 + 0.9 * real(index) / real(duties - 1));
                    gate_offset    <= g_gate_offset;
                else
                    sweep_done <= true;
                end if;
                measuring <= simulation_counter mod dwell > 25000;
                if simulation_counter mod dwell = dwell - 1 and not sweep_done then
                    places <= places + 1;
                    if conversions = 0 then blocked <= blocked + 1; end if;
                    if worst_gap > worst_place_gap then worst_place_gap <= worst_gap; end if;
                    if conversions = 0 then
                        info("no conversion: duty " & integer'image(index * 10 + 50) & " / 1000, offset "
                             & integer'image(gate_offset));
                    end if;
                end if;
                if worst_error > total_worst_error then total_worst_error <= worst_error; end if;
            else
                bridge_in.duty <= to_fixed(g_duty);
                gate_offset    <= g_gate_offset;
                measuring      <= simulation_counter > 12500;
            end if;

            -- the conversions, the time without one, the readings handed on
            if not measuring then
                conversions <= 0; gap <= 0; worst_gap <= 0; worst_error <= 0.0;
            else
                gap <= gap + 1;
                if gap > worst_gap then worst_gap <= gap; end if;
                if adc_out.sync_b_is_new then
                    conversions <= conversions + 1; gap <= 0;
                end if;
                if link_ready = '1' then
                    if sync_used then
                        error_v := abs(real(to_integer(link_value)) / volts_to_counts - 130.0);
                        if error_v > worst_error then worst_error <= error_v; end if;
                        if error_v > g_max_error then
                            info("off by " & integer'image(integer(error_v * 10.0)) & " x 0.1 V: duty "
                                 & integer'image(simulation_counter / dwell * 10 + 50) & " / 1000, taken "
                                 & integer'image((taken_at - taken_edge_at) / 1 ns) & " ns after an edge");
                        end if;
                    else
                        free_handed_on <= free_handed_on + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------
    u_bridge : entity work.full_bridge
    port map(clock, bridge_in, bridge_out);
    output_gates <= bridge_out.leg2.high & bridge_out.leg1.high;

    -- the DHB's gate on its 200 MHz clock, four periods to the bridge's
    process(clock)
    begin
        if rising_edge(clock) then
            if bridge_out.period_start then period_toggle <= not period_toggle; end if;
        end if;
    end process;
    dhb_gate : process(adc_clock)
    begin
        if rising_edge(adc_clock) then
            toggle_sync <= toggle_sync(1 downto 0) & period_toggle;
            if toggle_sync(2) /= toggle_sync(1) then
                gate_count <= (1250 - gate_offset) mod 1250;
            elsif gate_count = 1249 then
                gate_count <= 0;
            else
                gate_count <= gate_count + 1;
            end if;
            if gate_count < 625 then gate <= '1'; else gate <= '0'; end if;
        end if;
    end process;
    process(clock)
    begin
        if rising_edge(clock) then gate_1 <= gate; gate_2 <= gate_1; end if;
    end process;

    ------------------------------------------------------------------
    u_link_sync : entity work.link_sync
    generic map(g_base_address => sync_base)
    port map(clock => clock, bus_in => bus_in, bus_out => bus_from_sync, gate => gate_2, request => request,
             request_secondary => request_secondary, enabled => enabled, output_gates => output_gates, blank => blank,
             recent_clocks => recent_clocks, made => made);

    adc_in <= (sdo => sdo, sync_request => bridge_out.adc_request and bridge_in.enable, sync_b_request => request_secondary,
               sync_b_blank => blank);
    u_adc : entity work.board_adc
    generic map(g_base_address => 700)
    port map(clock => clock, bus_in => bus_in, bus_out => bus_from_adc, adc_clock => adc_clock, adc_in => adc_in,
             adc_out => adc_out);
    made(1) <= '1' when adc_out.sync_b_is_new else '0';

    -- the link's reading at the instant the ADC takes it
    edges : process(output_gates)
    begin
        edge_at <= now;
    end process;
    sampling : process(adc_out.cs_n, adc_out.mux)
    begin
        if falling_edge(adc_out.cs_n) and adc_out.mux = "000" then
            taken_at <= now; taken_edge_at <= edge_at;
        end if;
        value <= integer((130.0 + 27.0 * exp(-real((now - edge_at) / 1 ns) / 1200.0)) * volts_to_counts);
    end process;
    -- the value a delta after the frame's start would be late for the model: its CS edge is a delta later
    u_model : entity work.ads7056_model
    port map(adc_out.sclk, model_cs_n, sdo, value, is_calibrated, frames);
    model_cs_n <= transport adc_out.cs_n after 1 ps;

    sync_value <= resize(signed('0' & adc_out.sync_b_result), 32);
    free_value <= to_signed(integer(157.0 * volts_to_counts), 32);
    free_new   <= adc_out.is_new and adc_out.new_position = 0;
    u_link_reading : entity work.link_reading
    port map(clock => clock, enabled => enabled, recent_clocks => recent_clocks, sync_value => sync_value,
             sync_new => adc_out.sync_b_is_new, free_value => free_value, free_new => free_new, value => link_value,
             ready => link_ready, sync_used => sync_used);

    scaling : process(clock)
    begin
        if rising_edge(clock) then
            scaled.ready   <= link_ready = '1';
            scaled.channel <= 0;
            if link_ready = '1' then
                scaled.values(0) <= to_fixed(real(to_integer(link_value)) / volts_to_counts);
            end if;
        end if;
    end process;
    u_protection : entity work.dhb_protection
    port map(clock => clock, bus_in => bus_in, bus_out => bus_from_protection, scaled => scaled,
             protection_out => protection_out);

    test_runner_watchdog(runner, 200 ms);
end vunit_simulation;
