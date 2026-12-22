library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;

library vunit_lib;
    context vunit_lib.vunit_context;

-- link_sync against a gate of 833 clocks a period: no requests while off; on, a request the delay (and the
-- registers' two clocks) after every second rise; every period with n 1; the count; enabled out. The
-- secondary's requests at their own every n-th period. The blanking for its clocks from an edge of either of
-- the output's gates, started again by an edge within it, none with 0; the time for link_reading out; the
-- conversions made counted, the registers' defaults.
entity link_sync_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of link_sync_tb is
    constant base : natural := 1420;
    constant period : natural := 833;
    signal clock : std_logic := '0';
    signal bus_in, bus_out : fpga_interconnect_record := init_fpga_interconnect;
    signal gate : std_logic := '0';
    signal request, request_secondary, enabled, blank : boolean;
    signal output_gates : std_logic_vector(1 downto 0) := "00";
    signal recent_clocks : natural range 0 to 2**20-1;
    signal made : std_logic_vector(1 downto 0) := "00";
    signal bus_read_data : std_logic_vector(31 downto 0);
    signal bus_read_done : boolean := false;
    signal blank_clocks : natural := 0;
    signal count_blank : boolean := false;
    signal clocks : natural := 0;
    signal rise_at, request_at, requests_seen, rises_seen, secondary_seen : natural := 0;
begin
    clock <= not clock after 4 ns;

    dut : entity work.link_sync
    generic map(g_base_address => base)
    port map(clock, bus_in, bus_out, gate, request, request_secondary, enabled, output_gates, blank, recent_clocks, made);

    capture_bus_reads : process(clock)
    begin
        if rising_edge(clock) then
            bus_read_done <= false;
            if write_to_address_is_requested(bus_out, 0) then
                bus_read_data <= get_slv_data(bus_out);
                bus_read_done <= true;
            end if;
        end if;
    end process;

    model : process(clock)
    begin
        if rising_edge(clock) then
            clocks <= clocks + 1;
            if clocks mod period = 0 then
                gate <= '1'; rise_at <= clocks; rises_seen <= rises_seen + 1;
            elsif clocks mod period = period / 2 then
                gate <= '0';
            end if;
            if request then
                request_at <= clocks; requests_seen <= requests_seen + 1;
            end if;
            if request_secondary then
                secondary_seen <= secondary_seen + 1;
            end if;
            if not count_blank then
                blank_clocks <= 0;
            elsif blank then
                blank_clocks <= blank_clocks + 1;
            end if;
        end if;
    end process;

    main : process
        procedure bus_write(address : natural; data : natural) is
        begin
            wait until rising_edge(clock);
            write_data_to_address(bus_in, address, std_logic_vector(to_unsigned(data, 32)));
            wait until rising_edge(clock);
            init_bus(bus_in);
        end procedure;
        procedure bus_read(address : natural; data : out integer) is
        begin
            wait until rising_edge(clock);
            request_data_from_address(bus_in, address);
            wait until rising_edge(clock);
            init_bus(bus_in);
            wait until rising_edge(clock) and bus_read_done for 1 us;
            check(bus_read_done, "no response from " & integer'image(address));
            data := to_integer(unsigned(bus_read_data));
        end procedure;
        variable n0, r0, s0 : natural;
        variable v : integer;
    begin
        test_runner_setup(runner, runner_cfg);
        while test_suite loop
            if run("requests_at_the_delay_every_nth_period") then
                wait for 20 * period * 8 ns;
                check_equal(requests_seen, 0, "off: no requests");
                check_equal(secondary_seen, 0, "off: none of the secondary's");
                check(not enabled, "not enabled");
                bus_write(base + 1, 100);
                bus_write(base, 16#010201#);      -- on, every second period, the secondary's every period
                wait for 5 * period * 8 ns;
                n0 := requests_seen; r0 := rises_seen; s0 := secondary_seen;
                wait for 40 * period * 8 ns;
                check(enabled, "enabled out");
                check_equal(requests_seen - n0, 20, "a request every second period");
                check_equal(secondary_seen - s0, 40, "the secondary's every period");
                -- the request's pulse is seen a clock after it is made: the gate registered once, the delay, the pulse
                wait until rising_edge(clock) and request;
                wait until rising_edge(clock);
                wait until rising_edge(clock);
                info("the request " & integer'image(request_at - rise_at) & " clocks after the rise");
                check(request_at - rise_at >= 100 and request_at - rise_at <= 104, "the delay kept");
                bus_write(base, 16#040101#);      -- every period, the secondary's every fourth
                wait for 5 * period * 8 ns;
                n0 := requests_seen; s0 := secondary_seen;
                wait for 40 * period * 8 ns;
                check_equal(requests_seen - n0, 40, "a request every period");
                check_equal(secondary_seen - s0, 10, "the secondary's every fourth");
            elsif run("the_blanking_after_the_outputs_edges") then
                wait for 100 * 8 ns;
                check(not blank, "none without an edge");
                check_equal(recent_clocks, 62500, "the default time for link_reading");
                bus_write(base + 5, 125000);
                wait for 3 * 8 ns;
                check_equal(recent_clocks, 125000, "the time as set");
                -- the default, 625 clocks from an edge of leg 1
                count_blank <= true;
                wait until rising_edge(clock);
                output_gates <= "01";
                wait for 2000 * 8 ns;
                check(not blank, "over");
                check(blank_clocks >= 624 and blank_clocks <= 626, "625 clocks from leg 1's rise: " & integer'image(blank_clocks));
                count_blank <= false; wait for 3 * 8 ns; count_blank <= true;
                -- leg 2's fall, and leg 1's fall 300 clocks into it: 300 + 625
                wait until rising_edge(clock);
                output_gates <= "11";
                wait for 2000 * 8 ns;
                count_blank <= false; wait for 3 * 8 ns; count_blank <= true;
                wait until rising_edge(clock);
                output_gates <= "01";
                wait for 300 * 8 ns;
                wait until rising_edge(clock);
                output_gates <= "00";
                wait for 2000 * 8 ns;
                check(blank_clocks >= 924 and blank_clocks <= 927, "started again by an edge within it: " & integer'image(blank_clocks));
                -- 100 clocks; then none
                bus_write(base + 4, 100);
                count_blank <= false; wait for 3 * 8 ns; count_blank <= true;
                wait until rising_edge(clock);
                output_gates <= "10";
                wait for 500 * 8 ns;
                check(blank_clocks >= 99 and blank_clocks <= 101, "100 clocks as set: " & integer'image(blank_clocks));
                bus_write(base + 4, 0);
                count_blank <= false; wait for 3 * 8 ns; count_blank <= true;
                wait until rising_edge(clock);
                output_gates <= "00";
                wait for 500 * 8 ns;
                check_equal(blank_clocks, 0, "none with 0");
            elsif run("another_place_while_no_conversion_comes") then
                bus_read(base + 8, v); check_equal(v, 6250, "the time before another way");
                bus_read(base + 9, v); check_equal(v, 719, "the other place's delay");
                bus_write(base + 1, 100); bus_write(base + 9, 300); bus_write(base + 8, 3 * period);
                bus_write(base, 16#010201#);
                wait until rising_edge(clock) and request_secondary;
                n0 := clocks - rise_at;
                for i in 1 to 8 loop wait until rising_edge(clock) and request_secondary; end loop;
                wait for 1 us;
                -- none came: the place alternates every three periods and more
                r0 := 0; s0 := 0;
                for i in 1 to 24 loop
                    wait until rising_edge(clock) and request_secondary;
                    if clocks - rise_at = n0 then r0 := r0 + 1;
                    elsif clocks - rise_at = n0 + 200 then s0 := s0 + 1;
                    else check(false, "a request at neither place"); end if;
                end loop;
                check(r0 >= 8 and s0 >= 8, "both places tried");
                -- conversions every period: back to the first place within three times eight of them, and kept
                for i in 1 to 40 loop
                    wait until rising_edge(clock) and request_secondary;
                    if i > 26 then check_equal(clocks - rise_at, n0, "the first place again"); end if;
                    wait until rising_edge(clock);
                    made(1) <= '1'; wait until rising_edge(clock); made(1) <= '0';
                end loop;
                -- 0: never another way
                bus_write(base + 8, 0);
                for i in 1 to 24 loop
                    wait until rising_edge(clock) and request_secondary;
                    check_equal(clocks - rise_at, n0, "the first place, with none coming");
                end loop;
            elsif run("the_conversions_counted_and_the_defaults") then
                bus_read(base + 1, v); check_equal(v, 395, "the default delay");
                bus_read(base + 4, v); check_equal(v, 625, "the default blanking");
                bus_read(base + 5, v); check_equal(v, 62500, "the default time");
                for i in 1 to 7 loop
                    wait until rising_edge(clock); made <= "10";
                    wait until rising_edge(clock); made <= "00";
                end loop;
                for i in 1 to 3 loop
                    wait until rising_edge(clock); made <= "11";
                    wait until rising_edge(clock); made <= "00";
                end loop;
                wait until rising_edge(clock);
                bus_read(base + 6, v); check_equal(v, 3, "the primary's conversions");
                bus_read(base + 7, v); check_equal(v, 10, "the secondary's");
            elsif run("the_default_rates") then
                -- the registers' default rates, enabled: the primary's every second period, the secondary's every period
                bus_write(base, 16#010201#);
                wait for 5 * period * 8 ns;
                n0 := requests_seen; s0 := secondary_seen;
                wait for 20 * period * 8 ns;
                check_equal(requests_seen - n0, 10);
                check_equal(secondary_seen - s0, 20);
            end if;
        end loop;
        test_runner_cleanup(runner);
        wait;
    end process;
    test_runner_watchdog(runner, 10 ms);
end vunit_simulation;
