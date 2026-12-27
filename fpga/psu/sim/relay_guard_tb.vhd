LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;
    use ieee.math_real.all;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;

-- relay_guard (a millisecond here 1000 clocks) with a reading of each side every 10 clocks, both with +-20 V of
-- switching noise: quiet only after 20 ms of both under 5 V; not on a DC voltage of either sign on either side, nor on
-- 50 Hz from outside, however its zero crossings fall; at once not with the bridge running, and not without new
-- readings or with a converter that reads 0 or full scale.
entity relay_guard_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of relay_guard_tb is

    constant clock_period : time := 8 ns;
    constant ms : time := 1000 * clock_period;
    constant base : natural := 1350;

    signal clock              : std_logic := '0';
    signal simulation_counter : natural := 0;
    signal bus_in, bus_out    : fpga_interconnect_record := init_fpga_interconnect;
    signal bridge_running     : boolean := false;
    signal filter_volts, terminal_volts, mains_peak : real := 0.0;
    signal filter_stuck, terminal_stuck : integer := -1;          -- a converter's constant reading
    signal filter_on, terminal_on : boolean := true;              -- its readings come
    signal filter, terminal   : signed(31 downto 0) := (others => '0');
    signal filter_ready, terminal_ready : std_logic := '0';
    signal quiet, filter_quiet : boolean;
    signal ever_quiet, clear_ever : boolean := false;

begin

    clock <= not clock after clock_period / 2;

    main : process
        procedure quiet_after(least, most : time; what : string) is
            constant t0 : time := now;
        begin
            wait until rising_edge(clock) and quiet for most;
            check(quiet, what & ": quiet");
            check(now - t0 >= least, what & ": after " & time'image(now - t0));
        end procedure;

        procedure never_quiet(t : time; what : string) is
        begin
            wait for 6 * ms;
            clear_ever <= true;
            wait for 2 * clock_period;
            clear_ever <= false;
            wait for t;
            check(not ever_quiet, what & ": never quiet");
        end procedure;

        procedure read(offset : natural; data : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clock);
            request_data_from_address(bus_in, base + offset);
            wait until rising_edge(clock);
            init_bus(bus_in);
            wait until rising_edge(clock) and write_to_address_is_requested(bus_out, 0) for 1 us;
            data := get_slv_data(bus_out);
        end procedure;

        type reals is array (natural range <>) of real;
        constant levels : reals := (6.0, -6.0, 60.0, -100.0);
        variable v : std_logic_vector(31 downto 0);
    begin
        test_runner_setup(runner, runner_cfg);
        quiet_after(19 * ms, 23 * ms, "from the start");
        read(0, v);
        check_equal(to_integer(unsigned(v)), 84, "the limit");
        read(1, v);
        check_equal(to_integer(unsigned(v(3 downto 0))), 9, "quiet, neither over");

        filter_volts <= 3.5;  terminal_volts <= -3.5;
        wait for 30 * ms;
        check(quiet, "3.5 V: quiet");

        for k in levels'range loop
            filter_volts <= levels(k);  terminal_volts <= 0.0;
            never_quiet(40 * ms, "the filter at " & real'image(levels(k)));
            read(1, v);
            check_equal(to_integer(unsigned(v(3 downto 0))), 2, "the filter over");
            check(not filter_quiet, "the filter not quiet");
            read(2, v);
            check(abs(real(to_integer(signed(v(15 downto 0)))) / (-16.327) - levels(k)) < 0.5, "its reading");
            filter_volts <= 0.0;  terminal_volts <= levels(k);
            never_quiet(40 * ms, "the terminal at " & real'image(levels(k)));
            check(filter_quiet, "the filter alone quiet");
            read(2, v);
            check(abs(real(to_integer(signed(v(31 downto 16)))) / 16.7636 - levels(k)) < 0.5, "its reading");
            terminal_volts <= 0.0;
            quiet_after(19 * ms, 23 * ms, "gone");
        end loop;

        mains_peak <= 10.0;
        never_quiet(200 * ms, "50 Hz, 10 V peak on the terminal");
        mains_peak <= 325.0;
        never_quiet(200 * ms, "50 Hz, 325 V peak");
        mains_peak <= 0.0;
        quiet_after(19 * ms, 25 * ms, "the mains gone");

        bridge_running <= true;
        wait for 3 * clock_period;
        check(not quiet, "the bridge running: not quiet at once");
        wait for 40 * ms;
        check(not quiet and not filter_quiet, "nor later");
        bridge_running <= false;
        quiet_after(19 * ms, 22 * ms, "the bridge off");

        for side in 0 to 1 loop
            if side = 0 then filter_on <= false; else terminal_on <= false; end if;
            wait for 7 * ms;
            check(not quiet and filter_quiet = (side = 1), "no readings: not quiet");
            never_quiet(40 * ms, "no readings");
            filter_on <= true;  terminal_on <= true;
            quiet_after(19 * ms, 23 * ms, "readings again");
            for full in 0 to 1 loop
                if side = 0 then filter_stuck <= full * 16383; else terminal_stuck <= full * 16383; end if;
                never_quiet(40 * ms, "a converter at " & integer'image(full * 16383));
                filter_stuck <= -1;  terminal_stuck <= -1;
                quiet_after(19 * ms, 23 * ms, "its readings good again");
            end loop;
        end loop;
        test_runner_cleanup(runner);
        wait;
    end process;

    readings : process(clock)
        variable noise, mains : real;
        function counts(x : real; stuck : integer) return signed is
        begin
            if stuck >= 0 then return to_signed(stuck, 32); end if;
            return to_signed(integer(realmin(16383.0, realmax(0.0, x))), 32);
        end function;
    begin
        if rising_edge(clock) then
            simulation_counter <= simulation_counter + 1;
            filter_ready   <= '0';
            terminal_ready <= '0';
            if simulation_counter mod 10 = 0 then
                noise := 20.0 * sin(real(simulation_counter / 10) * 2.1);
                mains := mains_peak * sin(2.0 * math_pi * real(simulation_counter mod 20000) / 20000.0);
                filter   <= counts(8153.0 - 16.327 * (filter_volts + noise), filter_stuck);
                terminal <= counts(8138.0 + 16.7636 * (terminal_volts + mains + noise), terminal_stuck);
                filter_ready   <= '1' when filter_on else '0';
                terminal_ready <= '1' when terminal_on else '0';
            end if;
            ever_quiet <= (ever_quiet or quiet) and not clear_ever;
        end if;
    end process;

    dut : entity work.relay_guard
    generic map(g_base_address => base, g_clocks_a_ms => 1000)
    port map(clock, bus_in, bus_out, bridge_running, filter, filter_ready, terminal, terminal_ready, quiet, filter_quiet);

end vunit_simulation;
