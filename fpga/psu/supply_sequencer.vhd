library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.fixed_format_pkg.all;
    use work.supply_sequencer_pkg.all;

-- The supply's start and stop, in order, whatever the software does in between:
--
--   start: the gate driver supplies held on (gate_power brings them up one at a time), and once
--          all are on, settle_ms for the current modulators they power; then the trip latched
--          while they were off (the modulators' nonsense) cleared, and 10 ms later, still no
--          trip, the input boost started (its reference, ramp and limits as its registers have
--          them); once the primary DC link is at the reference (boost_at_reference for 50 ms),
--          the precharge resistor's bypass relay closed, so that it closes on no current: the
--          reference is above the input's voltage, so with the link there the input bridge's
--          diodes block. The boost stopped and held off (boost.hold_off), and once it no longer
--          runs the relay closed (bypass_relay); relay_ms later (its contacts closed, the link
--          still above the input: the auxiliary supply alone discharges it) the boost started
--          again, now through the relay, and once the link is at the reference again (50 ms),
--          the DHB started (its precharge, as dhb_test's registers have it), held running from
--          then on (dhb_hold); once it runs: idle, the boost and the DHB up, the output off.
--          The relay stays closed through a stop and a start's end (a start with it closed
--          goes from the boost straight to the DHB) and opens at power off, once everything
--          has stopped (the auxiliary supply's current alone to break). relay_ms 0: the relay
--          not used (never closed).
--   output on (from idle): the output bridge armed (as output_bridge_test's registers have it);
--          once it runs: running. Output off: the output stopped (a closed loop brought down
--          first, output_stop), back to idle once it is no longer active; so too when it finishes
--          by itself (its waveform's end). Also while the output still waits for its relay: it never runs then. So
--          too the software's stop at the output bridge's own registers.
--   stop:  the bus's stop, or stop_in (the face panel's STOP): stop_out pulsed (the output
--          brought down, then the DHB stopped, the boost held off, as the panel's stop does);
--          the supplies stay on.
--   power off: the supplies let go (with a stop first).
--   the output relay (between the output filter and the terminal), whoever arms the output (the output on, or the
--          software's tests and waveforms at the output bridge's own registers): closed once the output is armed with
--          the DHB running, and the output held armed (output_allowed) until output_relay_ms later, so that the
--          contacts close before the bridge switches. Never closed on a voltage: with the filter at 0 V
--          (output.filter_quiet) both of the bridge's low side switches are held on (output.hold_low), which ties
--          ACOUT2 to the link's negative side: floating, a scope's or a load's ground on it moves it at 50 Hz against
--          the open terminal ACOUT1 (10 V on the bench). With them on for hold_check_ms and with output.relay_quiet
--          (relay_guard: both the relay's sides at 0 V) it closes; they are let go release_clocks before the bridge may
--          start. Not so within blocked_ms: the output disarmed, 12 as
--          why, and what is up stays up; a filter that a trip left charged is emptied by a discharge. The relay is
--          opened as soon as the output is no longer active, or at a trip. Register 8 at 0: left open, and the output not held. Its value is taken with the output off.
--   discharge: the secondary DC link emptied by the output bridge's own losses. What is up is stopped first; the
--          supplies held on, settled and the trip cleared as in a start; then, the DHB and the boost kept off
--          (output.discharge), the output bridge switches at its constant 40 kHz with an output of 0 V
--          (output_bridge_test's discharge). The output relay is closed (register 7) before the bridge starts, if it has
--          no voltage over it; else, a trip having left the filter charged, it stays open. Done when the link has been under register 5 for 50 ms: the relay opened, and
--          open_relay_ms later the bridge off; so too after register 6's time, with 10 as why. A stop, a
--          power off or a trip ends it at once. The supplies are let go at its end if it brought them on.
--          Nothing of the software's is needed until it is done. A link over the trip's voltage is not
--          discharged: the trip comes again when it is cleared.
--
-- A trip in a start or while up ends it (the trip itself stops everything); so does a step not
-- done in its time (the supplies 2 s, the boost boost_ms, the DHB dhb_ms, the output 100 ms and its relay's time), and
-- the boost or the DHB stopping by itself while up (the boost's watchdog or overvoltage stop),
-- stopping what had started. Why the last start ended is kept.
--
-- register map, offsets from g_base_address
--   0  W  bit0 start (when off), bit1 stop, bit2 power off, bit3 output on (when idle),
--         bit4 output off, bit5 discharge (alone; from any state)
--      R  bits 3:0 the state (0 off, 1 the supplies coming on, 2 settling, 3 the trip checked,
--         4 the boost starting, 5 the DHB starting, 6 idle, 7 the output starting, 8 running,
--         9 stopping, 10 the boost stopping for the relay, 11 the relay closing, 12 the boost
--         starting again, 13 discharging, 14 the output relay opening after it), bit 8 the supplies held
--         on, bit 9 the bypass relay closed, bit 4 the output bridge's low sides held on, bit 10 a discharge asked or going on, bit 11 the output relay closed,
--         bits 15:12 why the last start ended (0 none
--         or a stop, 1 a trip, 2 the supplies not on in time, 3 the DHB not running in time,
--         4 the output not running in time, 6 the boost not at its reference in time, 7 the
--         boost stopped by itself, 8 the DHB stopped by itself, 9 the boost not stopped for the
--         relay in 100 ms, 10 the secondary not discharged in time, 11 the DHB or the boost not off for the
--         discharge, 12 the output not started: a voltage over its relay)
--   1  RW settle time after the supplies are on, ms (200)
--   2  RW the DHB's time to run, ms (2000)
--   3  RW the boost's time to the reference, ms (3000), each time
--   4  RW the bypass relay's time to close, ms (100); 0: the relay not used
--   5  RW the discharge's end, V on the secondary DC link, 20 fractional bits (10.0)
--   6  RW its longest time, ms, 20 bits (120000)
--   7  RW bit0 the output relay closed during a discharge (1)
--   8  RW the output relay's time to close, ms (50), 10 bits; 0: the relay not used for the output
entity supply_sequencer is
    generic(
        g_base_address : natural := 1340;
        g_clocks_a_ms  : natural := 125000
    );
    port(
        clock          : in std_logic;
        bus_in         : in fpga_interconnect_record;
        bus_out        : out fpga_interconnect_record;
        -- supply_sequencer_pkg's records
        sequencer_in   : in supply_sequencer_in_record;
        sequencer_out  : out supply_sequencer_out_record := supply_sequencer_out_init
    );
end entity supply_sequencer;

architecture rtl of supply_sequencer is

    -- the register's state numbers: new states at the end
    type state_type is (s_off, s_gates, s_settle, s_check, s_boost, s_dhb, s_idle, s_output, s_running,
                        s_stopping, s_boost_off, s_relay, s_boost_again, s_discharge, s_discharge_end);
    signal state : state_type := s_off;

    function to_slv(n : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(n, 32));
    end function;

    function bit_of(b : boolean) return std_logic is
    begin
        if b then return '1'; end if;
        return '0';
    end function;

    constant at_reference_ms : natural := 50;
    constant discharged_ms   : natural := 50;    -- the link under its end this long: discharged
    constant blocked_ms      : natural := 500;   -- an armed output waits so long for no voltage over its relay
    constant hold_check_ms   : natural := 25;    -- the low sides held on before the relay closes: longer than relay_guard's 20
    constant release_clocks  : natural := 125;   -- and off before the bridge starts, 1 us
    constant close_relay_ms  : natural := 50;    -- the output relay's contacts closed, for a discharge
    constant open_relay_ms   : natural := 20;    -- the output relay's contacts open

    signal settle_r   : std_logic_vector(31 downto 0) := to_slv(200);
    signal dhb_ms_r   : std_logic_vector(31 downto 0) := to_slv(2000);
    signal boost_ms_r : std_logic_vector(31 downto 0) := to_slv(3000);
    signal relay_ms_r : std_logic_vector(31 downto 0) := to_slv(100);
    signal relay_on   : boolean := false;
    signal discharge_end_r   : std_logic_vector(31 downto 0) := std_logic_vector(to_fixed(10.0));
    signal discharge_ms_r    : std_logic_vector(31 downto 0) := to_slv(120000);
    signal discharge_relay_r : std_logic_vector(31 downto 0) := to_slv(1);
    signal discharging       : boolean := false;   -- asked or going on
    signal release_after     : boolean := false;   -- the discharge brought the supplies on: let go after it
    signal output_relay_on   : boolean := false;   -- a discharge's
    signal output_relay_ms_r : std_logic_vector(31 downto 0) := to_slv(50);
    signal terminal_used     : boolean := false;   -- the output's: used in this run (register 8, taken with the output off)
    signal terminal_on       : boolean := false;   -- closed
    signal terminal_hold     : boolean := false;   -- the bridge's low sides held on
    signal hold_ms           : natural range 0 to hold_check_ms := 0;     -- ms of it
    signal terminal_release  : natural range 0 to release_clocks := 0;    -- clocks since
    signal terminal_ready    : boolean := false;   -- and its contacts too, or it is not used
    signal terminal_clocks   : natural range 0 to g_clocks_a_ms - 1 := 0;
    signal terminal_ms       : natural range 0 to 1023 := 0;    -- ms of the closing, before it of the wait for no voltage
    signal output_armed      : boolean := false;   -- seen active since the output on
    signal terminal_blocked  : boolean := false;   -- a clock: given up
    signal bridge_discharges : boolean;
    signal discharge_time    : natural range 0 to 2**20 - 1 := 0;       -- ms of the discharge
    signal low_count         : natural range 0 to discharged_ms := 0;   -- ms under the discharge's end in a row
    signal hold      : boolean := false;
    signal why       : natural range 0 to 15 := 0;
    signal ms_count  : natural range 0 to g_clocks_a_ms - 1 := 0;
    signal elapsed   : natural range 0 to 65535 := 0;     -- ms in this state
    signal at_reference_count : natural range 0 to at_reference_ms := 0;   -- ms at the reference
    signal pulse_clear, pulse_boost, pulse_dhb, pulse_arm, pulse_output_stop, pulse_stop : boolean := false;

    -- sequencer_out's fields: registers, false at power up
    signal gates_on, clear_trip, boost_start, boost_hold_off, dhb_start, dhb_hold, output_arm, output_stop,
           stop_out : boolean := false;

begin

    sequencer_out <= (gates_on => gates_on, clear_trip => clear_trip,
                      boost => (start => boost_start, hold_off => boost_hold_off),
                      dhb => (start => dhb_start, hold => dhb_hold),
                      output => (arm => output_arm, stop => output_stop, hold_low => terminal_hold and sequencer_in.dhb.running and not sequencer_in.trip,
                                 discharge => bridge_discharges), stop => stop_out,
                      bypass_relay => relay_on, output_allowed => terminal_ready,
                      output_relay => output_relay_on or terminal_on);

    gates_on    <= hold;
    clear_trip  <= pulse_clear;
    boost_start <= pulse_boost;
    boost_hold_off <= state = s_boost_off or state = s_relay;
    dhb_start   <= pulse_dhb;
    dhb_hold    <= state = s_dhb or state = s_idle or state = s_output or state = s_running;
    output_arm  <= pulse_arm;
    output_stop <= pulse_output_stop;
    stop_out    <= pulse_stop;
    bridge_discharges <= discharging and (state = s_check or state = s_discharge or state = s_discharge_end);

    process(clock)
        procedure go(next_state : state_type) is
        begin
            state    <= next_state;
            elapsed  <= 0;
            ms_count <= 0;
        end procedure;

        -- a start ended: what had started stopped
        procedure fail(reason : natural) is
        begin
            why        <= reason;
            pulse_stop <= true;
            discharging     <= false;
            output_relay_on <= false;
            go(s_stopping);
        end procedure;

        -- up (idle or running): a trip, or the boost or the DHB stopping by itself, ends it
        impure function failed return boolean is
        begin
            return sequencer_in.trip or not sequencer_in.boost.running or not sequencer_in.dhb.running;
        end function;

        procedure fail_up is
        begin
            if sequencer_in.trip then
                fail(1);
            elsif not sequencer_in.boost.running then
                fail(7);
            else
                fail(8);
            end if;
        end procedure;

        -- the supplies on (a start's or a discharge's first step)
        procedure begin_supplies is
        begin
            why  <= 0;
            hold <= true;
            go(s_gates);
        end procedure;

        variable command : std_logic_vector(5 downto 0);
        variable stop_asked : boolean;
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 0,
                x"0000" & std_logic_vector(to_unsigned(why, 4)) & bit_of(output_relay_on or terminal_on) & bit_of(discharging) & bit_of(relay_on) & bit_of(hold)
                & "000" & bit_of(terminal_hold) & std_logic_vector(to_unsigned(state_type'pos(state), 4)));
            connect_data_to_address(bus_in, bus_out, g_base_address + 1, settle_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 2, dhb_ms_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 3, boost_ms_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 4, relay_ms_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 5, discharge_end_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 6, discharge_ms_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 7, discharge_relay_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 8, output_relay_ms_r);

            -- the output relay for an output armed or running, not for a discharge
            terminal_blocked <= false;
            if not sequencer_in.output.active or sequencer_in.trip or bridge_discharges then
                terminal_used   <= unsigned(output_relay_ms_r(9 downto 0)) /= 0;
                terminal_on     <= false;
                terminal_hold   <= false;
                hold_ms         <= 0;
                terminal_release <= 0;
                terminal_ready  <= unsigned(output_relay_ms_r(9 downto 0)) = 0;
                terminal_clocks <= 0;
                terminal_ms     <= 0;
            elsif terminal_used and not terminal_on then
                -- the filter at 0 V: the low sides held on (let go if it does not stay there)
                terminal_hold <= sequencer_in.dhb.running and sequencer_in.output.filter_quiet;
                if not terminal_hold then
                    hold_ms <= 0;
                elsif terminal_clocks = g_clocks_a_ms - 1 and hold_ms < hold_check_ms then
                    hold_ms <= hold_ms + 1;
                end if;
                -- closed on no voltage only; armed at idle without that for blocked_ms: given up
                if sequencer_in.dhb.running and terminal_hold and hold_ms = hold_check_ms and sequencer_in.output.filter_quiet
                    and sequencer_in.output.relay_quiet
                then
                    terminal_on     <= true;
                    terminal_clocks <= 0;
                    terminal_ms     <= 0;
                elsif not sequencer_in.dhb.running then
                    terminal_clocks <= 0;
                    terminal_ms     <= 0;
                elsif terminal_ms >= blocked_ms then
                    terminal_blocked <= not terminal_blocked;
                elsif terminal_clocks < g_clocks_a_ms - 1 then
                    terminal_clocks <= terminal_clocks + 1;
                else
                    terminal_clocks <= 0;
                    terminal_ms     <= terminal_ms + 1;
                end if;
            elsif terminal_on and not terminal_ready then
                if terminal_ms >= to_integer(unsigned(output_relay_ms_r(9 downto 0))) then
                    -- the contacts closed: the low sides off, then the bridge
                    terminal_hold <= false;
                    if terminal_release = release_clocks then
                        terminal_ready <= true;
                    else
                        terminal_release <= terminal_release + 1;
                    end if;
                elsif terminal_clocks < g_clocks_a_ms - 1 then
                    terminal_clocks <= terminal_clocks + 1;
                else
                    terminal_clocks <= 0;
                    terminal_ms     <= terminal_ms + 1;
                end if;
            end if;

            pulse_clear       <= false;
            pulse_boost       <= false;
            pulse_dhb         <= false;
            pulse_arm         <= false;
            pulse_output_stop <= false;
            pulse_stop        <= false;

            if ms_count < g_clocks_a_ms - 1 then
                ms_count <= ms_count + 1;
            else
                ms_count <= 0;
                if elapsed < 65535 then
                    elapsed <= elapsed + 1;
                end if;
                -- the boost at its reference: the ms in a row
                if not sequencer_in.boost.at_reference then
                    at_reference_count <= 0;
                elsif at_reference_count < at_reference_ms then
                    at_reference_count <= at_reference_count + 1;
                end if;
                if state /= s_discharge then
                    discharge_time <= 0;
                elsif discharge_time < 2**20 - 1 then
                    discharge_time <= discharge_time + 1;
                end if;
                -- the secondary discharged, the output filter too: the ms in a row
                if state /= s_discharge or not sequencer_in.output.discharge_at_zero
                    or sequencer_in.secondary_voltage >= signed(discharge_end_r)
                then
                    low_count <= 0;
                elsif low_count < discharged_ms then
                    low_count <= low_count + 1;
                end if;
            end if;

            command := "000000";
            if write_is_requested_to_address(bus_in, g_base_address) then
                command := get_slv_data(bus_in)(5 downto 0);
            end if;
            stop_asked := command(1) = '1' or command(2) = '1' or sequencer_in.stop;

            case state is
                when s_off =>
                    -- power off, everything stopped: the relay opened
                    if not hold then
                        relay_on <= false;
                    end if;
                    -- (not with a stop on the same clock: that takes discharging away, and what began here would
                    -- go on as a start)
                    if (discharging or command = "100000") and not stop_asked then
                        discharging   <= true;
                        release_after <= release_after or not hold;
                        begin_supplies;
                    elsif command = "000001" then
                        begin_supplies;
                    end if;

                when s_gates =>
                    if sequencer_in.gates_all_on then
                        go(s_settle);
                    elsif elapsed >= 2000 then
                        fail(2);
                    end if;

                when s_settle =>
                    if elapsed >= to_integer(unsigned(settle_r(15 downto 0))) then
                        pulse_clear <= true;
                        go(s_check);
                    end if;

                when s_check =>
                    if elapsed >= 10 then
                        if sequencer_in.trip then
                            fail(1);
                        elsif discharging and (sequencer_in.dhb.running or sequencer_in.boost.running) then
                            fail(11);
                        elsif discharging and discharge_relay_r(0) = '1' and not output_relay_on
                            and sequencer_in.output.relay_quiet and elapsed < 40
                        then
                            output_relay_on <= true;      -- the bridge off, 0 V on both sides
                        elsif discharging and ((output_relay_on and elapsed < 40 + close_relay_ms)
                                               or (not output_relay_on and discharge_relay_r(0) = '1' and elapsed < 40))
                        then
                            null;                         -- the contacts closing, or 30 ms for no voltage over them
                        elsif discharging then
                            pulse_arm <= true;
                            low_count <= 0;
                            go(s_discharge);
                        else
                            pulse_boost <= true;
                            at_reference_count <= 0;
                            go(s_boost);
                        end if;
                    end if;

                when s_boost =>
                    if sequencer_in.trip then
                        fail(1);
                    elsif elapsed >= 2 and not sequencer_in.boost.running then
                        fail(7);
                    elsif at_reference_count >= at_reference_ms then
                        if relay_on or unsigned(relay_ms_r(15 downto 0)) = 0 then
                            pulse_dhb <= true;
                            go(s_dhb);
                        else
                            go(s_boost_off);
                        end if;
                    elsif elapsed >= to_integer(unsigned(boost_ms_r(15 downto 0))) then
                        fail(6);
                    end if;

                when s_boost_off =>
                    -- the boost held off: once it no longer runs, the relay closed
                    if sequencer_in.trip then
                        fail(1);
                    elsif not sequencer_in.boost.running and elapsed >= 1 then
                        relay_on <= true;
                        go(s_relay);
                    elsif elapsed >= 100 then
                        fail(9);
                    end if;

                when s_relay =>
                    if sequencer_in.trip then
                        fail(1);
                    elsif elapsed >= to_integer(unsigned(relay_ms_r(15 downto 0))) then
                        at_reference_count <= 0;
                        go(s_boost_again);
                    end if;

                when s_boost_again =>
                    -- the boost started a ms after its hold off went (once: the ms's first clock)
                    if elapsed = 1 and ms_count = 0 then
                        pulse_boost <= true;
                    end if;
                    if sequencer_in.trip then
                        fail(1);
                    elsif elapsed >= 4 and not sequencer_in.boost.running then
                        fail(7);
                    elsif elapsed >= 4 and at_reference_count >= at_reference_ms then
                        pulse_dhb <= true;
                        go(s_dhb);
                    elsif elapsed >= to_integer(unsigned(boost_ms_r(15 downto 0))) then
                        fail(6);
                    end if;

                when s_dhb =>
                    if sequencer_in.trip then
                        fail(1);
                    elsif not sequencer_in.boost.running then
                        fail(7);
                    elsif sequencer_in.dhb.running then
                        go(s_idle);
                    elsif elapsed >= to_integer(unsigned(dhb_ms_r(15 downto 0))) then
                        fail(3);
                    end if;

                when s_idle =>
                    if failed then
                        fail_up;
                    elsif command = "001000" then
                        why       <= 0;
                        pulse_arm <= true;
                        output_armed <= false;
                        go(s_output);
                    end if;

                when s_output =>
                    output_armed <= output_armed or sequencer_in.output.active;
                    if failed then
                        fail_up;
                    elsif terminal_blocked then
                        go(s_idle);
                    elsif command = "010000" then
                        -- off before it runs: disarmed, or, on the clock it starts, brought down; s_running sees it end
                        pulse_output_stop <= true;
                        go(s_running);
                    elsif output_armed and not sequencer_in.output.active then
                        go(s_idle);
                    elsif sequencer_in.output.running then
                        go(s_running);
                    elsif elapsed >= 100 + blocked_ms + to_integer(unsigned(output_relay_ms_r(9 downto 0))) then
                        fail(4);
                    end if;

                when s_running =>
                    if failed then
                        fail_up;
                    elsif command = "010000" then
                        pulse_output_stop <= true;
                    elsif not sequencer_in.output.active and elapsed >= 1 then
                        -- the output off (asked, or its waveform's end): the boost and the DHB on
                        go(s_idle);
                    end if;

                when s_stopping =>
                    -- the output brought down, the DHB and the boost stopped (the panel's stop path)
                    if not sequencer_in.output.active and not sequencer_in.dhb.running and not sequencer_in.boost.running and elapsed >= 1 then
                        go(s_off);
                        if release_after and not discharging then
                            hold          <= false;
                            release_after <= false;
                        end if;
                    end if;

                when s_discharge =>
                    -- the bridge runs a period or two after its arm, and by itself does not end
                    if sequencer_in.trip then
                        fail(1);
                    elsif elapsed >= 2 and not sequencer_in.output.running then
                        fail(4);
                    elsif low_count >= discharged_ms or discharge_time >= to_integer(unsigned(discharge_ms_r(19 downto 0))) then
                        if low_count < discharged_ms then
                            why <= 10;
                        end if;
                        output_relay_on <= false;
                        go(s_discharge_end);
                    end if;

                when s_discharge_end =>
                    -- the relay's contacts opened on 0 V, then the bridge off (output.discharge gone)
                    if sequencer_in.trip then
                        fail(1);
                    elsif elapsed >= open_relay_ms then
                        discharging <= false;
                        go(s_stopping);
                    end if;
            end case;

            -- an output not started for a voltage over its relay, whoever armed it: disarmed
            if terminal_blocked then
                pulse_output_stop <= true;
                why               <= 12;
            end if;

            -- a stop, whatever the state: everything stopped, the supplies kept; power off lets
            -- them go too
            if stop_asked then
                if state /= s_off and state /= s_stopping then
                    pulse_stop <= true;
                    go(s_stopping);
                end if;
                discharging     <= false;
                output_relay_on <= false;
                if command(2) = '1' then
                    hold          <= false;
                    release_after <= false;
                end if;
            elsif command = "100000" and state /= s_off and not discharging then
                -- a discharge with something up or starting: stopped first
                if state /= s_stopping then
                    pulse_stop <= true;
                    go(s_stopping);
                end if;
                discharging <= true;
            end if;
        end if;
    end process;

end architecture rtl;
