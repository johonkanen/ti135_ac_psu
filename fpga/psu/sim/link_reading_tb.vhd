library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

-- link_reading with recent_clocks 100 (and changed while running): the free running reading and its strobe while off, and while on with
-- no synchronous readings; the synchronous ones from the clock after the first; back to the free running one
-- 100 clocks after the last, and at once when turned off; no strobe from the source not used; a synchronous
-- reading every 99 clocks keeps them used, every 101 does not.
entity link_reading_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of link_reading_tb is
    constant recent : natural := 100;
    signal clock : std_logic := '0';
    signal recent_now : natural range 0 to 2**20-1 := recent;
    signal enabled, sync_new, free_new, sync_used : boolean := false;
    signal sync_value : signed(31 downto 0) := to_signed(2000, 32);
    signal free_value : signed(31 downto 0) := to_signed(1000, 32);
    signal value : signed(31 downto 0);
    signal ready : std_logic;
    signal strobes, free_strobes, sync_strobes : natural := 0;
begin
    clock <= not clock after 4 ns;

    dut : entity work.link_reading
    port map(clock, enabled, recent_now, sync_value, sync_new, free_value, free_new, value, ready, sync_used);

    count : process(clock)
    begin
        if rising_edge(clock) then
            if ready = '1' then
                strobes <= strobes + 1;
                if value = free_value then free_strobes <= free_strobes + 1; end if;
                if value = sync_value then sync_strobes <= sync_strobes + 1; end if;
            end if;
        end if;
    end process;

    main : process
        procedure clocks(n : natural) is
        begin
            for i in 1 to n loop wait until rising_edge(clock); end loop;
        end procedure;
        procedure sync_reading is
        begin
            sync_new <= true; clocks(1); sync_new <= false;
        end procedure;
        procedure free_reading is
        begin
            free_new <= true; clocks(1); free_new <= false;
        end procedure;
        variable f0, s0 : natural;
    begin
        test_runner_setup(runner, runner_cfg);
        while test_suite loop
            if run("off_the_free_running_reading") then
                clocks(5);
                check(value = free_value and not sync_used, "the free running value");
                free_reading; sync_reading; free_reading; clocks(2);
                check_equal(free_strobes, 2, "its strobes");
                check_equal(sync_strobes, 0, "none of the synchronous");
                check(value = free_value and not sync_used, "synchronous readings while off change nothing");
            elsif run("on_without_synchronous_readings_the_free_running") then
                enabled <= true; clocks(3 * recent);
                check(value = free_value and not sync_used);
                free_reading; clocks(2);
                check_equal(free_strobes, 1);
            elsif run("synchronous_readings_used_then_given_up") then
                enabled <= true; clocks(5);
                sync_reading;                    -- the first starts their use, a clock late: itself not strobed
                clocks(2);
                check(sync_used and value = sync_value, "used after the first");
                check_equal(strobes, 0, "the first not strobed");
                sync_reading; free_reading; clocks(2);
                check_equal(sync_strobes, 1, "the next strobed");
                check_equal(free_strobes, 0, "the free running one's strobe not handed on");
                -- 100 clocks after the last: the free running one again
                sync_reading;
                clocks(recent - 2);
                check(sync_used, "still used shortly before the time");
                clocks(4);
                check(not sync_used and value = free_value, "given up after the time");
                f0 := free_strobes; free_reading; clocks(2);
                check_equal(free_strobes - f0, 1, "the free running strobe again");
            elsif run("turned_off_at_once") then
                enabled <= true; clocks(5); sync_reading; clocks(2);
                check(sync_used);
                enabled <= false; clocks(2);
                check(not sync_used and value = free_value, "off: the free running one a clock later");
                s0 := sync_strobes; sync_reading; free_reading; clocks(2);
                check_equal(sync_strobes - s0, 0);
                check_equal(free_strobes, 1);
            elsif run("kept_by_readings_within_the_time") then
                enabled <= true; clocks(5); sync_reading; clocks(2);
                for i in 1 to 20 loop
                    clocks(recent - 2); sync_reading;        -- a reading every 99 clocks
                    check(sync_used, "kept");
                end loop;
                clocks(2);
                check_equal(sync_strobes, 20, "every one strobed");
                -- a reading every 101 clocks: given up before each
                for i in 1 to 5 loop
                    clocks(recent + 2);
                    check(not sync_used, "given up between readings 101 clocks apart");
                    sync_reading;
                end loop;
            elsif run("a_longer_time_set") then
                recent_now <= 5000;
                enabled <= true; clocks(5); sync_reading; clocks(2);
                clocks(4990);
                check(sync_used and value = sync_value, "still used 4990 clocks after the last");
                clocks(20);
                check(not sync_used and value = free_value, "given up after 5000");
            end if;
        end loop;
        test_runner_cleanup(runner);
        wait;
    end process;
    test_runner_watchdog(runner, 10 ms);
end vunit_simulation;
