LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;
    use ieee.math_real.all;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.supply_sequencer_pkg.all;
    use work.fixed_format_pkg.all;

-- supply_sequencer against a model of what it starts (a millisecond here 100 clocks): the gate
-- supplies all on 5 * sim_ms after held on; a trip latched while they were off, cleared by its pulse
-- (or not, a real one); the boost running 1 * sim_ms after its start, at its reference 20 * sim_ms
-- after (or never), stopping on a stop or a trip (or by itself); the DHB running 5 * sim_ms after its
-- start, held running while dhb_hold or the output is active, stopping on a stop or a trip; the
-- output running 1 * sim_ms after its arm, brought down in 2 * sim_ms on its stop or the stop.
-- Checked: a start in order to idle (the supplies, the trip cleared, the boost, the DHB once the
-- boost is at its reference; the output off), the output on and off from idle, stop, power off,
-- the panel's stop, a trip, the boost not at its reference in time or stopping while up, a DHB
-- that does not run, an output that ends by itself (back to idle), the output on only from idle.
-- The bypass relay: closed only with the boost stopped (held off), the boost started again relay_ms
-- later and the DHB only after it is at its reference again; kept closed through a stop (the next
-- start straight from the boost to the DHB), opened at power off once everything has stopped; not
-- used with relay_ms 0; a boost that does not stop for it ends the start.
-- The output relay for an ordinary output: closed at an arm, the sequencer's or one of the software's own, before the
-- output runs (held armed until output_relay_ms after it) and never on a voltage (then given up), opened at its end, a stop and a trip; not without the DHB;
-- register 8 at 0 not used, and a write to it while the output is on does nothing to that run.
-- The secondary's discharge: from off (the supplies on for it and let go after it) and from running (all of it
-- stopped first), the output relay closed before the bridge starts, never on a voltage, and opened before the bridge stops, no DHB
-- and no boost in it; its time limit, a stop, a power off and a trip.
entity supply_sequencer_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of supply_sequencer_tb is

    constant base : natural := 1340;
    constant sim_ms : time := 100 * 8 ns;     -- the DUT's millisecond
    signal clock : std_logic := '0';
    signal bus_in, bus_out : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_read_data : std_logic_vector(31 downto 0);
    signal bus_read_done : boolean := false;

    signal trip, gates_all_on, boost_running, boost_at_reference, dhb_running, output_running,
           output_active, stop_in : boolean := false;
    signal gates_on, clear_trip, boost_start, dhb_start, dhb_hold, output_arm, output_stop, stop_out : boolean;
    signal boost_hold_off, bypass_relay : boolean;
    signal boost_ignores_hold_off : boolean := false;   -- the boost does not stop for the relay
    signal boost_starts : natural := 0;
    signal t_relay : time := 0 ns;                      -- the relay closed
    signal relay_closed_on_boost : boolean := false;    -- the relay closed with the boost running: never

    -- the model
    signal latched_trip  : boolean := true;    -- latched while the supplies were off
    signal real_trip     : boolean := false;   -- a trip a clear does not clear
    signal boost_never   : boolean := false;   -- the boost never at its reference
    signal boost_fails   : boolean := false;   -- the boost stops by itself
    signal dhb_never     : boolean := false;   -- the DHB does not come to run
    signal finish_output : boolean := false;   -- the output's waveform ends
    signal direct_arm, disarm : boolean := false;       -- the software's own, at the output bridge's registers
    signal relay_unused, run_without_relay : boolean := false;
    signal t_terminal, t_running : time := 0 ns;        -- the output relay closed, the output let run
    signal secondary : real := 130.0;          -- the link, down 1 V a sim_ms with the bridge discharging it
    signal output_discharges, at_zero, output_relay, relay_wrong, beside_discharge : boolean := false;
    signal source_on_terminals : boolean := false;      -- a voltage there from outside
    signal filter_charged     : boolean := false;       -- a trip's
    signal scope_connected    : boolean := false;       -- its ground on ACOUT2: 50 Hz over the open terminal, but with the low sides held on
    signal voltage_over_relay : boolean;
    signal filter_quiet, held_wrongly, was_held, forget_held : boolean := false;
    signal relay_quiet        : boolean := false;       -- as relay_guard: 20 ms after the bridge
    signal closed_on_voltage  : boolean := false;       -- never
    signal t_gates, t_clear, t_boost, t_reference, t_dhb, t_arm : time := 0 ns;

    signal sequencer_in  : supply_sequencer_in_record := supply_sequencer_in_init;
    signal sequencer_out : supply_sequencer_out_record;

begin

    clock <= not clock after 4 ns;

    dut : entity work.supply_sequencer
    generic map(g_base_address => base, g_clocks_a_ms => 100)
    port map(clock, bus_in, bus_out, sequencer_in, sequencer_out);
    sequencer_in <= (trip => trip, gates_all_on => gates_all_on,
                     boost => (running => boost_running, at_reference => boost_at_reference),
                     dhb => (running => dhb_running),
                     output => (running => output_running, active => output_active, relay_quiet => relay_quiet, filter_quiet => filter_quiet,
                                discharge_at_zero => at_zero),
                     secondary_voltage => to_fixed(secondary), stop => stop_in);
    gates_on    <= sequencer_out.gates_on;     clear_trip  <= sequencer_out.clear_trip;
    boost_start <= sequencer_out.boost.start;  dhb_start   <= sequencer_out.dhb.start;
    dhb_hold    <= sequencer_out.dhb.hold;     output_arm  <= sequencer_out.output.arm;
    output_stop <= sequencer_out.output.stop;  stop_out    <= sequencer_out.stop;
    boost_hold_off <= sequencer_out.boost.hold_off;  bypass_relay <= sequencer_out.bypass_relay;
    output_discharges <= sequencer_out.output.discharge;  output_relay <= sequencer_out.output_relay;

    -- the output relay closed and the output run, for their order
    terminal_watch : process(clock)
        variable before : boolean := false;
    begin
        if rising_edge(clock) then
            if output_relay and not before and not output_discharges then
                t_terminal <= now;
            end if;
            if output_relay and not before and (output_running or voltage_over_relay) then
                closed_on_voltage <= true;
            end if;
            before := output_relay;
            if output_running and dhb_running and not output_relay and not relay_unused then
                run_without_relay <= true;
            end if;
        end if;
    end process;

    quiet : process(clock)
        variable count, filter_count : natural := 0;
    begin
        if rising_edge(clock) then
            filter_count := 0 when output_running or filter_charged else minimum(filter_count + 1, 2000);
            filter_quiet <= filter_count = 2000;
            if forget_held then
                was_held <= false;
            end if;
            if sequencer_out.output.hold_low then
                was_held <= true;
                if output_running or filter_charged or output_discharges or not dhb_running then
                    held_wrongly <= true;
                end if;
            end if;
            count := 0 when output_running or voltage_over_relay else minimum(count + 1, 2000);
            relay_quiet <= count = 2000;
        end if;
    end process;

    voltage_over_relay <= source_on_terminals or filter_charged or (scope_connected and not sequencer_out.output.hold_low);

    -- the link's voltage, and what must never be in a discharge
    link : process(clock)
        variable no_dhb : natural := 0;
    begin
        if rising_edge(clock) then
            if output_discharges and output_running then
                secondary <= realmax(0.0, secondary - 0.01);
            elsif dhb_running then
                secondary <= 130.0;
            end if;
            -- (an ordinary output's relay opens a clock or two after the DHB stops)
            no_dhb := 0 when dhb_running else minimum(no_dhb + 1, 10);
            if output_relay and no_dhb > 3 and not output_discharges then
                relay_wrong <= true;
            end if;
            if output_discharges and (dhb_start or boost_start) then
                beside_discharge <= true;
            end if;
        end if;
    end process;

    relay_watch : process(clock)
        variable before : boolean := false;
    begin
        if rising_edge(clock) then
            if bypass_relay and not before then
                t_relay <= now;
                if boost_running then
                    relay_closed_on_boost <= true;
                end if;
            end if;
            before := bypass_relay;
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

    trip <= latched_trip or real_trip;

    model : process
    begin
        wait until rising_edge(clock);
        -- the supplies
        if gates_on and not gates_all_on then
            wait for 5 * sim_ms;
            if gates_on then gates_all_on <= true; t_gates <= now; end if;
        elsif not gates_on then
            gates_all_on <= false;
        end if;
    end process;

    trips : process(clock)
    begin
        if rising_edge(clock) then
            if clear_trip then
                latched_trip <= false;
                t_clear <= now;
            end if;
            if not gates_on then
                latched_trip <= true;
            end if;
        end if;
    end process;

    boost : process
    begin
        wait until rising_edge(clock) and boost_start and not boost_hold_off;
        t_boost <= now;
        boost_starts <= boost_starts + 1;
        wait for 1 * sim_ms;
        boost_running <= true;
        if not boost_never then
            wait for 20 * sim_ms;
            boost_at_reference <= true;
            t_reference <= now;
        end if;
        wait until rising_edge(clock) and (stop_out or trip or boost_fails
                                           or (boost_hold_off and not boost_ignores_hold_off));
        boost_running <= false;
        boost_at_reference <= false;
    end process;

    dhb : process
    begin
        wait until rising_edge(clock) and dhb_start;
        t_dhb <= now;
        if not dhb_never then
            wait for 5 * sim_ms;
            dhb_running <= true;
            -- running while held (the supply up) or the output active; a stop or a trip stops it
            wait until rising_edge(clock) and (stop_out or trip or not (dhb_hold or output_active));
            if stop_out and output_active then
                wait until not output_active;
            end if;
            dhb_running <= false;
        end if;
    end process;

    output : process
        variable discharged : boolean;
    begin
        loop
            wait until rising_edge(clock) and (output_arm or direct_arm);
            t_arm <= now;
            output_active <= true;
            wait until rising_edge(clock);
            discharged := output_discharges;
            exit when discharged;
            -- armed until allowed, as output_bridge_driver; a stop or a trip disarms it
            wait until rising_edge(clock) and ((sequencer_out.output_allowed and dhb_running) or stop_out or output_stop or trip or disarm);
            exit when sequencer_out.output_allowed and dhb_running and not (stop_out or output_stop or trip);
            output_active <= false;
        end loop;
        t_running <= now;
        wait for 1 * sim_ms;
        output_running <= true;
        discharged := output_discharges;
        if discharged then
            wait until rising_edge(clock) and (not output_discharges or trip) for 3 * sim_ms;
            at_zero <= output_discharges and not trip;
            if output_discharges and not trip then
                wait until rising_edge(clock) and (not output_discharges or trip);
            end if;
            at_zero <= false;
        else
            wait until rising_edge(clock) and (stop_out or output_stop or finish_output or trip);
        end if;
        if not trip and not discharged then
            wait for 2 * sim_ms;      -- brought down
        end if;
        output_running <= false;
        output_active  <= false;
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

        procedure read_state(s, w : out natural) is
            variable v : integer;
        begin
            bus_read(base, v);
            s := v mod 16;
            w := (v / 4096) mod 16;
        end procedure;

        procedure check_why(expected : natural; what : string) is
            variable s, w : natural;
        begin
            read_state(s, w);
            check_equal(w, expected, what);
        end procedure;

        procedure wait_state(expected : natural; limit : time) is
            constant until_time : time := now + limit;
            variable s, w : natural;
        begin
            loop
                read_state(s, w);
                exit when s = expected or now >= until_time;
                wait for 20 us;
            end loop;
            check_equal(s, expected, "the state");
        end procedure;

        -- a start to idle: the boost and the DHB up, the output off
        procedure start_to_idle is
        begin
            bus_write(base, 1);
            wait_state(6, 500 * sim_ms);
            check(gates_on, "the supplies held on");
            check(t_gates < t_clear and t_clear < t_boost and t_reference < t_dhb,
                  "in order: the supplies " & time'image(t_gates) & ", the trip cleared " & time'image(t_clear) &
                  ", the boost " & time'image(t_boost) & ", at its reference " & time'image(t_reference) &
                  ", the DHB " & time'image(t_dhb));
            check(t_clear - t_gates >= 200 * sim_ms, "the supplies settled 200 * sim_ms first");
            check(t_dhb - t_reference >= 50 * sim_ms, "the boost at its reference 50 * sim_ms first");
            check(not relay_closed_on_boost, "the relay never closed with the boost running");
            check(not trip and boost_running and dhb_running, "idle: the boost and the DHB running, no trip");
            check(not output_active, "the output off");
        end procedure;

        procedure output_on is
        begin
            bus_write(base, 8);
            wait_state(8, 130 * sim_ms);
            check(output_running and dhb_running and boost_running, "running: the output on the DHB, the boost");
            check(output_relay or relay_unused, "the output relay closed");
            check(not run_without_relay, "never running with the relay open");
        end procedure;

        procedure nothing_left(what : string) is
        begin
            check(not output_active and not output_relay and not output_discharges and not dhb_running and not boost_running,
                  what & ": all of it off, the output relay open");
            check(not relay_wrong and not closed_on_voltage, "the output relay closed only on no voltage, the bridge off");
            check(not beside_discharge, "neither the DHB nor the boost started in a discharge");
        end procedure;

        variable v : integer;
        variable boost_starts_before : natural;
        variable state_now, why_now : natural;
    begin
        test_runner_setup(runner, runner_cfg);
        wait for 100 ns;

        while test_suite loop
            if run("the_bypass_relay_closes_with_the_boost_stopped") then
                start_to_idle;
                check(bypass_relay, "the relay closed");
                check_equal(boost_starts, 2, "the boost started twice");
                check(t_relay > 0 ns and t_boost - t_relay >= 100 * sim_ms,
                      "the boost started again relay_ms after the relay: " & time'image(t_boost - t_relay));
                check(t_relay < t_boost and t_boost < t_reference and t_reference < t_dhb,
                      "the relay, the boost again, at its reference, then the DHB");
                -- a stop keeps it; the next start goes from the boost straight to the DHB
                bus_write(base, 2);
                wait_state(0, 20 * sim_ms);
                bus_read(base, v);
                check_equal((v / 512) mod 2, 1, "the register: the relay closed after a stop");
                check(bypass_relay and not boost_running, "stopped: the relay kept closed");
                start_to_idle;
                check_equal(boost_starts, 3, "one boost start with the relay closed");
                -- power off from idle: the relay opened only when everything has stopped
                bus_write(base, 4);
                wait until rising_edge(clock) and not bypass_relay for 20 * sim_ms;
                check(not bypass_relay, "power off: the relay opened");
                check(not boost_running and not dhb_running, "and only with the boost and the DHB stopped");
                wait_state(0, 20 * sim_ms);

            elsif run("the_bypass_relay_not_used") then
                bus_write(base + 4, 0);
                start_to_idle;
                check(not bypass_relay and t_relay = 0 ns, "relay_ms 0: never closed");
                check_equal(boost_starts, 1, "one boost start");

            elsif run("the_boost_not_stopping_for_the_relay") then
                boost_ignores_hold_off <= true;
                bus_write(base, 1);
                wait_state(10, 300 * sim_ms);
                wait_state(0, 150 * sim_ms);
                check_why(9, "the boost not stopped for the relay");
                check(not bypass_relay and t_dhb = 0 ns, "the relay not closed, the DHB not started");

            elsif run("a_trip_while_the_relay_closes") then
                bus_write(base, 1);
                wait_state(11, 300 * sim_ms);
                real_trip <= true;
                wait_state(0, 20 * sim_ms);
                check_why(1, "ended by a trip");
                check(t_dhb = 0 ns and not boost_running, "the DHB not started, the boost off");
                real_trip <= false;

            elsif run("starts_to_idle_in_order_the_output_on_and_off_and_stops") then
                start_to_idle;
                wait for 10 * sim_ms;
                check(dhb_running and not output_active, "idle holds: the DHB on, the output off");
                output_on;
                bus_write(base, 16);
                wait_state(6, 10 * sim_ms);
                check(not output_active and dhb_running and boost_running, "the output off: idle again");
                bus_write(base, 2);
                wait_state(0, 20 * sim_ms);
                check(not output_active and not dhb_running and not boost_running, "stopped: all of it");
                check(gates_on, "the supplies kept on");
                check_why(0, "a stop");
                -- and again, the supplies already on, then power off from running
                start_to_idle;
                output_on;
                bus_write(base, 4);
                wait_state(0, 20 * sim_ms);
                check(not gates_on and not dhb_running and not output_active and not boost_running,
                      "power off: stopped, the supplies let go");

            elsif run("the_output_on_only_from_idle") then
                bus_write(base, 8);
                wait for 20 * sim_ms;
                check(t_arm = 0 ns and not gates_on, "off: the output on does nothing");

            elsif run("the_panel_stop") then
                start_to_idle;
                output_on;
                wait until rising_edge(clock);
                stop_in <= true;
                wait until rising_edge(clock);
                stop_in <= false;
                wait_state(0, 20 * sim_ms);
                check(not output_active and not dhb_running and not boost_running and gates_on,
                      "stopped by the panel, the supplies on");

            elsif run("a_trip_while_running") then
                start_to_idle;
                output_on;
                real_trip <= true;
                wait_state(0, 20 * sim_ms);
                check_why(1, "ended by a trip");
                -- a start with the trip still there: through the supplies and their settling,
                -- then ended by it again
                bus_write(base, 1);
                wait for 2 * sim_ms;
                check_why(0, "a new start");
                wait_state(0, 300 * sim_ms);
                check_why(1, "ended by the trip again");
                check(not dhb_running and not output_active and not boost_running, "nothing started");
                real_trip <= false;

            elsif run("a_real_trip_stops_the_start") then
                real_trip <= true;
                bus_write(base, 1);
                wait_state(0, 300 * sim_ms);
                check_why(1, "a trip that the clear did not clear");
                check(t_boost = 0 ns and t_dhb = 0 ns, "neither the boost nor the DHB started");

            elsif run("the_boost_not_at_its_reference") then
                boost_never <= true;
                bus_write(base + 3, 100);
                bus_write(base, 1);
                wait_state(0, 400 * sim_ms);
                check_why(6, "the boost not at its reference in time");
                check(t_dhb = 0 ns and not boost_running, "the DHB never started, the boost stopped");

            elsif run("the_boost_stopping_while_up") then
                start_to_idle;
                boost_fails <= true;
                wait_state(0, 20 * sim_ms);
                check_why(7, "the boost stopped by itself");
                check(not dhb_running and not output_active, "all of it stopped");
                boost_fails <= false;

            elsif run("the_dhb_not_running") then
                dhb_never <= true;
                bus_write(base + 2, 50);
                bus_write(base, 1);
                wait_state(0, 600 * sim_ms);
                check_why(3, "the DHB not running in time");
                check(t_arm = 0 ns and not boost_running, "the output never armed, the boost stopped");

            elsif run("the_output_relay_closes_before_the_output_runs") then
                start_to_idle;
                check(not output_relay, "idle: the relay open");
                output_on;
                check(t_running - t_terminal >= 50 * sim_ms and t_running - t_terminal < 52 * sim_ms,
                      "50 ms closed before the output runs: " & time'image(t_running - t_terminal));
                bus_read(base, v);
                check_equal((v / 2048) mod 2, 1, "the register: closed");
                -- a write while it runs changes nothing in this run
                bus_write(base + 8, 0);
                wait for 5 * sim_ms;
                check(output_relay and output_running, "register 8 at 0 while running: the relay kept");
                bus_write(base + 8, 20);
                bus_write(base, 16);
                wait_state(6, 10 * sim_ms);
                check(not output_relay and dhb_running, "the output off: the relay open, still idle");
                output_on;
                check(t_running - t_terminal >= 20 * sim_ms and t_running - t_terminal < 22 * sim_ms, "the new time, 20 ms");
                -- a stop, then a start and a trip
                bus_write(base, 2);
                wait_state(0, 20 * sim_ms);
                check(not output_relay, "stopped: open");
                start_to_idle;
                output_on;
                real_trip <= true;
                wait until rising_edge(clock) and not output_relay for 4 * 8 ns;
                check(not output_relay, "a trip: open at once");
                real_trip <= false;
                check(not relay_wrong, "closed only for an output on the DHB");

            elsif run("the_output_relay_with_the_softwares_own_arm") then
                -- in a start, without the DHB: armed, the relay left open
                dhb_never <= true;
                bus_write(base, 1);
                wait_state(5, 500 * sim_ms);
                wait until rising_edge(clock);
                direct_arm <= true;
                wait until rising_edge(clock);
                direct_arm <= false;
                wait for 80 * sim_ms;
                check(output_active and not output_relay and not output_running, "no DHB: armed, the relay open");
                wait until rising_edge(clock);
                disarm <= true;
                wait until rising_edge(clock);
                disarm <= false;
                bus_write(base, 2);
                wait_state(0, 20 * sim_ms);
                dhb_never <= false;
                -- at idle, the sequencer not told
                start_to_idle;
                for k in 1 to 2 loop
                    wait until rising_edge(clock);
                    direct_arm <= true;
                    wait until rising_edge(clock);
                    direct_arm <= false;
                    wait until rising_edge(clock) and output_running for 130 * sim_ms;
                    check(output_running and output_relay, "running, the relay closed");
                    check(t_running - t_terminal >= 50 * sim_ms, "50 ms before");
                    read_state(state_now, why_now);
                    check_equal(state_now, 6, "the sequencer at idle");
                    finish_output <= true;
                    wait until rising_edge(clock) and not output_active for 5 * sim_ms;
                    finish_output <= false;
                    wait for 5 * 8 ns;
                    check(not output_relay and dhb_running, "ended: the relay open");
                end loop;
                -- stopped while the relay closes
                direct_arm <= true;
                wait until rising_edge(clock);
                direct_arm <= false;
                wait for 60 * sim_ms;
                check(output_relay and not output_running, "closing");
                bus_write(base, 2);
                wait_state(0, 20 * sim_ms);
                check(not output_relay and not output_active, "stopped: open, the output never run");
                check(not run_without_relay and not relay_wrong, "never otherwise");

            elsif run("the_output_relay_not_used") then
                relay_unused <= true;
                bus_write(base + 8, 0);
                start_to_idle;
                output_on;
                check(t_running - t_arm < 1 * sim_ms and t_terminal = 0 ns, "the output not held, the relay never closed");
                bus_write(base + 8, 50);
                wait for 60 * sim_ms;
                check(output_running and not output_relay, "a write while running: this run as it was");

            elsif run("a_discharge_from_off") then
                bus_write(base, 32);
                wait until rising_edge(clock) and output_relay for 300 * sim_ms;
                check(output_relay and not output_running, "the output relay closed, the bridge off");
                v := now / sim_ms;
                wait_state(13, 100 * sim_ms);
                check(t_arm / sim_ms - v >= 49, "the bridge started once the contacts have closed");
                check(t_clear - t_gates >= 200 * sim_ms and t_arm > t_clear, "the supplies settled, the trip cleared, then the bridge");
                bus_read(base, v);
                check_equal(v mod 16, 13, "discharging");
                check_equal((v / 1024) mod 4, 3, "the register: a discharge, the output relay closed");
                wait until rising_edge(clock) and not output_relay for 300 * sim_ms;
                check(secondary < 10.0 and output_running, "the link under 10 V, the relay opened with the bridge still on");
                wait_state(0, 40 * sim_ms);
                nothing_left("done");
                check_why(0, "done");
                check(not gates_on, "the supplies let go");
                check(t_boost = 0 ns and t_dhb = 0 ns, "neither the boost nor the DHB ever started");
                -- a start after it as any
                start_to_idle;

            elsif run("a_discharge_from_running_and_without_the_relay") then
                bus_write(base + 7, 0);
                start_to_idle;
                output_on;
                bus_write(base, 32);
                wait_state(13, 300 * sim_ms);
                check(not dhb_running and not boost_running, "the DHB and the boost stopped first");
                wait until rising_edge(clock) and output_relay for 10 * sim_ms;
                check(not output_relay, "register 7 at 0: the relay open");
                wait_state(0, 300 * sim_ms);
                nothing_left("done");
                check(secondary < 10.0, "discharged");
                -- the supplies were on by a start: kept on, as after a stop
                check(gates_on, "the supplies kept");

            elsif run("a_stop_on_the_clock_a_discharge_begins") then
                stop_in <= true;
                bus_write(base, 32);
                wait until rising_edge(clock);
                stop_in <= false;
                wait for 400 * sim_ms;
                check(not gates_on and t_boost = 0 ns and t_arm = 0 ns, "nothing begun, above all no start");
                -- and on every clock around the one at off between the stop before a discharge and the discharge (some
                -- 100 clocks after the stop's pulse: the ms the stopping takes at least)
                for clocks in 90 to 110 loop
                    start_to_idle;
                    boost_starts_before := boost_starts;
                    bus_write(base, 32);
                    wait until rising_edge(clock) and stop_out for 100 ns;
                    for k in 1 to clocks loop
                        wait until rising_edge(clock);
                    end loop;
                    stop_in <= true;
                    wait until rising_edge(clock);
                    stop_in <= false;
                    wait for 300 * sim_ms;
                    check_equal(boost_starts, boost_starts_before, "no start, the stop " & integer'image(clocks) & " clocks on");
                    nothing_left("stopped");
                end loop;

            elsif run("a_discharge_not_done_in_time") then
                bus_write(base + 6, 50);
                bus_write(base, 32);
                wait_state(13, 300 * sim_ms);
                wait_state(0, 100 * sim_ms);
                check_why(10, "not discharged in time");
                check(secondary > 10.0, "the link not empty");
                nothing_left("ended by its time");

            elsif run("a_discharge_stopped_powered_off_or_tripped") then
                for way in 0 to 4 loop
                    if way = 3 then
                        bus_write(base + 7, 1);
                    end if;
                    bus_write(base, 32);
                    wait until rising_edge(clock) and output_relay for 300 * sim_ms;
                    check(output_relay, "the relay closed");
                    if way /= 4 then        -- (4: while its contacts close)
                        wait until rising_edge(clock) and output_running for 100 * sim_ms;
                        check(output_running, "discharging");
                    end if;
                    case way is
                        when 0 | 4 => bus_write(base, 2);
                        when 1 => bus_write(base, 4);
                        when 2 =>
                            wait until rising_edge(clock);
                            stop_in <= true;
                            wait until rising_edge(clock);
                            stop_in <= false;
                        when others => real_trip <= true;
                    end case;
                    wait until rising_edge(clock) and not output_relay for 10 * 8 ns;
                    check(not output_relay and not output_discharges, "the bridge off, the relay opened at once");
                    wait_state(0, 20 * sim_ms);
                    nothing_left("way " & integer'image(way));
                    check(not gates_on, "the supplies let go");
                    if way = 3 then
                        check_why(1, "ended by a trip");
                    else
                        check_why(0, "a stop");
                    end if;
                    real_trip <= false;
                    wait for 300 * sim_ms;
                    check(not output_active and not gates_on, "and not again by itself");
                end loop;

            elsif run("the_output_relay_never_closed_on_a_voltage") then
                start_to_idle;
                source_on_terminals <= true;
                -- the sequencer's output on, then the software's own arm: given up after 500 ms, what is up stays up
                for k in 1 to 2 loop
                    if k = 1 then
                        bus_write(base, 8);
                    else
                        wait until rising_edge(clock);
                        direct_arm <= true;
                        wait until rising_edge(clock);
                        direct_arm <= false;
                    end if;
                    wait for 490 * sim_ms;
                    check(output_active and not output_relay and not output_running, "armed, waiting, the relay open");
                    wait for 20 * sim_ms;
                    check(not output_active and not output_relay and not output_running, "given up: disarmed");
                    check(dhb_running and boost_running, "the DHB and the boost on");
                    wait_state(6, 5 * sim_ms);
                    check_why(12, "a voltage over the relay");
                end loop;
                -- the voltage gone while it waits: closed 20 ms later, and the output runs
                bus_write(base, 8);
                check_why(0, "a new try");
                wait for 200 * sim_ms;
                source_on_terminals <= false;
                wait for 15 * sim_ms;
                check(not output_relay, "not at once");
                wait_state(8, 130 * sim_ms);
                check(output_relay and output_running and not run_without_relay, "running");
                -- a trip that leaves the filter charged: the discharge without the relay
                real_trip <= true;
                filter_charged <= true;
                wait_state(0, 20 * sim_ms);
                forget_held <= true;
                wait for 100 ns;
                forget_held <= false;
                real_trip <= false;
                bus_write(base, 32);
                wait_state(13, 400 * sim_ms);
                check(not output_relay, "the discharge begins with the relay open");
                wait until rising_edge(clock) and output_relay for 50 * sim_ms;
                check(not output_relay, "and goes on so");
                wait_state(0, 300 * sim_ms);
                nothing_left("done");
                check(secondary < 10.0, "discharged");
                -- up again with the filter charged: given up without the low sides held on, which would short it
                start_to_idle;
                bus_write(base, 8);
                wait for 510 * sim_ms;
                check(not output_active and not output_relay, "given up");
                check_why(12, "a voltage over the relay");
                check(not was_held and not held_wrongly, "the low sides never on with the filter charged");

            elsif run("the_low_sides_held_on_with_a_scopes_ground_on_the_output") then
                scope_connected <= true;
                start_to_idle;
                check(not was_held, "idle: not held");
                output_on;
                check(was_held and not sequencer_out.output.hold_low, "held on for the relay, let go for the bridge");
                check(t_running - t_terminal >= 50 * sim_ms and t_running - t_terminal < 53 * sim_ms, "the relay's time");
                check(t_terminal - t_arm >= 24 * sim_ms, "looked at with the low sides on first: " & time'image(t_terminal - t_arm));
                bus_write(base, 16);
                wait_state(6, 10 * sim_ms);
                -- a trip while held: off the next clock
                wait for 25 * sim_ms;
                bus_write(base, 8);
                wait until rising_edge(clock) and sequencer_out.output.hold_low for 40 * sim_ms;
                check(sequencer_out.output.hold_low, "held on");
                bus_read(base, v);
                check_equal((v / 16) mod 2, 1, "the register: held on");
                wait for 5 * sim_ms;
                real_trip <= true;
                wait until rising_edge(clock);
                wait for 1 ns;
                check(not sequencer_out.output.hold_low, "a trip: let go at once");
                wait_state(0, 20 * sim_ms);
                real_trip <= false;
                check(not output_relay and not held_wrongly and not closed_on_voltage and not run_without_relay, "never otherwise");

            elsif run("the_output_off_while_its_relay_closes") then
                bus_write(base + 8, 200);
                start_to_idle;
                for way in 0 to 1 loop            -- the output off, the software's stop at the bridge
                    -- before the relay closes, and with it closed
                    for closed in 0 to 1 loop
                        bus_write(base, 8);
                        if closed = 1 then
                            wait until rising_edge(clock) and output_relay for 100 * sim_ms;
                        end if;
                        if closed = 0 then
                            wait for 10 * sim_ms;
                        else
                            wait for 50 * sim_ms;
                        end if;
                        check(output_active and not output_running and output_relay = (closed = 1), "armed, waiting");
                        if way = 0 then
                            bus_write(base, 16);
                        else
                            disarm <= true;
                            wait for 100 ns;
                            disarm <= false;
                        end if;
                        wait_state(6, 3 * sim_ms);
                        check(not output_active and not output_relay and not sequencer_out.output.hold_low, "off, open, let go");
                        wait for 900 * sim_ms;
                        check(not output_running and dhb_running and boost_running and gates_on, "nothing more, the supply at idle");
                        check_why(0, "nothing ended");
                    end loop;
                end loop;
                bus_write(base + 8, 50);
                output_on;
                check(output_running and output_relay, "on again after them");

            elsif run("an_output_that_ends_by_itself") then
                start_to_idle;
                output_on;
                finish_output <= true;
                wait_state(6, 20 * sim_ms);
                check(dhb_running and boost_running and not output_active, "back at idle, the DHB and the boost on");
                check_why(0, "nothing ended");
            end if;
        end loop;

        test_runner_cleanup(runner);
        wait;
    end process;

    test_runner_watchdog(runner, 5 sec);

end vunit_simulation;
