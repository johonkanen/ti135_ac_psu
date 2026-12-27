library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.output_bridge_pkg.all;
    use work.full_bridge_pkg.all;
    use work.voltage_modulator_pkg.all;
    use work.output_bridge_driver_pkg.all;

-- The output bridge's driver: full_bridge's complementary modulation at 40 kHz (output_bridge_pkg's period, 3125
-- counts at 125 MHz: 500 bits of the sigma-delta modulators' 20 MHz, the window of their period means), from a
-- duty, or in voltage mode from a voltage reference through voltage_modulator ((1 + Vref / Vdc) / 2 with the DC
-- link, at each period start for the next period), in closed loop from the control's reference.
--
-- An arm starts it once allowed (the DHB running) at the sample timer's next period: the carrier against the
-- sigma-delta's bits the same every run. It stops at once when the DHB stops, on a trip, or on a stop (all also
-- disarm it). In voltage mode the first period is at 0 V, or with settings.from_reference at the start's reference:
-- its duty is computed while armed, and the start waits for it. In closed loop a stop, or the user's finish, brings
-- the output down first: the reference at 0 V for ramp_down_periods (5 ms: the control's prefilter takes it there
-- smoothly), then the bridge off; nothing else discharges the output filter. In open loop the user's finish ends the run at a period start, and its step
-- changes the duty (or the voltage reference) from that period on. The samples are the modulator's while it
-- runs, else a timer's at the same places.
--
-- driver_out.events tells which step is taken on each clock, in this order of precedence: stopped, bringing
-- down, arming, starting, a closed loop period, an open loop period.
entity output_bridge_driver is
    port(
        clock      : in std_logic;
        -- output_bridge_driver_pkg's records
        driver_in  : in output_bridge_driver_in_record;
        driver_out : out output_bridge_driver_out_record
    );
end entity output_bridge_driver;

architecture rtl of output_bridge_driver is

    constant period : natural := output_period_clocks;
    constant ramp_down_periods : natural := 200;

    signal timer_count  : natural range 0 to period - 1 := 0;
    signal timer_sample : boolean := false;
    signal timer_request : boolean := false;
    signal adc_request  : boolean;
    signal timer_mid    : boolean := false;
    signal timer_mid_middle : boolean := false;
    signal mid_request  : boolean;
    signal start_weight : mid_weight;
    -- the filtered currents' samples: the period's start and middle (the middles of its two parts) and the
    -- sigma-delta filter's delay (driver_in.mid_delay); the timer's at the same counts
    -- the board ADC's synchronous conversions: requested 5 us after each of leg 1's edges, converted 3 us
    -- later (board_adc's lead): 8 us after the edges; the timer's as at a duty of 0.5
    constant adc_request_counts : natural := 625;
    signal armed, running, ramping_down : boolean := false;
    signal ramp_count   : natural range 0 to ramp_down_periods := 0;
    signal voltage_mode, closed_loop : boolean := false;
    signal duty         : fixed_number := to_fixed(0.5);
    signal reference    : fixed_number := fixed_zero;
    signal vm_request   : boolean := false;
    signal start_duty_ready : boolean := false;   -- armed with settings.from_reference: the first period's duty is there
    signal applied_r    : fixed_number := fixed_zero;
    signal enable       : boolean;
    signal sample       : boolean;
    signal events       : output_bridge_events;

    signal voltage_modulator_in  : voltage_modulator_in_record := voltage_modulator_in_init;
    signal voltage_modulator_out : voltage_modulator_out_record;
    signal bridge_in  : full_bridge_in_record := full_bridge_in_init;
    signal bridge_out : full_bridge_out_record;

begin

    -- off at once without the DHB or on a trip, whatever the run's state
    enable <= running and driver_in.allowed and not driver_in.trip;

    driver_out <= (leg1 => bridge_out.leg1, leg2 => bridge_out.leg2,
                   sample => sample, adc_request => adc_request, mid_request => mid_request,
                   adc_after_edge => enable, adc_after_rising => bridge_out.adc_after_rising,
                   mid_is_middle => (bridge_out.mid_is_middle and enable) or (timer_mid_middle and not enable),
                   mid_start_weight => start_weight,
                   period_start => bridge_out.period_start, running => enable, armed => armed,
                   active => armed or running, run_state => running, closed_loop => closed_loop,
                   ramping_down => ramping_down, applied_reference => applied_r,
                   timer_period_end => timer_count = period - 1, events => events);

    sample <= bridge_out.sample when enable else timer_sample;
    adc_request <= bridge_out.adc_request when enable else timer_request;
    mid_request <= bridge_out.mid_request when enable else timer_mid;
    start_weight <= bridge_out.mid_start_weight when enable else mid_weight_half;

    bridge_in <= (enable => enable, period => period, duty => duty, deadtime => driver_in.deadtime,
                  mid_delay => driver_in.mid_delay);
    u_bridge : entity work.full_bridge
    generic map(g_adc_request_counts => adc_request_counts)
    port map(clock, bridge_in, bridge_out);

    voltage_modulator_in <= (request => vm_request, voltage_reference => reference,
                             dc_voltage => driver_in.dc_voltage);
    u_voltage_modulator : entity work.voltage_modulator
    port map(clock, voltage_modulator_in, voltage_modulator_out);

    -- the step taken this clock
    process(all)
        variable stopping, taken : boolean;
    begin
        stopping := driver_in.trip or (running and not driver_in.allowed)
                    or (driver_in.stop and not (running and closed_loop));
        events <= (others => false);
        taken  := true;
        if stopping then
            events.stopped <= true;
        elsif driver_in.stop then
            events.bringing_down <= true;
        elsif driver_in.arm and not running then
            events.arming <= true;
        elsif armed and driver_in.allowed and timer_count = period - 1
            and (start_duty_ready or not driver_in.settings.from_reference)
        then
            events.starting <= true;
        else
            taken := false;
        end if;
        if not taken and running and bridge_out.period_start then
            if closed_loop then
                events.closed_period <= true;
            else
                events.open_period <= true;
            end if;
        end if;
    end process;

    sample_timer : process(clock)
    begin
        if rising_edge(clock) then
            timer_sample <= false;
            if timer_count < period - 1 then
                timer_count <= timer_count + 1;
            else
                timer_count <= 0;
            end if;
            if timer_count = 0 or timer_count = period / 2 then
                timer_sample <= true;
            end if;
            -- as the bridge at a duty of 0.5: leg 1 high from a quarter period, the middle at half
            timer_request <= timer_count = period / 4 + adc_request_counts
                             or timer_count = 3 * period / 4 + adc_request_counts;
            timer_mid     <= timer_count = driver_in.mid_delay or timer_count = period / 2 + driver_in.mid_delay;
            timer_mid_middle <= timer_count = period / 2 + driver_in.mid_delay;
        end if;
    end process;

    process(clock)
        variable next_reference : fixed_number;
    begin
        if rising_edge(clock) then
            vm_request <= false;

            if events.stopped then
                running      <= false;
                armed        <= false;
                ramping_down <= false;
            elsif events.bringing_down then
                -- stop in closed loop: the output brought down first
                armed        <= false;
                ramping_down <= true;
            elsif events.arming then
                armed <= true;
                start_duty_ready <= false;
                if driver_in.settings.from_reference then
                    reference  <= driver_in.settings.start_reference;
                    vm_request <= true;
                end if;
            elsif events.starting then
                -- the start on the sample timer's period: the carrier always in the same place against the
                -- sigma-delta modulators' bits (the timer and their clock run from the same PLL since power up)
                armed        <= false;
                running      <= true;
                voltage_mode <= driver_in.settings.voltage_mode;
                closed_loop  <= driver_in.settings.closed_loop;
                ramping_down <= false;
                ramp_count   <= 0;
                if driver_in.settings.voltage_mode and driver_in.settings.from_reference then
                    -- the first period on the duty computed while armed, the next one's from the same reference
                    vm_request <= true;
                elsif driver_in.settings.voltage_mode then
                    -- the first period at duty 0.5, then the reference's
                    duty       <= to_fixed(0.5);
                    reference  <= driver_in.settings.start_reference;
                    vm_request <= true;
                else
                    duty <= driver_in.settings.start_duty;
                end if;
            elsif events.closed_period then
                -- the period starting now runs on the control's reference of the period before
                applied_r <= reference;
                if ramping_down then
                    -- the reference at 0 V for ramp_down_periods, then the bridge off
                    if ramp_count + 1 >= ramp_down_periods then
                        running      <= false;
                        ramping_down <= false;
                    else
                        ramp_count <= ramp_count + 1;
                    end if;
                elsif driver_in.finish then
                    ramping_down <= true;
                    ramp_count   <= 0;
                end if;
            elsif events.open_period then
                -- the period starting now runs on the duty from the reference before this update
                if voltage_mode then
                    applied_r <= reference;
                end if;
                next_reference := reference;
                if driver_in.finish then
                    running <= false;
                end if;
                if driver_in.step then
                    if voltage_mode then
                        next_reference := driver_in.step_reference;
                    else
                        duty <= driver_in.step_duty;
                    end if;
                end if;
                -- voltage mode: the next period's duty from the reference and the DC link now
                reference <= next_reference;
                if voltage_mode then
                    vm_request <= true;
                end if;
            end if;

            if not enable then
                applied_r <= fixed_zero;
            end if;

            -- closed loop: the control's reference, a microsecond or so into the period
            if running and closed_loop and driver_in.control_ready then
                reference  <= driver_in.control_u;
                vm_request <= true;
            end if;

            -- the duty comes 16 clocks after the request, long before the modulator takes it
            if running and voltage_mode and voltage_modulator_out.ready then
                duty <= voltage_modulator_out.duty;
            elsif armed and driver_in.settings.from_reference and voltage_modulator_out.ready and not vm_request then
                duty             <= voltage_modulator_out.duty;
                start_duty_ready <= true;
            end if;
        end if;
    end process;

end architecture rtl;
