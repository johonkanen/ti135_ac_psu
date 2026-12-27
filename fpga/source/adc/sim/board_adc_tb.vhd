LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.scope_pkg.all;
    use work.board_adc_pkg.all;

-- board_adc with an ADS7056 model behind a mux model: every mux position gives its own value.
-- converts_on_the_sync_request: the sync position converted 3 us (the lead) after each request.
entity board_adc_tb is
  generic (runner_cfg : string; output_delay_ns : real := 10.0);
end;

architecture vunit_simulation of board_adc_tb is

    constant base : natural := 700;

    signal clock : std_logic := '0';
    signal adc_clock : std_logic := '0';
    signal bus_in, bus_out : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_read_data : std_logic_vector(31 downto 0);
    signal bus_read_done : boolean := false;

    signal latest    : unsigned(13 downto 0);
    signal positions : scope_sample_array(0 to 7);
    signal is_new    : boolean;
    signal mux       : std_logic_vector(2 downto 0);
    signal sclk, cs_n, sdo : std_logic;
    signal value     : natural range 0 to 16383 := 0;
    signal is_calibrated : boolean;
    signal frames    : natural;
    signal mux_switched_at : time := 0 ns;
    signal cs_fell_at      : time := 0 ns;
    signal wrong_hold      : natural := 0;
    signal wrong_settling  : natural := 0;
    signal settle_ns       : real := 400.0 * 5.0;
    signal sync_request    : boolean := false;
    signal sync_b_request  : boolean := false;
    signal sync_b_blank    : boolean := false;
    signal b_results       : natural := 0;
    type natural_vector is array (natural range <>) of natural;
    signal position_results : natural_vector(0 to 7) := (others => 0);   -- the positions' results, the syncs' not
    signal b_frame_at      : time := 0 ns;      -- the last frame's start on position 0 (the second sync's)

    function mux_value(p : natural) return natural is
    begin
        return 1000 + 1700 * p + 3;   -- odd values exercise the low bits
    end function;

    signal adc_in  : board_adc_in_record := board_adc_in_init;
    signal adc_out : board_adc_out_record;

begin

    clock     <= not clock after 4 ns;
    adc_clock <= not adc_clock after 2.5 ns;

    u_adc : entity work.board_adc
    generic map(g_base_address => base)
    port map(clock => clock, bus_in => bus_in, bus_out => bus_out, adc_clock => adc_clock, adc_in => adc_in,
             adc_out => adc_out);
    adc_in <= (sdo => sdo, sync_request => sync_request, sync_b_request => sync_b_request, sync_b_blank => sync_b_blank);
    latest <= adc_out.latest;  positions <= adc_out.positions;  is_new <= adc_out.is_new;
    mux <= adc_out.mux;  sclk <= adc_out.sclk;  cs_n <= adc_out.cs_n;

    -- the mux output follows the selection
    value <= mux_value(to_integer(unsigned(mux)));

    u_model : entity work.ads7056_model
    generic map(g_output_delay => output_delay_ns * 1 ns)
    port map(sclk, cs_n, sdo, value, is_calibrated, frames);

    -- the mux must have settled when a sample is taken, and hold still for 100 ns after it,
    -- while the ADC's sample and hold takes it
    settling : process(mux, cs_n)
    begin
        if mux'event then
            mux_switched_at <= now;
            if now - cs_fell_at < 100 ns and now > 20 us then
                wrong_hold <= wrong_hold + 1;
            end if;
        end if;
        if falling_edge(cs_n) then
            cs_fell_at <= now;
            -- (one of position 0's own turn may follow the sync's at once: a frame is 0.4 us; the first is kept, which is
            -- the sync's, since none starts from its request, 3 us before, until then)
            if to_integer(unsigned(mux)) = 0 and now - b_frame_at > 600 ns then
                b_frame_at <= now;
            end if;
        end if;
        if falling_edge(cs_n) and now - mux_switched_at < settle_ns * 1 ns and now > 20 us then
            wrong_settling <= wrong_settling + 1;
        end if;
    end process;

    count_position_results : process(clock)
    begin
        if rising_edge(clock) and adc_out.is_new then
            position_results(adc_out.new_position) <= position_results(adc_out.new_position) + 1;
        end if;
    end process;

    count_b_results : process(clock)
    begin
        if rising_edge(clock) and adc_out.sync_b_is_new then
            b_results <= b_results + 1;
        end if;
    end process;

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

    main : process
        procedure bus_write(address : natural; data : natural) is
        begin
            wait until rising_edge(clock);
            write_data_to_address(bus_in, address, std_logic_vector(to_unsigned(data, 32)));
            wait until rising_edge(clock);
            init_bus(bus_in);
        end procedure;

        procedure bus_read(address : natural; data : out natural) is
        begin
            wait until rising_edge(clock);
            request_data_from_address(bus_in, address);
            wait until rising_edge(clock);
            init_bus(bus_in);
            wait until rising_edge(clock) and bus_read_done for 1 us;
            check(bus_read_done, "no response from " & integer'image(address));
            data := to_integer(unsigned(bus_read_data(30 downto 0)));
        end procedure;

        variable v, w, first_count, passing : natural;
        variable good : boolean;
        variable window : std_logic_vector(0 to 8);
        variable started : time;
        variable count_before, converted, dropped : natural := 0;
        variable counts_before : natural_vector(0 to 7);
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop
            if run("calibrates_and_converts_all_positions") then
                wait until is_calibrated for 50 us;
                check(is_calibrated, "calibrated after power up");
                wait for 50 us;
                for p in 0 to 7 loop
                    bus_read(base + 8 + p, v);
                    check_equal(v, mux_value(p), "position " & integer'image(p));
                    check_equal(to_integer(unsigned(positions(p))), mux_value(p), "scope source of position " & integer'image(p));
                end loop;
                bus_read(base + 4, v);
                check_equal(v mod 2, 1, "calibrated status bit");
                bus_read(base + 3, v);
                check(frames - v <= 2, "conversions counted, the first after calibration dropped");
                check_equal(wrong_settling, 0, "conversions before the mux settled");
                check_equal(wrong_hold, 0, "mux switched within 100 ns of the sample");
                -- with hold and settle shorter than a frame the mux settles while the frames
                -- run, so all positions convert at the full rate
                bus_write(base + 2, 56);
                settle_ns <= 56.0 * 5.0;
                wait for 5 us;
                bus_read(base + 3, first_count);
                wait for 100 us;
                bus_read(base + 3, v);
                info(integer'image(v - first_count) & " conversions in 100 us over eight positions");
                check(v - first_count > 240, "2.5 MS/s over all positions");
                check_equal(wrong_settling, 0, "conversions before the mux settled, at the full rate");
                check_equal(wrong_hold, 0, "mux switched within 100 ns of the sample, at the full rate");
                bus_read(base + 7, v);
                check_equal(v, 0, "frames with bad zero bits");

            elsif run("converts_on_the_sync_request") then
                wait until is_calibrated for 50 us;
                wait for 30 us;
                bus_read(base + 3, first_count);
                for n in 0 to 9 loop
                    -- requests at different points of the frames' cycle
                    wait for 25 us + n * 313 ns;
                    wait until rising_edge(clock);
                    sync_request <= true;
                    started := now;
                    wait until rising_edge(clock);
                    sync_request <= false;
                    wait until falling_edge(cs_n) for 5 us;
                    check(abs(real((now - started) / 1 ns) - 3000.0) < 30.0,
                          "the conversion 3 us after the request: " & time'image(now - started));
                    check_equal(to_integer(unsigned(mux)), 2, "on the sync position");
                    wait until adc_out.sync_is_new for 5 us;
                    check(adc_out.sync_is_new, "a sync result");
                    wait for 1 ns;   -- sync_result is its register's, a delta on
                    check_equal(to_integer(unsigned(adc_out.sync_result)), mux_value(2), "the sync position's value");
                end loop;
                bus_read(base + 19, v);
                check_equal(v, 10, "sync conversions");
                bus_read(base + 18, v);
                check_equal(v, mux_value(2), "the sync result register");
                bus_read(base + 3, v);
                -- ~470 kS/s with the 2 us settle over eight positions, the waits for the sync instants off it
                check(v - first_count > 110, "the positions converted between the requests: " &
                      integer'image(v - first_count));
                for p in 0 to 7 loop
                    bus_read(base + 8 + p, w);
                    check_equal(w, mux_value(p), "position " & integer'image(p) & " still right");
                end loop;
                check_equal(wrong_settling, 0, "conversions before the mux settled");
                check_equal(wrong_hold, 0, "mux switched within 100 ns of the sample");
                -- disabled: a request does nothing
                bus_write(base + 17, 600 * 65536 + 2 * 256);
                wait for 1 us;
                sync_request <= true;
                wait until rising_edge(clock);
                sync_request <= false;
                wait for 10 us;
                bus_read(base + 19, v);
                check_equal(v, 10, "no sync conversion when disabled");

            elsif run("the_second_sync_gives_way") then
                wait until is_calibrated for 50 us;
                wait for 30 us;
                -- alone: its position (0) converted 3 us after its request
                for n in 0 to 4 loop
                    wait for 25 us + n * 313 ns;
                    wait until rising_edge(clock);
                    sync_b_request <= true;
                    started := now;
                    wait until rising_edge(clock);
                    sync_b_request <= false;
                    wait until falling_edge(cs_n) for 5 us;
                    check(abs(real((now - started) / 1 ns) - 3000.0) < 30.0,
                          "the second sync's conversion 3 us after its request: " & time'image(now - started));
                    check_equal(to_integer(unsigned(mux)), 0, "on the second sync's position");
                    wait until adc_out.sync_b_is_new for 5 us;
                    check(adc_out.sync_b_is_new, "its result");
                    wait for 1 ns;
                    check_equal(to_integer(unsigned(adc_out.sync_b_result)), mux_value(0), "its position's value");
                end loop;
                wait for 100 ns;      -- the count a clock after the result
                check_equal(b_results, 5, "five results");
                -- the first sync's request 1 us after it: the first's conversion on its instant, the second's dropped
                wait for 25 us;
                wait until rising_edge(clock);
                sync_b_request <= true;
                wait until rising_edge(clock);
                sync_b_request <= false;
                wait for 1 us;
                wait until rising_edge(clock);
                sync_request <= true;
                started := now;
                wait until rising_edge(clock);
                sync_request <= false;
                wait until falling_edge(cs_n) for 5 us;
                check(abs(real((now - started) / 1 ns) - 3000.0) < 30.0,
                      "the first sync's conversion 3 us after its request, a second one waiting: " & time'image(now - started));
                check_equal(to_integer(unsigned(mux)), 2, "on the first sync's position");
                wait for 10 us;
                check_equal(b_results, 5, "the second sync's request dropped");
                -- the second's request 1 us after the first's: dropped, the first's on its instant
                wait for 25 us;
                wait until rising_edge(clock);
                sync_request <= true;
                started := now;
                wait until rising_edge(clock);
                sync_request <= false;
                wait for 1 us;
                wait until rising_edge(clock);
                sync_b_request <= true;
                wait until rising_edge(clock);
                sync_b_request <= false;
                wait until falling_edge(cs_n) for 5 us;
                check(abs(real((now - started) / 1 ns) - 3000.0) < 30.0,
                      "the first sync's conversion on its instant: " & time'image(now - started));
                check_equal(to_integer(unsigned(mux)), 2, "on the first sync's position");
                wait for 10 us;
                check_equal(b_results, 5, "the second sync's request dropped again");
                bus_read(base + 19, v);
                check_equal(v, 2, "the first sync's two conversions");
                -- and after the first's conversion the second converts again
                wait until rising_edge(clock);
                sync_b_request <= true;
                wait until rising_edge(clock);
                sync_b_request <= false;
                wait for 10 us;
                check_equal(b_results, 6, "the second sync converts after it");
                check_equal(wrong_settling, 0, "conversions before the mux settled");
                check_equal(wrong_hold, 0, "mux switched within 100 ns of the sample");
                for p in 0 to 7 loop
                    bus_read(base + 8 + p, w);
                    check_equal(w, mux_value(p), "position " & integer'image(p) & " still right");
                end loop;

            elsif run("the_second_sync_just_after_the_first_on_its_instant") then
                wait until is_calibrated for 50 us;
                wait for 30 us;
                -- the second's request 0 .. 3.9 us after the first's conversion starts: the first's frame, the
                -- mux's hold and its settling fit in the lead, so the second's conversion is 3 us after its
                -- request on a settled mux every time (on the bench, 2026-12-10, the link's readings beside the
                -- output's were 118 .. 136 V of 130 V: not from a late or unsettled conversion)
                for n in 0 to 39 loop
                    wait for 20 us;
                    wait until rising_edge(clock);
                    sync_request <= true;
                    wait until rising_edge(clock);
                    sync_request <= false;
                    wait until falling_edge(cs_n) and to_integer(unsigned(mux)) = 2 for 5 us;
                    wait for n * 100 ns;                       -- 0 .. 3.9 us after the first's conversion
                    wait until rising_edge(clock);
                    sync_b_request <= true;
                    started := now;
                    count_before := b_results;
                    wait until rising_edge(clock);
                    sync_b_request <= false;
                    wait until adc_out.sync_b_is_new for 8 us;
                    if adc_out.sync_b_is_new then
                        converted := converted + 1;
                        wait for 1 ns;
                        check_equal(to_integer(unsigned(adc_out.sync_b_result)), mux_value(0),
                                    "the second sync's value, its request " & integer'image(n * 100) & " ns after the first's conversion");
                        check(b_frame_at >= started and abs(real((b_frame_at - started) / 1 ns) - 3000.0) < 30.0,
                              "the second sync's conversion on its instant, its request " & integer'image(n * 100)
                              & " ns after the first's conversion: " & time'image(b_frame_at - started));
                    else
                        dropped := dropped + 1;
                    end if;
                end loop;
                info("the second sync: " & integer'image(converted) & " converted, " & integer'image(dropped) & " dropped");
                check_equal(converted, 40, "every one converted");
                check_equal(wrong_settling, 0, "conversions before the mux settled");
                check_equal(wrong_hold, 0, "mux switched within 100 ns of the sample");
                bus_read(base + 19, v);
                check(v >= 40, "every one of the first sync's converted");

            elsif run("the_second_sync_blanked") then
                wait until is_calibrated for 50 us;
                wait for 30 us;
                -- blank true at the instant: no conversion; false again 200 ns before it: converted, on its instant
                for n in 0 to 5 loop
                    wait for 25 us;
                    wait until rising_edge(clock);
                    sync_b_request <= true;
                    started := now;
                    count_before := b_results;
                    wait until rising_edge(clock);
                    sync_b_request <= false;
                    wait for 1 us;
                    wait until rising_edge(clock);
                    sync_b_blank <= true;
                    if n mod 2 = 0 then
                        wait for 3 us;                     -- over the instant
                    else
                        wait for 1800 ns;                  -- ends 200 ns before it
                    end if;
                    wait until rising_edge(clock);
                    sync_b_blank <= false;
                    wait for 8 us;
                    if n mod 2 = 0 then
                        check_equal(b_results - count_before, 0, "blanked at its instant: not converted");
                    else
                        check_equal(b_results - count_before, 1, "the blanking over before its instant: converted");
                        check(abs(real((b_frame_at - started) / 1 ns) - 3000.0) < 30.0,
                              "on its instant: " & time'image(b_frame_at - started));
                    end if;
                end loop;
                -- the first sync is not blanked
                wait for 25 us;
                sync_b_blank <= true;
                wait until rising_edge(clock);
                sync_request <= true;
                started := now;
                wait until rising_edge(clock);
                sync_request <= false;
                wait until falling_edge(cs_n) and to_integer(unsigned(mux)) = 2 for 5 us;
                check(abs(real((now - started) / 1 ns) - 3000.0) < 30.0,
                      "the first sync's conversion on its instant while blanked: " & time'image(now - started));
                wait for 10 us;
                bus_read(base + 19, v);
                check_equal(v, 1, "the first sync's conversion made");
                sync_b_blank <= false;
                check_equal(wrong_settling, 0, "conversions before the mux settled");
                check_equal(wrong_hold, 0, "mux switched within 100 ns of the sample");
                wait for 30 us;
                for p in 0 to 7 loop
                    bus_read(base + 8 + p, w);
                    check_equal(w, mux_value(p), "position " & integer'image(p) & " still right");
                end loop;

            elsif run("the_second_sync_blanked_while_it_is_taken") then
                wait until is_calibrated for 50 us;
                wait for 30 us;
                -- blank rises about the instant (3 us and the crossing): 20 ns before it, still on its way when the
                -- frame starts, and 60 ns after it, the sample not held yet: dropped; 400 ns after it: kept
                for n in 0 to 8 loop
                    wait for 25 us;
                    wait until rising_edge(clock);
                    sync_b_request <= true;
                    started := now;
                    count_before := b_results;
                    wait until rising_edge(clock);
                    sync_b_request <= false;
                    case n mod 3 is
                        when 0      => wait for 2980 ns - (now - started);
                        when 1      => wait for 3060 ns - (now - started);
                        when others => wait for 3400 ns - (now - started);
                    end case;
                    sync_b_blank <= true;
                    wait for 5 us;
                    wait until rising_edge(clock);
                    sync_b_blank <= false;
                    wait for 8 us;
                    if n mod 3 = 2 then
                        check_equal(b_results - count_before, 1, "blanked after the sample is held: kept");
                    else
                        check_equal(b_results - count_before, 0, "blanked while the sample is taken: dropped");
                    end if;
                end loop;
                for p in 0 to 7 loop
                    bus_read(base + 8 + p, w);
                    check_equal(w, mux_value(p), "position " & integer'image(p) & " still right");
                end loop;

            elsif run("the_positions_in_turn_beside_the_syncs") then
                -- link_sync's requests every 6.25 us (the DHB's period), then the output's every 12.5 us too, with the
                -- card's three positions and with all eight: every position converted, about as often as the others
                wait until is_calibrated for 50 us;
                for round in 0 to 3 loop
                    if round < 2 then bus_write(base + 0, 16#0701#); else bus_write(base + 0, 16#FF01#); end if;
                    wait for 10 us;
                    counts_before := position_results;
                    count_before  := b_results;
                    for k in 0 to 79 loop
                        wait until rising_edge(clock);
                        sync_b_request <= true;
                        wait until rising_edge(clock);
                        sync_b_request <= false;
                        wait for 3 us;
                        if round mod 2 = 1 and k mod 2 = 1 then
                            wait until rising_edge(clock);
                            sync_request <= true;
                            wait until rising_edge(clock);
                            sync_request <= false;
                        end if;
                        wait for 3230 ns;
                    end loop;
                    check(b_results - count_before >= 38, "the second sync's conversions: " & integer'image(b_results - count_before));
                    for p in 0 to 7 loop
                        v := position_results(p) - counts_before(p);
                        if p <= 2 or round >= 2 then
                            check((round < 2 and v >= 12) or (round >= 2 and v >= 4), "position " & integer'image(p) & " in round " & integer'image(round)
                                  & ": " & integer'image(v) & " conversions");
                        else
                            check_equal(v, 0, "a position not enabled");
                        end if;
                        if v > 0 then
                            bus_read(base + 8 + p, w);
                            check_equal(w, mux_value(p), "position " & integer'image(p) & " right");
                        end if;
                    end loop;
                end loop;
                check_equal(wrong_settling, 0, "conversions before the mux settled");
                check_equal(wrong_hold, 0, "mux switched within 100 ns of the sample");

            elsif run("single_position_back_to_back") then
                bus_write(base + 0, 16#0801#);           -- position 3 only
                wait until is_calibrated for 50 us;
                wait for 10 us;
                bus_read(base + 3, first_count);
                started := now;
                wait for 100 us;
                bus_read(base + 3, v);
                info(integer'image(v - first_count) & " conversions in 100 us");
                -- 18 SCLKs of 20 ns plus 40 ns CS high: 2.5 MS/s
                check(v - first_count > 240, "back to back conversions at 2.5 MS/s");
                check_equal(to_integer(latest), mux_value(3), "latest");
                check_equal(mux, std_logic_vector'("011"), "mux stays at 3");

            elsif run("sample_delay_window") then
                -- the window of good sample delays for the SDO delay of the model
                bus_write(base + 2, 76);
                settle_ns <= 76.0 * 5.0;
                wait until is_calibrated for 50 us;
                passing := 0;
                for delay in 0 to 8 loop
                    bus_write(base + 6, delay);
                    wait for 5 us;
                    bus_read(base + 7, first_count);
                    wait for 10 us;
                    bus_read(base + 7, v);
                    good := v = first_count;
                    for p in 0 to 7 loop
                        bus_read(base + 8 + p, w);
                        good := good and w = mux_value(p);
                    end loop;
                    window(delay) := '1' when good else '0';
                    if good then passing := passing + 1; end if;
                end loop;
                info("sample delays 0..8 passing: " & to_string(window));
                check(passing >= 2, "a window of at least two sample delays");
                check(window(1) = '1', "the default sample delay 1 passes");
                -- jumping the delay down and up again while frames run must not stop the ADC
                for i in 0 to 20 loop
                    bus_write(base + 6, 11 * (i mod 2));
                    wait for 130 ns * (1 + i mod 3);
                end loop;
                bus_write(base + 6, 1);
                bus_read(base + 3, first_count);
                wait for 10 us;
                bus_read(base + 3, v);
                check(v - first_count > 20, "conversions go on after changing the delay mid frame");

            elsif run("recalibrate_and_stop") then
                wait until is_calibrated for 50 us;
                wait for 10 us;
                bus_write(base + 0, 16#FF02#);           -- stop and recalibrate
                wait for 20 us;
                bus_read(base + 3, first_count);
                wait for 20 us;
                bus_read(base + 3, v);
                check_equal(v, first_count, "stopped");
                bus_read(base + 4, v);
                check_equal(v mod 2, 1, "calibrated again");
            end if;
        end loop;

        test_runner_cleanup(runner);
        wait;
    end process;

    test_runner_watchdog(runner, 5 ms);

end vunit_simulation;
