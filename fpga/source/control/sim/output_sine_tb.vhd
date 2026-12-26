LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;
    use ieee.math_real.all;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.fixed_format_pkg.all;
    use work.output_bridge_pkg.all;
    use work.output_observer_pkg.all;
    use work.output_voltage_control_pkg.all;
    use work.full_bridge_pkg.all;
    use work.sdm_adc_pkg.all;
    use work.ode_pkg.all;

-- A 50 Hz sine in closed loop with the current's mid samples as the bench has them (issues.md 32), no load: the
-- output's error and the bridge reference's jitter with the samples weighted by the parts' widths (full_bridge_pkg's
-- get_mid_weight, sdm_adc_pkg's weighted_mid) or half each whatever they are, as it was.
--
-- The plant, the bench's fit: 0.873 mH (0.83 ohm), 18.75 uF, a 130 V link, the bridge switched by the duty, centered
-- on the period's middle; a clock is a hundredth of the 25 us period. The current is sampled in both parts' middles;
-- each sample's error is random, its size by its part's width as the captures of 2026-12-26 give it: 0.1 A rms
-- with 12 us, 3.9 A with 2.4 us. The voltage is read 8 us after each edge (the one starting a part under 10 us left out),
-- 1 V rms of noise. The observer and the control as the FPGA's, with the card's settings.
entity output_sine_tb is
  generic (
      runner_cfg  : string;
      g_amplitude : real := 100.0;
      g_weighted  : boolean := true
  );
end;

architecture vunit_simulation of output_sine_tb is

    constant clock_period : time := 1 ns;
    constant steps        : natural := 100;     -- clocks a period
    constant dt           : real := output_period / real(steps);
    constant vdc          : real := 130.0;
    constant l            : real := 0.873e-3;
    constant c            : real := 18.75e-6;
    constant r            : real := 0.83;

    constant observer_k  : observer_coefficients_record :=
        observer_coefficients(observer_design(l, c, r, output_period / 2.0, 1000.0, 200.0));
    constant observer_kf : observer_fixed_coefficients_record := to_fixed(observer_k);
    constant design : voltage_control_design_record :=
        voltage_control_design(output_period, l, c, r, 2000.0, 1500.0, 3.3, 60.0, 115.0, 1.0,
                               voltage_zero => 0.3, prefilter_hz => 1000.0);

    -- a mid sample's error, A rms, by its part's width (us)
    type table is array (natural range <>) of real;
    constant widths : table := (2.4, 3.4, 4.3, 5.3, 6.25, 7.2, 8.2, 9.1, 10.1, 12.0);
    constant errors : table := (3.9, 3.25, 2.6, 1.7, 0.98, 0.64, 0.34, 0.26, 0.20, 0.11);
    function error_rms(width : real) return real is
    begin
        if width <= widths(0) then
            return errors(0);
        end if;
        for n in 1 to widths'high loop
            if width <= widths(n) then
                return errors(n - 1) + (errors(n) - errors(n - 1)) * (width - widths(n - 1)) / (widths(n) - widths(n - 1));
            end if;
        end loop;
        return errors(errors'high);
    end function;

    signal clock       : std_logic := '0';
    signal simtime     : real := 0.0;
    signal step        : natural := 0;
    signal output      : real := 0.0;   -- the output's voltage and its reference, for a wave window
    signal reference   : real := 0.0;
    signal u_reference : real := 0.0;
    signal error_square, jitter_square, error_peak, current_error_square : real := 0.0;
    signal counted     : natural := 0;
    signal cosine_sum, sine_sum : real := 0.0;

begin

    clock <= not clock after clock_period / 2;

    main : process
        variable error, jitter : real;
    begin
        test_runner_setup(runner, runner_cfg);
        while test_suite loop
            if run("sine") then
                wait until simtime > 0.060;   -- the last two cycles counted
                error  := sqrt(error_square / real(counted));
                jitter := sqrt(jitter_square / real(counted));
                info(to_string(g_amplitude, 0) & " V, " & boolean'image(g_weighted) & ": amplitude " &
                     to_string(2.0 * sqrt(sine_sum**2 + cosine_sum**2) / real(counted), 2) & " V, the output's error " &
                     to_string(error, 2) & " V rms, " & to_string(error_peak, 1) & " V at most; the reference's jitter " &
                     to_string(jitter, 2) & " V rms; the current reading's error " &
                     to_string(sqrt(current_error_square / real(counted)), 3) & " A rms");
                if g_weighted then
                    check(error < 2.0, "the output within 2 V rms of its reference");
                    check(jitter < 1.0, "the bridge's reference steady within 1 V rms");
                end if;
            end if;
        end loop;
        test_runner_cleanup(runner);
        wait;
    end process;

    stimulus : process(clock)
        variable state : real_vector(0 to 1) := (0.0, 0.0);
        variable u_bridge, duty, position, high_us, low_us, u_applied, u_next, u_last, u_before, v_ref : real := 0.0;
        variable phase, sample_a, sample_b, sample_c, true_b : real := 0.0;
        variable mid : integer;
        variable weight : mid_weight;
        variable obs      : observer_fixed_record := init_observer_fixed;
        variable obs_real : observer_real_record;
        variable control  : voltage_control_record := init_voltage_control;
        variable reading_sum   : fixed_number := fixed_zero;
        variable reading_count : natural := 0;
        variable seed1, seed2 : positive := 7;
        -- clocks to the voltage's readings after leg 1's rising and falling edge, 0: none due
        variable reading_in : integer_vector(0 to 1) := (0, 0);
        variable leg1, leg1_last : boolean := false;

        impure function gaussian return real is
            variable u1, u2 : real;
        begin
            uniform(seed1, seed2, u1);
            uniform(seed1, seed2, u2);
            return sqrt(-2.0 * log(realmax(u1, 1.0e-12))) * cos(MATH_2_PI * u2);
        end function;

        impure function deriv(t : real; s : real_vector) return real_vector is
            variable retval : real_vector(0 to 1);
        begin
            retval(0) := (u_bridge - r * s(0) - s(1)) / l;
            retval(1) := s(0) / c;
            return retval;
        end function;
        procedure rk4 is new generic_rk4 generic map(deriv);
    begin
        if rising_edge(clock) then
            simtime <= simtime + dt;
            step    <= (step + 1) mod steps;
            if step = 0 then
                u_applied := u_next;
                duty      := 0.5 + 0.5 * realmax(-1.0, realmin(1.0, u_applied / vdc));
                high_us   := duty * output_period * 1.0e6;
                low_us    := output_period * 1.0e6 - high_us;
                sample_b  := state(0) + error_rms(low_us) * gaussian;   -- leg 2's part, around the period's start
                true_b    := state(0);
            end if;

            position := (real(step) + 0.5) / real(steps);
            leg1     := abs(position - 0.5) < duty / 2.0;
            u_bridge := vdc when leg1 else -vdc;
            rk4(simtime, state, dt);

            for n in reading_in'range loop
                if reading_in(n) = 1 and reading_count < max_readings then
                    reading_sum   := reading_sum + to_fixed(state(1) + gaussian);
                    reading_count := reading_count + 1;
                end if;
                if reading_in(n) > 0 then
                    reading_in(n) := reading_in(n) - 1;
                end if;
            end loop;
            if leg1 and not leg1_last and (high_us >= low_us or high_us >= 10.0) then
                reading_in(0) := 32;
            elsif leg1_last and not leg1 and (low_us > high_us or low_us >= 10.0) then
                reading_in(1) := 32;
            end if;
            leg1_last := leg1;

            if step = steps / 2 then
                sample_a := sample_c;
                sample_c := state(0) + error_rms(high_us) * gaussian;   -- leg 1's part
                weight   := mid_weight_half;
                if g_weighted then
                    weight := get_mid_weight(natural(high_us * 125.0), natural(low_us * 125.0));
                end if;
                -- the readings in counts, 256 an ampere
                mid := weighted_mid(integer(sample_a * 256.0), integer(sample_b * 256.0), integer(sample_c * 256.0), weight);

                v_ref := g_amplitude * sin(MATH_2_PI * 50.0 * simtime);
                obs := observer_step(obs, observer_kf, to_fixed(u_applied), to_fixed(real(mid) / 256.0),
                                     readings_mean(reading_sum, reading_count, obs), true, false, reading_count > 0);
                reading_sum   := fixed_zero;
                reading_count := 0;
                obs_real := to_real(obs);
                control  := voltage_control_step(control, design, observer_k, v_ref, obs_real.i, obs_real.v,
                                                 obs_real.integral_i, -obs_real.integral_v, u_applied);
                u_before := u_last;
                u_last   := u_next;
                u_next   := control.u_ref;

                -- against the sine as the prefilter delays it
                if simtime > 0.020 then
                    phase := MATH_2_PI * 50.0 * simtime;
                    error_square  <= error_square + (state(1) - control.reference_2)**2;
                    error_peak    <= realmax(error_peak, abs(state(1) - control.reference_2));
                    jitter_square <= jitter_square + (u_last - (u_before + u_next) / 2.0)**2;
                    current_error_square <= current_error_square + (real(mid) / 256.0 - true_b)**2;
                    sine_sum      <= sine_sum + state(1) * sin(phase);
                    cosine_sum    <= cosine_sum + state(1) * cos(phase);
                    counted       <= counted + 1;
                end if;
                output      <= state(1);
                reference   <= v_ref;
                u_reference <= u_next;
            end if;
        end if;
    end process;

end vunit_simulation;
