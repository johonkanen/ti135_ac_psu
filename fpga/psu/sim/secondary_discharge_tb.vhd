LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;
    use ieee.math_real.all;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.output_bridge_pkg.all;
    use work.output_bridge_test_pkg.all;
    use work.supply_sequencer_pkg.all;

-- The secondary DC link's discharge with the design's own supply_sequencer, relay_guard and output_bridge_test and a model of
-- the power stage: asked for from off, the output bridge switches at 40 kHz until its losses have the link under
-- 10 V.
--
-- The plant: the bench's fit of the output filter (0.873 mH with 0.83 ohm, 18.75 uF), its bridge switched by the
-- gates, the diodes in the dead time and with the gates off; the link's capacitor with the bridge's current and a
-- resistance for the switching's and the core's losses while the bridge switches. The link is 47 uF and that
-- resistance 220 ohm, far quicker than the card's (some 400 uF, its losses not measured), to have the discharge in
-- 30 ms; so nothing here tells how long the card's takes. The sequencer's ms are 0.1 ms long. Without the switching
-- nothing discharges the link. The load, on the output relay's far side, is 47 ohm.
--
-- Checked, with the filter empty and with 100 V left in it by a trip, either sign: the link discharged; the DHB's
-- and the boost's starts never given; the bridge's period 3125 clocks throughout; the inductor's current under
-- 3 A (the trip is at 5 A); the filter empty: the relay closed before the bridge starts and opened before it stops;
-- the filter charged: the relay open throughout, never closed on its voltage.
entity secondary_discharge_tb is
  generic (
      runner_cfg : string;
      g_filter   : real := 100.0;
      g_seconds  : real := 0.12
  );
end;

architecture vunit_simulation of secondary_discharge_tb is

    constant clock_period : time := 8 ns;
    constant dt           : real := 8.0e-9;
    constant sequencer    : natural := 1340;

    constant l       : real := 0.873e-3;
    constant r       : real := 0.83;
    constant c       : real := 18.75e-6;
    constant c_link  : real := 47.0e-6;
    constant r_loss  : real := 220.0;
    constant load    : real := 47.0;

    signal clock              : std_logic := '0';
    signal simtime            : real := 0.0;
    signal simulation_counter : natural := 0;

    signal bus_in, bus_out_sequencer, bus_out_bridge : fpga_interconnect_record := init_fpga_interconnect;
    signal sequencer_in  : supply_sequencer_in_record := supply_sequencer_in_init;
    signal sequencer_out : supply_sequencer_out_record;
    signal test_in  : output_bridge_test_in_record := output_bridge_test_in_init;
    signal test_out : output_bridge_test_out_record;

    -- the plant, for a wave window
    signal link      : real := 130.0;
    signal v_filter  : real := g_filter;
    signal i_l       : real := 0.0;
    signal gates_all_on : boolean := false;
    signal reading      : std_logic := '0';      -- the board ADC's, of both sides of the relay, 100 clocks apart
    signal relay_quiet, filter_quiet : boolean;
    signal bus_out_guard : fpga_interconnect_record;
    signal filter_counts, terminal_counts : signed(31 downto 0) := (others => '0');

    -- what was seen
    signal started, discharged, finished, wrong_start, both_on, relay_was_closed, relay_after_bridge : boolean := false;
    signal current_peak, relay_voltage : real := 0.0;
    signal t_start, t_end : real := 0.0;
    signal shortest, longest : natural := output_period_clocks;

begin

    clock <= not clock after clock_period / 2;

    simtime_process : process
    begin
        test_runner_setup(runner, runner_cfg);
        wait until finished or simtime > g_seconds;
        check(started, "the bridge started");
        check(finished, "the sequencer back at off in time, the link at " & to_string(link, 1) & " V");
        check(discharged and link < 10.0, "the link discharged: " & to_string(link, 1) & " V");
        info("the filter at " & to_string(g_filter, 0) & " V: 130 V to " & to_string(link, 1) & " V in " &
             to_string((t_end - t_start) * 1.0e3, 1) & " ms, the current's peak " & to_string(current_peak, 2) &
             " A, the relay closed on " & to_string(relay_voltage, 2) & " V");
        check(not wrong_start, "neither the DHB nor the boost started");
        check(not both_on, "never both switches of a leg on");
        check(current_peak < 3.0, "the inductor's current under 3 A: " & to_string(current_peak, 2));
        if abs g_filter < 5.0 then
            check(relay_was_closed and relay_voltage < 5.0, "the relay closed with the filter at 0 V: " & to_string(relay_voltage, 2));
        else
            check(not relay_was_closed, "the filter charged: the relay left open");
        end if;
        check(not relay_after_bridge, "the relay opened before the bridge stopped");
        check(shortest = output_period_clocks and longest = output_period_clocks,
              "a constant switching frequency: " & integer'image(shortest) & " to " & integer'image(longest) & " clocks");
        test_runner_cleanup(runner);
        wait;
    end process;

    u_sequencer : entity work.supply_sequencer
    generic map(g_base_address => sequencer, g_clocks_a_ms => 12500)
    port map(clock, bus_in, bus_out_sequencer, sequencer_in, sequencer_out);

    u_bridge : entity work.output_bridge_test
    port map(clock => clock, bus_in => bus_in, bus_out => bus_out_bridge, test_in => test_in, test_out => test_out);

    u_guard : entity work.relay_guard
    generic map(g_base_address => 1350, g_clocks_a_ms => 12500)
    port map(clock => clock, bus_in => bus_in, bus_out => bus_out_guard, bridge_running => test_out.running,
             filter => filter_counts, filter_ready => reading, terminal => terminal_counts, terminal_ready => reading,
             quiet => relay_quiet, filter_quiet => filter_quiet);

    -- as psu_core connects them
    sequencer_in <= (trip => false, gates_all_on => gates_all_on, boost => (others => false), dhb => (running => false),
                     output => (running => test_out.running, active => test_out.active,
                                relay_quiet => relay_quiet, filter_quiet => filter_quiet, discharge_at_zero => test_out.discharge_at_zero),
                     secondary_voltage => to_fixed(link), stop => false);
    test_in <= (allowed => sequencer_out.output.discharge, trip => false, dc_voltage => to_fixed(link),
                control_u => fixed_zero, control_ready => false, waveform_ref => fixed_zero, waveform_finished => false,
                stop => sequencer_out.stop or sequencer_out.output.stop, arm => sequencer_out.output.arm,
                discharge => sequencer_out.output.discharge, filter_voltage => to_fixed(v_filter));

    stimulus : process(clock)
        variable leg1, leg2, i_link, i_load : real := 0.0;
        variable i, v, vdc : real;
        variable since_period : natural := 0;
        variable counting, relay_before : boolean := false;

        -- a leg's voltage: its switch that is on, else the diode the current takes (`out_of` it)
        impure function leg_voltage(gates : dhb_leg_gates; out_of : real) return real is
        begin
            if gates.high = '1' then
                return vdc;
            elsif gates.low = '1' or out_of > 0.0 then
                return 0.0;
            elsif out_of < 0.0 then
                return vdc;
            end if;
            return vdc / 2.0;
        end function;
    begin
        if rising_edge(clock) then
            simulation_counter <= simulation_counter + 1;
            simtime <= simtime + dt;
            init_bus(bus_in);
            -- a settling of 5 "ms", then the discharge asked for
            if simulation_counter = 10 then
                write_data_to_address(bus_in, sequencer + 1, std_logic_vector(to_unsigned(5, 32)));
            elsif simulation_counter = 20 then
                write_data_to_address(bus_in, sequencer, std_logic_vector(to_unsigned(32, 32)));
            end if;
            gates_all_on <= sequencer_out.gates_on;
            reading         <= '1' when simulation_counter mod 100 = 0 else '0';
            filter_counts   <= to_signed(8153 - integer(16.327 * v_filter), 32);
            terminal_counts <= to_signed(8138 + integer(16.7636 * v_filter), 32) when sequencer_out.output_relay else to_signed(8138, 32);

            -- the plant
            i := i_l;  v := v_filter;  vdc := link;
            leg1 := leg_voltage(test_out.leg1, i);
            leg2 := leg_voltage(test_out.leg2, -i);
            if test_out.leg1 = dhb_leg_gates_off and test_out.leg2 = dhb_leg_gates_off and i = 0.0 then
                leg1 := v;  leg2 := 0.0;     -- off, no current: none begins
            end if;
            i_link := i * (leg1 - leg2) / realmax(vdc, 0.1);
            i_load := v / load when sequencer_out.output_relay else 0.0;
            i := i + dt * (leg1 - leg2 - r * i - v) / l;
            if not test_out.running and i * i_l < 0.0 then
                i := 0.0;                    -- the diodes let it go to zero only
            end if;
            i_l      <= i;
            v_filter <= v + dt * (i - i_load) / c;
            if test_out.running then
                i_link := i_link + vdc / r_loss;
            end if;
            link <= vdc - dt * i_link / c_link;

            -- what is seen
            if sequencer_out.output.hold_low or sequencer_out.dhb.start or sequencer_out.dhb.hold or sequencer_out.boost.start then
                wrong_start <= true;
            end if;
            if (test_out.leg1.high and test_out.leg1.low) = '1' or (test_out.leg2.high and test_out.leg2.low) = '1' then
                both_on <= true;
            end if;
            current_peak <= realmax(current_peak, abs i);
            if sequencer_out.output_relay and not relay_before then
                relay_was_closed <= true;
                relay_voltage    <= abs v;
            end if;
            if sequencer_out.output_relay and not test_out.running and started then
                relay_after_bridge <= true;
            end if;
            relay_before := sequencer_out.output_relay;

            since_period := since_period + 1;
            if test_out.period_start and test_out.running then
                if counting then
                    shortest <= minimum(shortest, since_period);
                    longest  <= maximum(longest, since_period);
                end if;
                counting     := true;
                since_period := 0;
            end if;
            if test_out.running and not started then
                started <= true;
                t_start <= simtime;
            end if;
            if started and link < 10.0 and not discharged then
                discharged <= true;
                t_end <= simtime;
            end if;
            finished <= started and not test_out.active and not sequencer_out.gates_on;
        end if;
    end process;

end vunit_simulation;
