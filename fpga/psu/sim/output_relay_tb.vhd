LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.output_bridge_test_pkg.all;
    use work.supply_sequencer_pkg.all;

-- The output relay with the design's own supply_sequencer, relay_guard and output_bridge_test, connected as psu_core connects them:
-- runs armed at the output bridge's own registers with the DHB up, in open loop (ended by its periods), in closed
-- loop (stopped: brought down over 5 ms) and in closed loop ended by a trip that leaves 60 V in the output filter: the
-- next arm is given up, and one with the filter empty again runs. The sequencer's ms are 0.1 ms long and
-- the relay's time 20 of them.
--
-- Checked on every clock: no gate high unless the relay has been closed that long; the relay open within a few clocks
-- of the output's end, never closed on a voltage or with the bridge on, never opened with a gate high but at the trip; and each run did switch.
entity output_relay_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of output_relay_tb is

    constant clock_period : time := 8 ns;
    constant sequencer    : natural := 1340;
    constant bridge       : natural := 1140;
    constant ms_clocks    : natural := 12500;
    constant relay_ms     : natural := 20;

    signal clock              : std_logic := '0';
    signal simulation_counter : natural := 0;
    signal bus_in, bus_out_sequencer, bus_out_bridge : fpga_interconnect_record := init_fpga_interconnect;
    signal sequencer_in  : supply_sequencer_in_record := supply_sequencer_in_init;
    signal sequencer_out : supply_sequencer_out_record;
    signal test_in  : output_bridge_test_in_record := output_bridge_test_in_init;
    signal test_out : output_bridge_test_out_record;

    signal dhb_running, trip   : boolean := false;
    signal control_ready       : boolean := false;
    signal closed_clocks       : natural := 0;       -- the relay closed for so long
    signal least_closed        : natural := natural'high;
    signal gates_without_relay, open_too_late : boolean := false;
    signal runs, edges         : natural := 0;
    signal filter_volts        : real := 0.0;        -- 60 V with the bridge on; a trip leaves it there
    signal emptied             : boolean := false;
    signal filter, terminal    : signed(31 downto 0) := (others => '0');
    signal reading             : std_logic := '0';
    signal relay_quiet, filter_quiet, closed_on_voltage : boolean := false;
    signal leg1, leg2          : dhb_leg_gates;     -- at the pins
    signal held, held_wrongly, both_on, gates_differ : boolean := false;
    signal holds               : natural := 0;
    signal bus_out_guard       : fpga_interconnect_record;

begin

    clock <= not clock after clock_period / 2;

    main : process
        procedure write(address, data : natural) is
        begin
            wait until rising_edge(clock);
            write_data_to_address(bus_in, address, std_logic_vector(to_unsigned(data, 32)));
            wait until rising_edge(clock);
            init_bus(bus_in);
        end procedure;

        procedure run_seen(expected : natural) is
        begin
            wait until rising_edge(clock) and test_out.running for 8 ms;
            check(test_out.running and sequencer_out.output_relay, "running with the relay closed");
            check_equal(runs, expected - 1, "the runs before");
        end procedure;

        procedure ended(what : string) is
            variable before : natural;
        begin
            wait until rising_edge(clock) and not test_out.active for 10 ms;
            check(not test_out.active, what & ": the output off");
            wait for 10 * clock_period;
            check(not sequencer_out.output_relay, what & ": the relay open");
            before := edges;
            wait for 1 ms;
            check_equal(edges, before, what & ": nothing switches");
        end procedure;
    begin
        test_runner_setup(runner, runner_cfg);
        write(sequencer + 8, relay_ms);
        dhb_running <= true;

        -- open loop, 40 periods
        write(bridge + 4, 40);
        write(bridge, 1);
        run_seen(1);
        ended("open loop");
        -- closed loop, stopped
        write(bridge + 7, 2);
        write(bridge + 4, 0);
        write(bridge, 1);
        run_seen(2);
        wait for 1 ms;
        write(bridge, 2);
        wait for 1 ms;
        check(test_out.running and sequencer_out.output_relay, "brought down with the relay closed");
        ended("closed loop");
        -- closed loop, a trip
        write(bridge, 1);
        run_seen(3);
        wait for 1 ms;
        trip <= true;
        wait for 5 * clock_period;
        check(not test_out.running and not sequencer_out.output_relay, "a trip: both off at once");
        ended("a trip");

        -- the filter at 60 V: the next arm given up after 500 of its ms, the relay open all the time
        trip <= false;
        write(bridge, 1);
        wait for 49 ms;
        check(test_out.active and not test_out.running and not sequencer_out.output_relay, "armed, waiting for no voltage");
        wait for 2 ms;
        check(not test_out.active and not sequencer_out.output_relay, "given up: disarmed");
        check_equal(runs, 3, "no run");
        emptied <= true;
        wait for 1 ms;
        write(bridge, 1);
        run_seen(4);
        write(bridge, 2);
        ended("the filter empty again");

        check_equal(runs, 4, "four runs");
        check(not closed_on_voltage, "the relay never closed on a voltage");
        check_equal(holds, 4, "the low sides held on before each run, not with the filter charged");
        check(not held_wrongly, "never with a voltage in the filter or the bridge on");
        check(not both_on, "never both switches of a leg on");
        check(not gates_differ, "the bridge's gates at the pins, a clock late");
        check(edges > 100, "the bridge switched: " & integer'image(edges) & " edges");
        check(not gates_without_relay, "no gate high before the relay's time");
        check(not open_too_late, "the relay open when the output is off");
        info("the relay closed at least " & integer'image(least_closed) & " clocks before a gate, " &
             integer'image(relay_ms * ms_clocks) & " asked");
        check(least_closed >= relay_ms * ms_clocks, "for its whole time");
        test_runner_cleanup(runner);
        wait;
    end process;

    u_sequencer : entity work.supply_sequencer
    generic map(g_base_address => sequencer, g_clocks_a_ms => ms_clocks)
    port map(clock, bus_in, bus_out_sequencer, sequencer_in, sequencer_out);

    u_bridge : entity work.output_bridge_test
    port map(clock => clock, bus_in => bus_in, bus_out => bus_out_bridge, test_in => test_in, test_out => test_out);

    u_guard : entity work.relay_guard
    generic map(g_base_address => 1350, g_clocks_a_ms => ms_clocks)
    port map(clock => clock, bus_in => bus_in, bus_out => bus_out_guard, bridge_running => test_out.running,
             filter => filter, filter_ready => reading, terminal => terminal, terminal_ready => reading, quiet => relay_quiet,
             filter_quiet => filter_quiet);

    u_low_hold : entity work.output_low_hold
    port map(clock => clock, leg1_in => test_out.leg1, leg2_in => test_out.leg2, hold => sequencer_out.output.hold_low,
             trip => trip, leg1_out => leg1, leg2_out => leg2, held => held);

    -- the output filter, the terminal behind the relay, and the board ADC's readings of both, 100 clocks apart
    readings : process(clock)
        variable count : natural := 0;
        variable relay_before, tripped, held_before : boolean := false;
        variable leg1_before, leg2_before : dhb_leg_gates := dhb_leg_gates_off;
    begin
        if rising_edge(clock) then
            if test_out.running then
                filter_volts <= 60.0;
            elsif (not trip and not tripped) or emptied then
                filter_volts <= 0.0;
            end if;
            tripped := tripped or trip;
            count   := (count + 1) mod 100;
            reading <= '1' when count = 0 else '0';
            filter   <= to_signed(8153 - integer(16.3 * filter_volts), 32);
            -- (behind the open relay -10 V from a scope's ground on ACOUT2, but with the low sides held on)
            terminal <= to_signed(8138 + integer(16.8 * filter_volts), 32) when sequencer_out.output_relay else
                        to_signed(8138, 32) when held else to_signed(8138 - 168, 32);
            if held and not held_before then
                holds <= holds + 1;
            end if;
            held_before := held;
            if held and (filter_volts /= 0.0 or test_out.running) then
                held_wrongly <= true;
            end if;
            if (leg1.high and leg1.low) = '1' or (leg2.high and leg2.low) = '1' then
                both_on <= true;
            end if;
            if test_out.running and not trip and (leg1 /= leg1_before or leg2 /= leg2_before) then
                gates_differ <= true;
            end if;
            leg1_before := test_out.leg1;
            leg2_before := test_out.leg2;
            if sequencer_out.output_relay and not relay_before and (filter_volts /= 0.0 or test_out.running) then
                closed_on_voltage <= true;
            end if;
            relay_before := sequencer_out.output_relay;
        end if;
    end process;

    -- as psu_core connects them
    sequencer_in <= (trip => trip, gates_all_on => true, boost => (others => true), dhb => (running => dhb_running),
                     output => (running => test_out.running, active => test_out.active,
                                relay_quiet => relay_quiet, filter_quiet => filter_quiet, discharge_at_zero => test_out.discharge_at_zero),
                     secondary_voltage => to_fixed(130.0), stop => false);
    test_in <= (allowed => (dhb_running and sequencer_out.output_allowed) or sequencer_out.output.discharge, trip => trip,
                dc_voltage => to_fixed(130.0), control_u => fixed_zero, control_ready => control_ready,
                waveform_ref => fixed_zero, waveform_finished => false,
                stop => sequencer_out.stop or sequencer_out.output.stop, arm => sequencer_out.output.arm,
                discharge => sequencer_out.output.discharge, filter_voltage => fixed_zero);

    watch : process(clock)
        variable gate_high, gate_before, running_before : boolean := false;
        variable off_clocks : natural := 0;
    begin
        if rising_edge(clock) then
            simulation_counter <= simulation_counter + 1;
            control_ready <= test_out.period_start;
            closed_clocks <= closed_clocks + 1 when sequencer_out.output_relay else 0;
            gate_high := (test_out.leg1.high or test_out.leg1.low or test_out.leg2.high or test_out.leg2.low) = '1';
            if gate_high and closed_clocks = 0 and not trip then
                gates_without_relay <= true;
            end if;
            if gate_high and not gate_before then
                edges <= edges + 1;
            end if;
            if test_out.running and not running_before then
                runs         <= runs + 1;
                least_closed <= minimum(least_closed, closed_clocks);
            end if;
            off_clocks := 0 when test_out.active else off_clocks + 1;
            if off_clocks > 3 and sequencer_out.output_relay then
                open_too_late <= true;
            end if;
            gate_before    := gate_high;
            running_before := test_out.running;
        end if;
    end process;

end vunit_simulation;
