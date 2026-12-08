library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.scope_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.dhb_test_pkg.all;

-- dhb_test (its registers driving dhb_driver) against dhb_test_reference (dhb_test as it was before the driver was
-- taken out), side by side on the same inputs: random register settings, starts and stops from the bus and from
-- start and stop, trips, hold, a moving phase, and a secondary DC link that wanders across the primary's so that
-- bursts end charged, time out or run. Every gate, the probe, bridge_running and every bus answer must be the
-- same on every clock of both domains from 100 ns on (before the first clocks the reference's outputs, ports
-- without an initial value, read 'U' in simulation where the new registers read '0', as both do on the FPGA). The bursts are short (g_max_periods) so that many happen.
entity dhb_test_equivalence_tb is
    generic(runner_cfg : string);
end entity dhb_test_equivalence_tb;

architecture sim of dhb_test_equivalence_tb is

    constant base        : natural := 780;
    constant max_periods : natural := 400;

    signal clock     : std_logic := '0';
    signal dhb_clock : std_logic := '0';
    signal bus_in    : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_out_new, bus_out_reference : fpga_interconnect_record;
    signal test_in   : dhb_test_in_record := dhb_test_in_init;
    signal test_out_new, test_out_reference : dhb_test_out_record;

    signal phase          : dhb_phase := 0;
    signal trip, hold     : boolean := false;
    signal start, stop    : boolean := false;
    signal secondary      : integer := 0;
    signal running_clocks, secondary_clocks, gate_mismatches, bus_mismatches : natural := 0;
    signal done           : boolean := false;

begin

    clock     <= not clock after 4 ns;
    dhb_clock <= not dhb_clock after 2.5 ns;

    new_dut : entity work.dhb_test
    generic map(g_base_address => base, g_max_periods => max_periods)
    port map(clock, bus_in, bus_out_new, dhb_clock, test_in, test_out_new);

    reference : entity work.dhb_test_reference
    generic map(g_base_address => base, g_max_periods => max_periods)
    port map(clock, bus_in, bus_out_reference, dhb_clock, test_in, test_out_reference);

    test_in <= (phase => phase, trip => trip,
                primary_voltage => std_logic_vector(to_unsigned(1600, 16)),
                secondary_voltage => std_logic_vector(to_unsigned(secondary, 16)),
                hold => hold, stop => stop, start => start, align => false);

    -- the gates in dhb_clock's domain
    compare_gates : process(dhb_clock)
    begin
        if rising_edge(dhb_clock) and now > 100 ns then
            if test_out_new.primary_gates /= test_out_reference.primary_gates
                or test_out_new.secondary_gates /= test_out_reference.secondary_gates
            then
                gate_mismatches <= gate_mismatches + 1;
                if gate_mismatches < 5 then
                    error("the gates differ at " & time'image(now));
                end if;
            end if;
            if test_out_reference.secondary_gates.high = '1' or test_out_reference.secondary_gates.low = '1' then
                secondary_clocks <= secondary_clocks + 1;
            end if;
        end if;
    end process;

    -- the rest in the clock's
    compare_rest : process(clock)
    begin
        if rising_edge(clock) and now > 100 ns then
            if test_out_new.probe /= test_out_reference.probe
                or test_out_new.bridge_running /= test_out_reference.bridge_running
                or bus_out_new /= bus_out_reference
            then
                bus_mismatches <= bus_mismatches + 1;
                if bus_mismatches < 5 then
                    error("the probe, bridge_running or the bus differ at " & time'image(now));
                end if;
            end if;
            if test_out_reference.bridge_running then
                running_clocks <= running_clocks + 1;
            end if;
        end if;
    end process;

    -- the secondary DC link's reading: a random walk between 0 and 1700 counts (the primary 1600)
    wander : process
        variable seed : unsigned(31 downto 0) := x"7f4a7c15";
        impure function random return unsigned is
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
            return seed;
        end function;
        variable draw : unsigned(31 downto 0);
    begin
        wait for 20 us;
        draw := random;
        secondary <= maximum(0, minimum(1700, secondary + to_integer(draw(7 downto 0)) - 120));
        if draw(31 downto 26) = "000000" then
            secondary <= to_integer(draw(10 downto 0)) mod 1700;
        end if;
        if done then
            wait;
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

        procedure bus_write(offset : natural; data : natural) is
        begin
            wait until rising_edge(clock);
            write_data_to_address(bus_in, base + offset, std_logic_vector(to_unsigned(data, 32)));
            wait until rising_edge(clock);
            init_bus(bus_in);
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
        while test_suite loop
            if run("random_runs") then
                bus_write(9, 0);      -- the starts at once (the reference has no alignment)
                for step in 1 to 1500 loop
                    draw  := random;
                    value := random;
                    case to_integer(draw(4 downto 0)) is
                        when 0 to 5   => bus_write(0, 1);                                         -- start
                        when 6        => bus_write(0, 2);                                         -- stop
                        when 7        => bus_write(0, 3);                                         -- both
                        when 8        => pulse(start);
                        when 9        => pulse(stop);
                        when 10 | 11  => bus_write(1, to_integer(value(9 downto 0)));             -- periods
                        when 12       => bus_write(2, to_integer(value(6 downto 0)));             -- pulse
                        when 13       => if value(0) = '1' then bus_write(4, 0);                  -- ramp
                                         else bus_write(4, to_integer(value(7 downto 1))); end if;
                        when 14 | 15  => bus_write(5, to_integer(value(10 downto 0)));            -- margin
                        when 16 to 18 => bus_write(6, to_integer(value(9 downto 0)) mod 600);     -- run time
                        when 19       => bus_write(7, to_integer(value(1 downto 0)));             -- inverted
                        when 20       => trip <= value(2 downto 0) = "000";
                        when 21 | 22  => hold <= value(0) = '1';
                        when 23 to 25 => phase <= to_integer(value(9 downto 0)) - 512;
                        when others   => bus_read(to_integer(value(3 downto 0)) mod 9);
                    end case;
                    wait for (to_integer(draw(15 downto 8)) + 1) * 400 ns;
                end loop;
                done <= true;
                info(integer'image(running_clocks) & " clocks with the bridge running, " &
                     integer'image(secondary_clocks) & " dhb clocks with a secondary gate on");
                check_equal(gate_mismatches, 0, "the gates the same");
                check_equal(bus_mismatches, 0, "the probe, bridge_running and the bus the same");
                check(running_clocks > 10000, "runs happened");
            end if;
        end loop;
        test_runner_cleanup(runner);
    end process;
    test_runner_watchdog(runner, 2 sec);

end architecture sim;
