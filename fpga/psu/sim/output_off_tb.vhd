LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.supply_sequencer_pkg.all;
    use work.output_bridge_test_pkg.all;

-- The output off at every moment of the output's start, the supply sequencer with the output bridge itself: from the clock
-- after the output on, through the low sides held on, the relay closing and the bridge's first periods, in steps that fall
-- on another clock of the bridge's period each time. Each time the output ends, the relay opens, the sequencer is back
-- at idle with the DHB held on, and nothing switches after it. (A millisecond here 500 clocks.)
entity output_off_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of output_off_tb is
    constant clock_period : time := 8 ns;
    constant sequencer    : natural := 1340;
    constant bridge       : natural := 1140;
    constant ms_clocks    : natural := 500;
    constant sim_ms       : time := ms_clocks * clock_period;
    signal clock              : std_logic := '0';
    signal simulation_counter : natural := 0;

    signal bus_in  : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_out_sequencer, bus_out_bridge : fpga_interconnect_record := init_fpga_interconnect;
    signal sequencer_in  : supply_sequencer_in_record := supply_sequencer_in_init;
    signal sequencer_out : supply_sequencer_out_record;
    signal test_in       : output_bridge_test_in_record := output_bridge_test_in_init;
    signal test_out      : output_bridge_test_out_record;
    signal leg1, leg2    : dhb_leg_gates;
    signal held, quiet, control_ready : boolean := false;
    signal boost_on, dhb_on : boolean := false;
    signal edges, runs   : natural := 0;
    signal without_relay, both_on, stopped : boolean := false;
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

        variable before, never, ran : natural := 0;
        variable asked, longest : time := 0 ns;
    begin
        test_runner_setup(runner, runner_cfg);
        write(sequencer + 1, 1);
        write(sequencer + 4, 0);
        write(sequencer + 8, 5);
        write(bridge + 7, 2);                -- closed loop, until it is stopped
        write(bridge + 4, 0);
        write(sequencer, 1);
        wait until rising_edge(clock) and sequencer_out.dhb.hold and dhb_on for 200 * sim_ms;
        wait for 5 * sim_ms;
        check(dhb_on and boost_on, "idle");

        for k in 0 to 60 loop
            before := runs;
            write(sequencer, 8);
            wait for (k * 337) * clock_period;     -- to 40 ms after
            write(sequencer, 16);
            -- (a running closed loop is brought down first: 5 ms at 0 V)
            asked := now;
            wait until rising_edge(clock) and not test_out.active for 8 ms;
            longest := maximum(longest, now - asked);
            wait for 3 * sim_ms;
            check(not test_out.active and not test_out.running, "off: " & integer'image(k));
            check(not sequencer_out.output_relay and not held, "the relay open: " & integer'image(k));
            check(dhb_on and boost_on and sequencer_out.dhb.hold and not stopped, "the supply at idle: " & integer'image(k));
            if runs = before then
                never := never + 1;
            else
                ran := ran + 1;
            end if;
            before := edges;
            wait for 15 * sim_ms;
            check_equal(edges, before, "nothing switches after it: " & integer'image(k));
        end loop;
        info(integer'image(never) & " never ran, " & integer'image(ran) & " ran and were stopped, the longest in " & time'image(longest));
        check(never > 20 and ran > 5, "before the bridge ran and after");
        check(not without_relay, "never switching with the relay open");
        check(not both_on, "never both switches of a leg on");
        test_runner_cleanup(runner);
        wait;
    end process;

    -- the boost and the DHB, and no voltage over the relay 20 ms after the bridge
    model : process(clock)
        variable count : natural := 0;
        variable high, high_before, running_before : boolean := false;
    begin
        if rising_edge(clock) then
            simulation_counter <= simulation_counter + 1;
            control_ready <= test_out.period_start;
            if sequencer_out.boost.start then boost_on <= true; end if;
            if sequencer_out.dhb.start then dhb_on <= true; end if;
            if sequencer_out.stop then
                boost_on <= false;
                dhb_on   <= false;
                stopped  <= true;
            end if;
            count := 0 when test_out.running else minimum(count + 1, 20 * ms_clocks);
            quiet <= count = 20 * ms_clocks;

            high := (test_out.leg1.high or test_out.leg1.low or test_out.leg2.high or test_out.leg2.low) = '1';
            if high and not high_before then
                edges <= edges + 1;
            end if;
            high_before := high;
            if high and not sequencer_out.output_relay and test_out.running then
                without_relay <= true;
            end if;
            if test_out.running and not running_before then
                runs <= runs + 1;
            end if;
            running_before := test_out.running;
            if (leg1.high and leg1.low) = '1' or (leg2.high and leg2.low) = '1' then
                both_on <= true;
            end if;
        end if;
    end process;

    -- as psu_core connects them
    sequencer_in <= (trip => false, gates_all_on => true, boost => (running => boost_on, at_reference => boost_on), dhb => (running => dhb_on),
                     output => (running => test_out.running, active => test_out.active,
                                relay_quiet => quiet, filter_quiet => quiet, discharge_at_zero => test_out.discharge_at_zero),
                     secondary_voltage => to_fixed(130.0), stop => false);
    test_in <= (allowed => (dhb_on and sequencer_out.output_allowed) or sequencer_out.output.discharge, trip => false,
                dc_voltage => to_fixed(130.0), control_u => fixed_zero, control_ready => control_ready,
                waveform_ref => fixed_zero, waveform_finished => false,
                stop => sequencer_out.stop or sequencer_out.output.stop, arm => sequencer_out.output.arm,
                discharge => sequencer_out.output.discharge, filter_voltage => fixed_zero);

    u_sequencer : entity work.supply_sequencer
    generic map(g_base_address => sequencer, g_clocks_a_ms => ms_clocks)
    port map(clock, bus_in, bus_out_sequencer, sequencer_in, sequencer_out);

    u_bridge : entity work.output_bridge_test
    port map(clock => clock, bus_in => bus_in, bus_out => bus_out_bridge, test_in => test_in, test_out => test_out);

    u_low_hold : entity work.output_low_hold
    port map(clock => clock, leg1_in => test_out.leg1, leg2_in => test_out.leg2, hold => sequencer_out.output.hold_low,
             trip => false, leg1_out => leg1, leg2_out => leg2, held => held);

end vunit_simulation;
