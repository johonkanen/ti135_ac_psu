library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;

library vunit_lib;
    context vunit_lib.vunit_context;

-- link_sync against a gate of 833 clocks a period: no requests while off; on, a request the delay (and the
-- registers' two clocks) after every second rise; every period with n 1; the count; enabled out. The
-- secondary's requests at their own every n-th period.
entity link_sync_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of link_sync_tb is
    constant base : natural := 1420;
    constant period : natural := 833;
    signal clock : std_logic := '0';
    signal bus_in, bus_out : fpga_interconnect_record := init_fpga_interconnect;
    signal gate : std_logic := '0';
    signal request, request_secondary, enabled : boolean;
    signal clocks : natural := 0;
    signal rise_at, request_at, requests_seen, rises_seen, secondary_seen : natural := 0;
begin
    clock <= not clock after 4 ns;

    dut : entity work.link_sync
    generic map(g_base_address => base)
    port map(clock, bus_in, bus_out, gate, request, request_secondary, enabled);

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
        variable n0, r0, s0 : natural;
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
