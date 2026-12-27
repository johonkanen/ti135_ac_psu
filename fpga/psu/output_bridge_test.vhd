library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.scope_pkg.all;
    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.output_bridge_pkg.all;
    use work.output_bridge_test_pkg.all;
    use work.output_bridge_driver_pkg.all;

-- The output bridge's test, through its driver (output_bridge_driver: the modulation, the arming, the stops and the
-- closed loop's ramp down); here the registers, the watchdog, the step, the square wave and the waveform choice.
-- An open loop test of the output bridge (output_inu, a full bridge): complementary modulation
-- (full_bridge) at 40 kHz from a duty, which steps once, to record the current's and
-- voltage's response to the step. A start arms it, and it starts once the DHB runs (at the sample
-- timer's next period: the carrier against the sigma-delta's bits the same every run) (allowed: the
-- secondary DC link held at the primary's), so it can be armed with the DHB's precharge started
-- after it. It stops at once when the DHB stops, on a trip, or on stop (all also disarm it);
-- else after its set number of periods. The new duty is set at the start of the period the step
-- counts to and the modulator takes it at the next period start: stepped rises a period
-- (45 us) before the bridge's output changes.
--
-- In voltage mode (register 7) the step is in the output voltage instead: voltage_modulator
-- turns the reference into the duty, (1 + Vref / Vdc) / 2 with dc_voltage (the DHB controller's
-- filtered secondary DC link), computed at each period start for the next period. The first
-- period runs at duty 0.5.
--
-- Clocked at 125 MHz: output_bridge_pkg's period, 3125 counts, 25 us (40 kHz): exactly 500 bits of
-- the sigma-delta modulators' 20 MHz, the window of their period means (sdm_adc). 100 ns of dead
-- time is 13 (104 ns).
--
-- register map, offsets from g_base_address; duties fixed point with 20 fractional bits
--   0  W  bit0 arm: start when allowed, bit1 stop
--      R  bit0 running, bit1 stepped, bit2 armed, bit3 the last run stopped by the watchdog
--   1  RW duty before the step, 0 .. 1 (0.5: 0 V)
--   2  RW duty after the step (0.5)
--   3  RW carrier periods before the step (2000: 50 ms)
--   4  RW carrier periods in all (4000: 100 ms); 0: until stopped (a closed loop waveform also
--         until it finishes)
--   5  RW dead time, clock counts (13)
--   6  R  carrier periods run
--   7  RW bit0 voltage mode: registers 8 and 9 instead of 1 and 2
--         bit1 closed loop: the output voltage controlled (output_voltage_control) to a square
--         wave of +-register 10 V, register 11 periods each half; its bridge references to
--         the voltage modulator (as voltage mode's); registers 1..3, 8, 9 unused
--         bit2 with bit1: the reference the waveform player's (waveform_player) instead of the
--         square wave: its points from the first, a step each period; the run ends when
--         it finishes, or after its periods, whichever is first
--   8  RW output voltage before the step, V (0.0)
--   9  RW output voltage after the step, V (0.0)
--   10 RW closed loop: the square wave's amplitude, V (20.0)
--   11 RW closed loop: its half cycle in periods, 1 .. 40000 (200: 10 ms a cycle)
--   12 W  the watchdog's kick: any write
--   13 RW the watchdog's time, ms (1000); 0: none
--   15 RW the sync voltage reading's offset after leg 1's rising edge, board ADC counts, signed 16 bit, taken off
--         the reading (ad_subsystem); 16 the same after its falling edge. The readings after the two edges differ
--         by 8.3 V on the bench (issues.md 21: -16.33 counts a volt): -68 and +68 put both at their mean, the
--         constant offset left to the zero's calibration. 0 and 0: none.
--   14 RW the mid sample's delay past the longer part's middle, clock counts (170: 1.36 us, the
--         sigma-delta filter's on the bench: where the midpoint sampler settled at 0 V, 2026-12-07)
-- The watchdog: armed or running, a run is stopped as on stop (a closed loop brought down
-- first) when no kick came for the watchdog's time; the software kicks it while someone is
-- watching, so a run does not go on with nobody there (a page closed, the network or the
-- software gone).
-- In closed loop the probe's lane 1 is the square wave high. A closed loop run ends with the
-- output brought down: its periods run, or on stop, the reference goes to 0 V for
-- ramp_down_periods (5 ms: the control's prefilter takes it there smoothly), then the bridge
-- stops; nothing else discharges the output filter. The DHB stopping or a trip still stop it at
-- once.
--
-- A discharge (test_in.discharge high, then arm: the supply sequencer's): the bridge switches at its 40 kHz with
-- an output of 0 V, whatever the registers ask, so that its losses (the ripple in the inductor, the switching)
-- empty the DC link. It begins at the voltage the filter has (a trip leaves it charged) and goes to 0 V in steps
-- of discharge_step a period (2 V/ms), discharge_at_zero from then on. It has no end of its own and no
-- watchdog: the sequencer ends it, with a stop or by taking allowed away.
entity output_bridge_test is
    generic(
        g_base_address : natural := 1140
    );
    port(
        clock   : in std_logic;
        bus_in  : in fpga_interconnect_record;
        bus_out : out fpga_interconnect_record;
        -- output_bridge_test_pkg's records
        test_in  : in output_bridge_test_in_record := output_bridge_test_in_init;
        test_out : out output_bridge_test_out_record
    );
end entity output_bridge_test;

architecture rtl of output_bridge_test is

    constant period      : natural := output_period_clocks;   -- 40 kHz at 125 MHz, sdm_adc's window
    constant max_periods : natural := 40000;   -- 1 s: the step's time, the square wave's half
    constant max_total   : natural := 2**30;   -- the run's periods: 7.5 hours
    constant periods_a_ms : natural := 125000 / period;   -- 40: 125 MHz clocks
    constant discharge_step : fixed_number := to_fixed(0.05);   -- V a period

    function to_slv(n : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(n, 32));
    end function;

    function limit(v : std_logic_vector; low, high : natural) return natural is
    begin
        if unsigned(v) > high then
            return high;
        elsif unsigned(v) < low then
            return low;
        end if;
        return to_integer(unsigned(v));
    end function;

    function bit_of(b : boolean) return std_logic is
    begin
        if b then return '1'; end if;
        return '0';
    end function;

    signal before_r   : std_logic_vector(31 downto 0) := std_logic_vector(to_fixed(0.5));
    signal after_r    : std_logic_vector(31 downto 0) := std_logic_vector(to_fixed(0.5));
    signal step_r     : std_logic_vector(31 downto 0) := to_slv(2000);
    signal total_r    : std_logic_vector(31 downto 0) := to_slv(4000);
    signal deadtime_r : std_logic_vector(31 downto 0) := to_slv(13);
    signal mode_r     : std_logic_vector(31 downto 0) := (others => '0');
    signal vbefore_r  : std_logic_vector(31 downto 0) := (others => '0');
    signal vafter_r   : std_logic_vector(31 downto 0) := (others => '0');
    signal amplitude_r : std_logic_vector(31 downto 0) := std_logic_vector(to_fixed(20.0));
    signal half_r      : std_logic_vector(31 downto 0) := to_slv(200);
    signal watchdog_r  : std_logic_vector(31 downto 0) := to_slv(1000);
    signal mid_delay_r : std_logic_vector(31 downto 0) := to_slv(170);
    signal offset_rising_r  : std_logic_vector(31 downto 0) := std_logic_vector(to_signed(-68, 32));
    signal offset_falling_r : std_logic_vector(31 downto 0) := std_logic_vector(to_signed(68, 32));

    -- the periods since the last kick, armed or running
    signal watchdog_count   : natural range 0 to 2**26 := 0;
    signal watchdog_expired : boolean := false;
    signal watchdog_stopped : boolean := false;
    signal waveform     : boolean := false;
    signal square_count : natural range 0 to max_periods := 0;
    signal half_cycle   : natural range 1 to max_periods := 200;
    signal v_ref_r      : fixed_number := fixed_zero;
    signal stepped      : boolean := false;
    signal periods_run  : natural range 0 to max_total := 0;
    signal step_at      : natural range 0 to max_periods := 0;
    signal total        : natural range 0 to max_total := 0;    -- 0: until stopped
    signal finish       : boolean;
    signal discharge_reference : fixed_number := fixed_zero;   -- the next period's

    -- a step nearer to 0 V
    function toward_zero(v, step : fixed_number) return fixed_number is
    begin
        if v > step then
            return v - step;
        elsif v < -step then
            return v + step;
        end if;
        return fixed_zero;
    end function;

    signal driver_in  : output_bridge_driver_in_record := output_bridge_driver_in_init;
    signal driver_out : output_bridge_driver_out_record;

begin

    u_driver : entity work.output_bridge_driver
    port map(clock => clock, driver_in => driver_in, driver_out => driver_out);

    test_out.leg1              <= driver_out.leg1;
    test_out.leg2              <= driver_out.leg2;
    test_out.sample            <= driver_out.sample;
    test_out.adc_request       <= driver_out.adc_request;
    test_out.adc_after_edge    <= driver_out.adc_after_edge;
    test_out.adc_after_rising  <= driver_out.adc_after_rising;
    test_out.sync_offset_rising  <= signed(offset_rising_r(15 downto 0));
    test_out.sync_offset_falling <= signed(offset_falling_r(15 downto 0));
    test_out.timer_period_end  <= driver_out.timer_period_end;
    test_out.mid_request       <= driver_out.mid_request;
    test_out.mid_is_middle     <= driver_out.mid_is_middle;
    test_out.mid_start_weight  <= driver_out.mid_start_weight;
    test_out.running           <= output_is_running(driver_out);
    test_out.active            <= output_is_active(driver_out);
    test_out.applied_reference <= driver_out.applied_reference;
    test_out.closed_loop       <= output_is_running(driver_out) and driver_out.closed_loop;
    test_out.voltage_reference <= v_ref_r;
    test_out.period_start      <= driver_out.period_start;

    -- the run's end: its periods done, or in closed loop the waveform's
    finish <= not test_in.discharge
              and ((total /= 0 and periods_run + 1 >= total)
                   or (driver_out.closed_loop and waveform and test_in.waveform_finished));

    test_out.discharge_at_zero <= test_in.discharge and output_is_running(driver_out)
                                  and discharge_reference = fixed_zero and driver_out.applied_reference = fixed_zero;

    -- the driver's inputs: a stop from the bus, the watchdog (once: not again while the output is brought down)
    -- or stop; an arm from the bus or arm; the settings as the registers have them
    commands : process(all)
    begin
        driver_in <= (arm => false, stop => false, allowed => test_in.allowed, trip => test_in.trip,
                      dc_voltage => test_in.dc_voltage, control_u => test_in.control_u,
                      control_ready => test_in.control_ready, deadtime => limit(deadtime_r, 1, 255),
                      mid_delay => limit(mid_delay_r, 0, 1000),
                      settings => (voltage_mode => mode_r(0) = '1' or mode_r(1) = '1',
                                   closed_loop => mode_r(1) = '1', start_duty => signed(before_r),
                                   start_reference => signed(vbefore_r), from_reference => false),
                      finish => finish, step => periods_run + 1 >= step_at and not stepped,
                      step_duty => signed(after_r), step_reference => signed(vafter_r));
        if mode_r(1) = '1' then
            -- closed loop: the first period at 0 V, then the control's references
            driver_in.settings.start_reference <= fixed_zero;
        end if;
        if test_in.discharge then
            driver_in.settings <= (voltage_mode => true, closed_loop => false, start_duty => to_fixed(0.5),
                                   start_reference => test_in.filter_voltage, from_reference => true);
            driver_in.step           <= true;
            driver_in.step_reference <= discharge_reference;
        end if;
        if (write_is_requested_to_address(bus_in, g_base_address) and get_slv_data(bus_in)(1) = '1')
            or (watchdog_expired and not driver_out.ramping_down) or test_in.stop
        then
            stop_output(driver_in);
        end if;
        if (write_is_requested_to_address(bus_in, g_base_address) and get_slv_data(bus_in)(0) = '1') or test_in.arm then
            arm_output(driver_in);
        end if;
    end process;

    process(clock)
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            test_out.waveform_start <= false;
            test_out.waveform_step  <= false;
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 0,
                (31 downto 4 => '0') & bit_of(watchdog_stopped) & bit_of(driver_out.armed) & bit_of(stepped) &
                bit_of(driver_out.run_state));
            connect_data_to_address(bus_in, bus_out, g_base_address + 1, before_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 2, after_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 3, step_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 4, total_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 5, deadtime_r);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 6, to_slv(periods_run));
            connect_data_to_address(bus_in, bus_out, g_base_address + 7, mode_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 8, vbefore_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 9, vafter_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 10, amplitude_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 11, half_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 13, watchdog_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 14, mid_delay_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 15, offset_rising_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 16, offset_falling_r);

            -- the watchdog, counting the timer's periods since the last kick while armed or running
            if write_is_requested_to_address(bus_in, g_base_address + 12) or not output_is_active(driver_out) then
                watchdog_count <= 0;
            elsif driver_out.timer_period_end and watchdog_count < 2**26 then
                watchdog_count <= watchdog_count + 1;
            end if;
            watchdog_expired <= unsigned(watchdog_r) /= 0 and output_is_active(driver_out) and not test_in.discharge
                and watchdog_count >= to_integer(unsigned(watchdog_r(15 downto 0))) * periods_a_ms;
            if watchdog_expired then
                watchdog_stopped <= true;
            end if;

            -- a discharge's references: from the filter's voltage when armed, a step nearer to 0 V each period
            if driver_out.events.arming then
                discharge_reference <= test_in.filter_voltage;
            elsif driver_out.events.starting or driver_out.events.open_period then
                discharge_reference <= toward_zero(discharge_reference, discharge_step);
            end if;

            -- the references and counts alongside the driver's steps
            if driver_out.events.bringing_down then
                v_ref_r <= fixed_zero;
                stepped <= false;
            elsif driver_out.events.arming then
                watchdog_stopped <= false;
            elsif driver_out.events.starting then
                stepped  <= false;
                waveform <= mode_r(1) = '1' and mode_r(2) = '1' and not test_in.discharge;
                if mode_r(1) = '1' and mode_r(2) = '1' and not test_in.discharge then
                    v_ref_r <= test_in.waveform_ref;   -- the first point, read ahead
                    test_out.waveform_start <= true;
                else
                    v_ref_r <= -signed(amplitude_r);
                end if;
                square_count <= 0;
                half_cycle   <= limit(half_r, 1, max_periods);
                step_at      <= limit(step_r, 0, max_periods);
                total        <= limit(total_r, 0, max_total);
                periods_run  <= 0;
            elsif driver_out.events.closed_period then
                -- the square wave's half cycles, the waveform's points
                if driver_out.ramping_down then
                    v_ref_r <= fixed_zero;
                elsif finish then
                    -- the run's periods done or the waveform's: the output brought down
                    v_ref_r <= fixed_zero;
                    stepped <= false;
                elsif waveform then
                    -- the player's point for this period, then its step to the next period
                    v_ref_r <= test_in.waveform_ref;
                    test_out.waveform_step <= true;
                    stepped <= test_in.waveform_ref > 0;   -- lane 1: the reference positive
                elsif square_count + 1 >= half_cycle then
                    square_count <= 0;
                    v_ref_r <= -v_ref_r;
                    stepped <= v_ref_r < 0;   -- lane 1: the square wave high
                else
                    square_count <= square_count + 1;
                end if;
                -- the run's periods (the ramp down after them)
                if not driver_out.ramping_down and periods_run < max_total then
                    periods_run <= periods_run + 1;
                end if;
            elsif driver_out.events.open_period then
                if periods_run + 1 >= step_at and not stepped then
                    stepped <= true;
                end if;
                if periods_run < max_total then
                    periods_run <= periods_run + 1;
                end if;
            end if;

            test_out.probe <= x"000" & driver_out.leg2.high & driver_out.leg1.high
                              & bit_of(stepped and driver_out.run_state) & bit_of(driver_out.run_state);
        end if;
    end process;

end architecture rtl;
