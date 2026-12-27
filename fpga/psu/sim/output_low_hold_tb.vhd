LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;
    use ieee.math_real.all;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.dhb_modulator_pkg.all;

-- output_low_hold with its hold, its trip and the bridge's gates (a switch of each leg at a time) at random against each
-- other, as they never come on the card: both sides of a leg never on, 25 clocks between the low sides held on and any
-- gate of the bridge, before and after; a trip has them all off a clock later. And as they do come: held, let go,
-- then the bridge's gates as they are, a clock late.
entity output_low_hold_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of output_low_hold_tb is
    constant clock_period : time := 8 ns;
    signal clock              : std_logic := '0';
    signal simulation_counter : natural := 0;
    signal leg1_in, leg2_in, leg1_out, leg2_out, leg1_before, leg2_before : dhb_leg_gates := dhb_leg_gates_off;
    signal hold, trip, trip_before, held, random : boolean := false;
    signal main_hold, main_trip, any_hold, any_trip : boolean := false;       -- the main process's, the random ones
    signal main_1, main_2, any_1, any_2 : dhb_leg_gates := dhb_leg_gates_off;
    signal since_held, since_bridge : natural := 1000;     -- clocks, at the pins
    signal both_on, too_soon, on_in_a_trip, not_as_they_are : boolean := false;
    signal times_held, times_bridge : natural := 0;
begin

    clock <= not clock after clock_period / 2;

    hold <= any_hold when random else main_hold;
    trip <= any_trip when random else main_trip;
    leg1_in <= any_1 when random else main_1;
    leg2_in <= any_2 when random else main_2;

    main : process
    begin
        test_runner_setup(runner, runner_cfg);
        wait for 50 * clock_period;
        main_hold <= true;
        wait for 4 * clock_period;
        check(held and leg1_out.low = '1' and leg2_out.low = '1' and leg1_out.high = '0' and leg2_out.high = '0', "both low sides on");
        main_trip <= true;
        wait for 2 * clock_period;
        check(leg1_out = dhb_leg_gates_off and leg2_out = dhb_leg_gates_off, "a trip: off");
        main_trip <= false;
        wait for 40 * clock_period;
        check(held, "on again");
        main_hold <= false;
        wait for 30 * clock_period;
        main_1.high <= '1';
        main_2.low  <= '1';
        wait for 3 * clock_period;
        check(leg1_out.high = '1' and leg2_out.low = '1' and leg1_out.low = '0' and leg2_out.high = '0', "the bridge's own");
        main_hold <= true;
        wait for 100 * clock_period;
        check(leg1_out.high = '1' and not held, "not held with the bridge on");
        main_1 <= dhb_leg_gates_off;
        main_2 <= dhb_leg_gates_off;
        main_hold    <= false;
        wait for 50 * clock_period;
        random <= true;
        wait for 2 ms;
        info(integer'image(times_held) & " times held, " & integer'image(times_bridge) & " gates of the bridge");
        check(times_held > 100 and times_bridge > 100, "both came often");
        check(not both_on, "never both switches of a leg on");
        check(not too_soon, "the dead time between the held switches and the bridge's");
        check(not on_in_a_trip, "nothing on in a trip");
        check(not not_as_they_are, "the bridge's gates as they are without a hold");
        test_runner_cleanup(runner);
        wait;
    end process;

    stimulus : process(clock)
        variable seed1, seed2 : positive := 7;
        variable r : real;
        variable left : natural := 0;
    begin
        if rising_edge(clock) and random then
            if left > 0 then
                left := left - 1;
            else
                uniform(seed1, seed2, r);
                left := integer(r * 80.0);
                uniform(seed1, seed2, r);
                any_hold <= r < 0.4;
                uniform(seed1, seed2, r);
                any_trip <= r < 0.1;
                uniform(seed1, seed2, r);
                any_1 <= dhb_leg_gates_off when r < 0.7 else (high => '1', low => '0') when r < 0.85 else (high => '0', low => '1');
                uniform(seed1, seed2, r);
                any_2 <= dhb_leg_gates_off when r < 0.7 else (high => '1', low => '0') when r < 0.85 else (high => '0', low => '1');
            end if;
        end if;
    end process;

    watch : process(clock)
        variable any : boolean;
    begin
        if rising_edge(clock) then
            simulation_counter <= simulation_counter + 1;
            any := (leg1_out.high or leg1_out.low or leg2_out.high or leg2_out.low) = '1';
            if (leg1_out.high and leg1_out.low) = '1' or (leg2_out.high and leg2_out.low) = '1' then
                both_on <= true;
            end if;
            if held then
                if since_bridge < 25 then too_soon <= true; end if;
                if since_held /= 0 then times_held <= times_held + 1; end if;
                since_held <= 0;
                since_bridge <= since_bridge + 1;
            elsif any then
                if since_held < 25 then too_soon <= true; end if;
                if since_bridge /= 0 then times_bridge <= times_bridge + 1; end if;
                since_bridge <= 0;
                since_held   <= since_held + 1;
            else
                since_held   <= since_held + 1;
                since_bridge <= since_bridge + 1;
            end if;
            trip_before <= trip;
            leg1_before <= leg1_in;
            leg2_before <= leg2_in;
            if trip_before and any then
                on_in_a_trip <= true;
            end if;
            if not held and since_held > 30 and not trip_before and (leg1_out /= leg1_before or leg2_out /= leg2_before) then
                not_as_they_are <= true;
            end if;
        end if;
    end process;

    dut : entity work.output_low_hold
    port map(clock, leg1_in, leg2_in, hold, trip, leg1_out, leg2_out, held);

end vunit_simulation;
