library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.fixed_format_pkg.all;
    use work.output_bridge_test_pkg.all;

-- output_bridge_test (its registers driving output_bridge_driver) against output_bridge_test_reference (as it was
-- before the driver was taken out), side by side on the same inputs: random duties, voltages and modes (open
-- loop, voltage mode, closed loop with the square wave or the waveform), short runs, the watchdog with and without
-- kicks, arms and stops from the bus and from arm and stop, allowed and trip coming and going, the control's
-- references with their ready. Every output and every bus answer must be the same on every clock from 100 ns on.
entity output_bridge_test_equivalence_tb is
    generic(runner_cfg : string);
end entity output_bridge_test_equivalence_tb;

architecture sim of output_bridge_test_equivalence_tb is

    constant base : natural := 1140;

    signal clock : std_logic := '0';
    signal bus_in : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_out_new, bus_out_reference : fpga_interconnect_record;
    signal test_in : output_bridge_test_in_record := output_bridge_test_in_init;
    signal test_out_new, test_out_reference : output_bridge_test_out_record;

    signal allowed, trip, arm, stop, control_ready, finished : boolean := false;
    signal control_u, waveform_ref : fixed_number := fixed_zero;
    signal dc_voltage : fixed_number := to_fixed(100.0);
    signal mismatches, running_clocks, closed_clocks, starts : natural := 0;
    signal done : boolean := false;

begin

    clock <= not clock after 4 ns;

    new_dut : entity work.output_bridge_test
    generic map(g_base_address => base)
    port map(clock, bus_in, bus_out_new, test_in, test_out_new);

    reference : entity work.output_bridge_test_reference
    generic map(g_base_address => base)
    port map(clock, bus_in, bus_out_reference, test_in, test_out_reference);

    test_in <= (allowed => allowed, trip => trip, dc_voltage => dc_voltage, control_u => control_u,
                control_ready => control_ready, waveform_ref => waveform_ref, waveform_finished => finished,
                stop => stop, arm => arm, discharge => false, filter_voltage => fixed_zero);

    -- the board ADC's and the currents' requests came after the reference was taken (it has none): left out
    compare : process(clock)
        variable new_out : output_bridge_test_out_record;
    begin
        if rising_edge(clock) and now > 100 ns then
            new_out := test_out_new;
            new_out.adc_request := test_out_reference.adc_request;
            new_out.mid_request := test_out_reference.mid_request;
            new_out.mid_is_middle := test_out_reference.mid_is_middle;
            new_out.mid_start_weight := test_out_reference.mid_start_weight;
            new_out.adc_after_edge := test_out_reference.adc_after_edge;
            new_out.adc_after_rising := test_out_reference.adc_after_rising;
            new_out.sync_offset_rising := test_out_reference.sync_offset_rising;
            new_out.sync_offset_falling := test_out_reference.sync_offset_falling;
            new_out.discharge_at_zero := test_out_reference.discharge_at_zero;
            new_out.timer_period_end := test_out_reference.timer_period_end;
            if new_out /= test_out_reference or bus_out_new /= bus_out_reference then
                mismatches <= mismatches + 1;
                if mismatches < 5 then
                    error("the outputs differ at " & time'image(now));
                end if;
            end if;
            if test_out_reference.running then
                running_clocks <= running_clocks + 1;
            end if;
            if test_out_reference.closed_loop then
                closed_clocks <= closed_clocks + 1;
            end if;
            if test_out_reference.period_start and test_out_reference.running then
                null;
            end if;
        end if;
    end process;

    -- the control's references: a strobe a microsecond into each period, some of the time
    control : process(clock)
        variable seed : unsigned(31 downto 0) := x"5bd1e995";
        variable count : natural := 0;
    begin
        if rising_edge(clock) then
            control_ready <= false;
            count := count + 1;
            if count = 3125 then
                count := 0;
                seed := seed xor shift_left(seed, 13);
                seed := seed xor shift_right(seed, 17);
                seed := seed xor shift_left(seed, 5);
                if seed(1 downto 0) /= "00" then
                    control_u     <= resize(signed(seed(31 downto 6)), 32);   -- about +-32 V
                    control_ready <= true;
                end if;
                waveform_ref <= resize(signed(seed(29 downto 4)), 32);
                finished     <= seed(15 downto 9) = "0000000";
            end if;
        end if;
    end process;

    main : process
        variable seed : unsigned(31 downto 0) := x"2545f491";
        impure function random return unsigned is
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
            return seed;
        end function;
        variable draw, value : unsigned(31 downto 0);

        procedure bus_write(offset : natural; data : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clock);
            write_data_to_address(bus_in, base + offset, data);
            wait until rising_edge(clock);
            init_bus(bus_in);
        end procedure;

        procedure bus_write(offset : natural; data : natural) is
        begin
            bus_write(offset, std_logic_vector(to_unsigned(data, 32)));
        end procedure;

        procedure bus_read(offset : natural) is
        begin
            wait until rising_edge(clock);
            request_data_from_address(bus_in, base + offset);
            wait until rising_edge(clock);
            init_bus(bus_in);
        end procedure;

        procedure pulse(signal p : out boolean) is
        begin
            wait until rising_edge(clock);
            p <= true;
            wait until rising_edge(clock);
            p <= false;
        end procedure;
    begin
        test_runner_setup(runner, runner_cfg);
        allowed <= true;
        while test_suite loop
            if run("random_runs") then
                bus_write(13, 0);   -- no watchdog to begin with
                for step in 1 to 2500 loop
                    draw  := random;
                    value := random;
                    case to_integer(draw(4 downto 0)) is
                        when 0 to 5   => bus_write(0, 1);                                              -- arm
                        when 6 | 7    => bus_write(0, 2);                                              -- stop
                        when 8        => pulse(arm);
                        when 9        => pulse(stop);
                        when 10       => bus_write(1, std_logic_vector(resize(value(20 downto 0), 32)));  -- duties 0..2
                        when 11       => bus_write(2, std_logic_vector(resize(value(20 downto 0), 32)));
                        when 12       => bus_write(3, to_integer(value(7 downto 0)));                  -- step
                        when 13 | 14  => bus_write(4, to_integer(value(8 downto 0)));                  -- total
                        when 15       => bus_write(5, to_integer(value(8 downto 0)));                  -- dead time
                        when 16 to 18 => bus_write(7, to_integer(value(2 downto 0)));                  -- mode
                        when 19       => bus_write(8, std_logic_vector(resize(signed(value(26 downto 0)), 32)));
                        when 20       => bus_write(9, std_logic_vector(resize(signed(value(26 downto 0)), 32)));
                        when 21       => bus_write(10, std_logic_vector(resize(value(25 downto 0), 32)));
                        when 22       => bus_write(11, to_integer(value(5 downto 0)));                 -- half cycle
                        when 23       => if value(1 downto 0) = "00" then bus_write(13, to_integer(value(3 downto 2)));
                                         else bus_write(13, 0); end if;                                -- watchdog
                        when 24       => bus_write(12, 0);                                             -- a kick
                        when 25       => allowed <= value(2 downto 0) /= "000";
                        when 26       => trip <= value(3 downto 0) = "0000";
                        when 27       => dc_voltage <= to_fixed(20.0) + resize(signed('0' & value(27 downto 0)), 32);
                        when others   => bus_read(to_integer(value(3 downto 0)) mod 14);   -- the reference's 0..13
                    end case;
                    wait for (to_integer(draw(15 downto 8)) + 1) * 200 ns;
                end loop;
                done <= true;
                info(integer'image(running_clocks) & " clocks running, " & integer'image(closed_clocks)
                     & " in closed loop");
                check_equal(mismatches, 0, "the outputs the same");
                check(running_clocks > 100000 and closed_clocks > 20000, "runs of both kinds happened");
            end if;
        end loop;
        test_runner_cleanup(runner);
    end process;
    test_runner_watchdog(runner, 2 sec);

end architecture sim;
