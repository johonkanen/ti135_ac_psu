LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;
    use ieee.math_real.all;
    use std.textio.all;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.fixed_format_pkg.all;
    use work.output_bridge_pkg.all;
    use work.output_observer_pkg.all;
    use work.output_voltage_control_pkg.all;
    use work.ode_pkg.all;

-- The output voltage's cascaded control (output_voltage_control_pkg) on a model of the board,
-- to tune it: a +-20 V square wave reference of 10 ms.
--
-- The plant, hVHDL_ode's rk4: the bridge's average voltage over each switching period (1.03 of
-- its reference less 4.2 V, as measured, within the 94 V DC link) into the two stage filter,
-- L1 0.83 mH (0.51 ohm), C1 11 uF, the common mode filter's L2 5 uH (0.1 ohm), C2 7 uF.
-- The measurements as the FPGA has them: the inductor current through the sigma-delta's filter,
-- taken at the middle of the period's longer part and the filter's delay (the output bridge's
-- mid sample: center aligned, the period's middle or its start), C1's voltage read 8 us after
-- the edge that starts the longer part (the synchronous conversion) with 4 V rms of noise. The
-- observer steps once a period at the mid sample, the control after it.
-- The output observer as the FPGA computes it (its fixed point step: the fitted lumped filter,
-- g_observer_current_hz for the current: 1 kHz, robust to the inductor 30 % off the model's;
-- g_observer_voltage_hz for the voltage: 100 Hz (30 Hz drifted on the board and misses load steps;
-- slower averages the noisy readings longer), the voltage
-- between them the model's from the measured current). board_like (the default): the bridge
-- switched (+-vdc by the duty, centered on the period's middle) and the measured current through
-- the sigma-delta's filter, as the board; else its average voltage and the plant's current. The
-- control's bridge reference applied from the next period.
--
--   tune_the_loops_at_1500_hz, .._2000_hz, .._3000_hz   the step's figures for a range of the
--                    voltage loop's bandwidths and setpoint weights, a test a current loop's
--   the_observers_voltage_bandwidth   the chosen ones with the observer's voltage loop at
--                    100, 30 and 10 Hz
--   the_observers_current_bandwidth   its current loop at 3, 1.5 and 1 kHz
--   the_plant_against_the_model       the plant's L1 and C1 off the model's: 1 kHz robust
--   the_voltage_pis_zero  the setpoint weight and the voltage PI's zero
--   the_prefilter    the reference's prefilter, its slope fed forward or not
--   square_wave      the chosen ones (3 kHz, 1000 Hz with its zero at 0.1, b 1, the prefilter
--                    1 kHz fed forward; the observer's 100 Hz) over four
--                    cycles, written to g_out_file; checked
--   the_bench        the plant fitted to the Tz100 bench's open loop 0 -> 30 V step (2026-12-07): one L-C,
--                    0.873 mH (0.83 ohm), 18.75 uF, no load; the bridge 1.024 of its reference and 2 V
--                    over, the voltage reading 0.3 V over with 1 V rms of noise; the +-10 V square wave
--                    the bench ran: its figures against the bench's (peaks ~20 V, ~4 V at a half's end)
entity output_voltage_control_tb is
  generic (
      runner_cfg  : string;
      g_out_file  : string := "output_voltage_control.csv";
      g_current_hz : real := 3000.0;
      g_voltage_hz : real := 1000.0;
      g_setpoint_weight : real := 1.0;
      g_voltage_zero : real := 0.1;
      -- the reference's prefilter (its slope fed forward), 0: none
      g_prefilter_hz : real := 1000.0;
      g_observer_voltage_hz : real := 100.0;
      g_observer_current_hz : real := 1000.0;
      -- the plant fitted to the bench (the_bench) instead of the Ti60's two stage filter, and the square
      -- wave's amplitude
      g_bench_plant : boolean := false;
      -- the bench's readings taken after both edges and averaged: their errors a constant (their mean)
      g_both_edges  : boolean := false;
      g_amplitude   : real := 20.0
  );
end;

architecture vunit_simulation of output_voltage_control_tb is

    function sel(c : boolean; a, b : real) return real is
    begin
        if c then return a; end if;
        return b;
    end function;

    constant period : real := output_period;
    constant dt     : real := period / 2.0;      -- the observer's step

    -- the plant
    constant r1 : real := 0.51;
    constant l2 : real := 5.0e-6;
    constant r2 : real := 0.1;
    constant c2 : real := 7.0e-6;
    constant vdc : real := 94.0;

    -- the limits
    constant i_max  : real := 8.0;
    constant vl_max : real := 60.0;
    constant u_max  : real := 0.95 * vdc;

begin

    main : process
        variable u_bridge : real := 0.0;
        -- the plant's L1 and C1 (the model's: 0.83 mH, C1 + C2 18 uF)
        variable l1 : real := 0.83e-3;
        variable c1 : real := 11.0e-6;

        -- the bench's fit: one L-C (states 2, 3 unused)
        constant bench_l : real := 0.873e-3;   constant bench_r : real := 0.83;
        constant bench_c : real := 18.75e-6;
        constant bridge_gain : real := 1.024;  constant bridge_offset : real := 2.0;   -- the bench's
        constant reading_noise : real := 1.0;
        -- the readings' errors on the bench (open loop steps -15 .. +15 V, 2026-12-07, the mid delay 216
        -- clocks): taken after leg 1's rising edge (a duty from 0.5) or its falling edge (under 0.5), the
        -- edges' common mode tails and the ripple's slope give each an error flipping at a duty of 0.5
        constant reading_offset_high : real := sel(g_both_edges, -1.25, 2.9);
        constant reading_offset_low  : real := sel(g_both_edges, -1.25, -5.4);
        constant mid_error_high : real := sel(g_both_edges, -0.055, 0.04);
        constant mid_error_low  : real := sel(g_both_edges, -0.055, -0.15);
        variable reading_offset : real_vector(0 to 1) := (0.0, 0.0);

        impure function deriv(t : real; s : real_vector) return real_vector is
            variable retval : real_vector(0 to 3);
        begin
            if g_bench_plant then
                retval(0) := (u_bridge - bench_r * s(0) - s(1)) / bench_l;
                retval(1) := s(0) / bench_c;
                retval(2) := 0.0;
                retval(3) := 0.0;
                return retval;
            end if;
            retval(0) := (u_bridge - r1 * s(0) - s(1)) / l1;
            retval(1) := (s(0) - s(2)) / c1;
            retval(2) := (s(1) - r2 * s(2) - s(3)) / l2;
            retval(3) := s(2) / c2;
            return retval;
        end function;

        procedure rk4 is new generic_rk4 generic map(deriv);


        variable seed1, seed2 : positive := 11;
        impure function gaussian return real is
            variable u1, u2 : real;
        begin
            uniform(seed1, seed2, u1);
            uniform(seed1, seed2, u2);
            return sqrt(-2.0 * log(realmax(u1, 1.0e-12))) * cos(MATH_2_PI * u2);
        end function;

        -- one run: the square wave for cycles of 10 ms; its figures, and the trace when written
        type figures_record is record
            overshoot, rise_time, settling_time, steady_error, steady_noise, i_peak : real;
            limited_steps : natural;
            -- the bridge reference's change from a period to the next, rms (settled): an
            -- oscillation at half the control's rate shows here
            u_alternation : real;
        end record;

        constant substeps : natural := 200;   -- ~0.11 us steps: the 35 kHz second stage, the PWM's edges
        -- the sigma-delta's filter (sdm_adc): three sections of ~0.8 us (16 bits at 20 MHz)
        constant sdm_alpha : real := 1.0 - exp(-(dt / real(substeps)) / 0.8e-6);

        impure function run_square(current_hz, voltage_hz, b : real; cycles : natural; write_trace : boolean;
            observer_voltage_hz : real := 100.0; current_limit : real := i_max;
            observer_current_hz : real := g_observer_current_hz;
            board_like : boolean := true; voltage_zero : real := g_voltage_zero;
            prefilter_hz : real := g_prefilter_hz; feedforward : real := 1.0) return figures_record is
            -- the model the observer and the design take: the bench's fitted filter (psud's since cff8d52) with it
            constant model_l : real := sel(g_bench_plant, 0.873e-3, 0.83e-3);
            constant model_c : real := sel(g_bench_plant, 18.75e-6, 18.0e-6);
            constant model_r : real := sel(g_bench_plant, 0.83, 0.51);
            constant observer_k : observer_coefficients_record :=
                observer_coefficients(observer_design(model_l, model_c, model_r, dt, observer_current_hz, observer_voltage_hz));
            constant observer_kf : observer_fixed_coefficients_record := to_fixed(observer_k);
            constant d : voltage_control_design_record :=
                voltage_control_design(period, model_l, model_c, model_r, current_hz, voltage_hz, current_limit, vl_max, u_max, b,
                                       voltage_zero => voltage_zero, prefilter_hz => prefilter_hz,
                                       feedforward => feedforward);
            variable plant : real_vector(0 to 3) := (others => 0.0);
            variable t : real := 0.0;
            variable obs : observer_fixed_record := init_observer_fixed;
            variable control : voltage_control_record := init_voltage_control;
            variable u_applied, u_next, v_ref, i_sum_this, i_sum_last, i_mid : real := 0.0;
            variable mid_position : real := 0.0;
            -- the voltage's readings due (one a period, the last may fall in the next period)
            variable reading_at : real_vector(0 to 1) := (0.0, 0.0);
            variable reading_pending : boolean_vector(0 to 1) := (false, false);
            variable slot : natural;
            variable at_middle : boolean := false;
            variable reading_sum : fixed_number := fixed_zero;
            variable reading_count : natural := 0;
            variable readings_this_step : natural;
            variable duty, position, f1, f2, f3, i_measured : real := 0.0;
            variable obs_real : observer_real_record;
            variable figures : figures_record := (0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0, 0.0);
            variable u_previous, alternation_sum : real := 0.0;
            variable alternation_count : natural := 0;
            constant periods : natural := natural(real(cycles) * 10.0e-3 / period);
            -- the edges' figures: 5 % band of the 40 V step (2 V) for the settling, 10 .. 90 % rise
            variable edge_time, peak, last_level, error_sum, error_square_sum : real := 0.0;
            variable rising : boolean := true;
            variable rise_start, rise_end, settled_at : real;
            variable counted, edges : natural := 0;
            variable settling_sum, rise_sum, overshoot_max : real := 0.0;
            file trace : text;
            variable ln : line;
        begin
            if write_trace then
                file_open(trace, g_out_file, write_mode);
                write(ln, string'("t,v_ref,v_c1,v_c2,i_l1,v_estimate,i_estimate,i_ref,u_ref,du,iload"));
                writeline(trace, ln);
            end if;
            for h in 0 to periods - 1 loop
                -- the reference: -20 V the first half of a cycle, +20 V the second
                if (natural(t / 5.0e-3) mod 2) = 0 then v_ref := -g_amplitude; else v_ref := g_amplitude; end if;

                -- the period's start: the bridge applies the reference computed in the one before,
                -- its average (1.03 of the reference less 4.2 V, as measured) or (board_like)
                -- switched: +vdc for the duty centered on the period's middle, else -vdc
                u_applied  := u_next;
                if g_bench_plant then
                    u_bridge := realmax(-vdc, realmin(vdc, bridge_gain * u_applied + bridge_offset));
                else
                    u_bridge := realmax(-vdc, realmin(vdc, 1.03 * u_applied - 4.2));
                end if;
                duty       := 0.5 + 0.5 * u_bridge / vdc;
                at_middle  := duty >= 0.5;
                -- the mid sample: the longer part's middle and the filter's delay (2.4 us)
                if at_middle then mid_position := 0.5 + 2.4e-6 / period; else mid_position := 2.4e-6 / period; end if;
                -- the voltage's reading 8 us after the edge that starts the longer part (it may fall
                -- in the next period)
                if reading_pending(0) then slot := 1; else slot := 0; end if;
                if at_middle then
                    reading_at(slot) := t + (0.5 - duty / 2.0) * period + 8.0e-6;
                else
                    reading_at(slot) := t + (0.5 + duty / 2.0) * period + 8.0e-6;
                end if;
                reading_pending(slot) := true;
                if at_middle then reading_offset(slot) := reading_offset_high; else reading_offset(slot) := reading_offset_low; end if;
                i_sum_this := 0.0;
                for n in 1 to 2 * substeps loop
                    position := (real(n) - 0.5) / real(2 * substeps);
                    if board_like then
                        if abs(position - 0.5) < duty / 2.0 then u_bridge := vdc; else u_bridge := -vdc; end if;
                    end if;
                    rk4(t, plant, dt / real(substeps));
                    t := t + dt / real(substeps);
                    -- the measured current: (board_like) through the sigma-delta's filter
                    if board_like then
                        f1 := f1 + sdm_alpha * (plant(0) - f1);
                        f2 := f2 + sdm_alpha * (f1 - f2);
                        f3 := f3 + sdm_alpha * (f2 - f3);
                        i_measured := f3;
                    else
                        i_measured := plant(0);
                    end if;
                    i_sum_this := i_sum_this + i_measured;
                    if position <= mid_position and position + 1.0 / real(2 * substeps) > mid_position then
                        i_mid := i_measured;
                    end if;
                    for r in 0 to 1 loop
                        if reading_pending(r) and t >= reading_at(r) then
                            if reading_count < max_readings then
                                if g_bench_plant then
                                    reading_sum := reading_sum + to_fixed(plant(1) + reading_offset(r) + reading_noise * gaussian);
                                else
                                    reading_sum := reading_sum + to_fixed(plant(1) + 4.0 * gaussian);
                                end if;
                                reading_count := reading_count + 1;
                            end if;
                            reading_pending(r) := false;
                        end if;
                    end loop;
                end loop;
                if not board_like then
                    i_mid := i_sum_this / real(2 * substeps);   -- the average voltage: the period's mean
                end if;
                if g_bench_plant then
                    if at_middle then i_mid := i_mid + mid_error_high; else i_mid := i_mid + mid_error_low; end if;
                end if;

                -- the observer's step at the mid sample, with the reference the bridge applies this
                -- period; its readings since the last
                obs := observer_step(obs, observer_kf, to_fixed(u_applied), to_fixed(i_mid),
                                     readings_mean(reading_sum, reading_count, obs), true, at_middle,
                                     reading_count > 0);
                reading_sum   := fixed_zero;
                reading_count := 0;
                obs_real := to_real(obs);

                -- the control from the estimates, its reference for the next period
                control := voltage_control_step(control, d, observer_k, v_ref, obs_real.i, obs_real.v,
                                                obs_real.integral_i, -obs_real.integral_v, u_applied);
                -- the reference's change a period on, where it should be steady
                if t > 10.0e-3 and (natural(t / 1.0e-3) mod 5) >= 3 then
                    alternation_sum := alternation_sum + (control.u_ref - u_previous)**2;
                    alternation_count := alternation_count + 1;
                end if;
                u_previous := control.u_ref;
                u_next := control.u_ref;
                if control.current_limited or control.voltage_limited or control.bridge_limited then
                    figures.limited_steps := figures.limited_steps + 1;
                end if;

                -- the figures, after the first cycle: each edge's rise, overshoot, settling
                if t > 10.0e-3 then
                    if (v_ref > 0.0) /= rising or edges = 0 then
                        if edges > 0 then
                            settling_sum := settling_sum + (settled_at - edge_time);
                            rise_sum := rise_sum + (rise_end - rise_start);
                        end if;
                        rising := v_ref > 0.0;
                        edge_time := t;
                        peak := 0.0;
                        rise_start := -1.0; rise_end := -1.0; settled_at := t;
                        edges := edges + 1;
                    end if;
                    -- C1's voltage relative to the step: 0 at the old level, 1 at the new
                    last_level := (plant(1) - (-v_ref)) / (2.0 * v_ref);
                    if rise_start < 0.0 and last_level > 0.1 then rise_start := t; end if;
                    if rise_end < 0.0 and last_level > 0.9 then rise_end := t; end if;
                    peak := realmax(peak, last_level - 1.0);
                    overshoot_max := realmax(overshoot_max, peak);
                    if abs(last_level - 1.0) > 0.05 then settled_at := t; end if;
                    -- the last 2 ms of each half cycle: the steady error and noise
                    if t - edge_time > 3.0e-3 then
                        counted := counted + 1;
                        error_sum := error_sum + (plant(1) - v_ref);
                        error_square_sum := error_square_sum + (plant(1) - v_ref)**2;
                    end if;
                    -- the inductor current's mean over the last period: the switching ripple off
                    figures.i_peak := realmax(figures.i_peak, abs(i_sum_this / real(2 * substeps)));
                end if;

                if write_trace then
                    write(ln, t, right, 0, 8); write(ln, string'(","));
                    write(ln, v_ref, right, 0, 2); write(ln, string'(","));
                    write(ln, plant(1), right, 0, 4); write(ln, string'(","));
                    write(ln, plant(3), right, 0, 4); write(ln, string'(","));
                    write(ln, plant(0), right, 0, 4); write(ln, string'(","));
                    write(ln, obs_real.v, right, 0, 4); write(ln, string'(","));
                    write(ln, obs_real.i, right, 0, 4); write(ln, string'(","));
                    write(ln, control.i_ref, right, 0, 4); write(ln, string'(","));
                    write(ln, control.u_ref, right, 0, 3); write(ln, string'(","));
                    write(ln, obs_real.integral_i, right, 0, 3); write(ln, string'(","));
                    write(ln, -obs_real.integral_v, right, 0, 4);
                    writeline(trace, ln);
                end if;
            end loop;
            if write_trace then
                file_close(trace);
            end if;
            figures.overshoot     := overshoot_max * 100.0;
            figures.rise_time     := rise_sum / real(edges - 1);
            figures.settling_time := settling_sum / real(edges - 1);
            figures.steady_error  := error_sum / real(counted);
            figures.steady_noise  := sqrt(error_square_sum / real(counted) - figures.steady_error**2);
            figures.u_alternation := sqrt(alternation_sum / real(realmax(1.0, real(alternation_count))));
            return figures;
        end function;

        procedure show(current_hz, voltage_hz, b : real; f : figures_record) is
        begin
            info("current " & integer'image(integer(current_hz)) & " Hz, voltage " & integer'image(integer(voltage_hz)) &
                 " Hz, b " & real'image(b) & ": overshoot " & integer'image(integer(f.overshoot)) & " %, 10..90 % in " &
                 integer'image(integer(f.rise_time * 1.0e6)) & " us, settled (5 %) in " &
                 integer'image(integer(f.settling_time * 1.0e6)) & " us, steady " &
                 real'image(f.steady_error) & " V +- " & real'image(f.steady_noise) & " V rms, peak current " &
                 real'image(f.i_peak) & " A, limited steps " & integer'image(f.limited_steps) &
                 ", the reference's change a period " & real'image(f.u_alternation) & " V rms");
        end procedure;

        type real_list is array (natural range <>) of real;
        constant currents : real_list := (1500.0, 2000.0, 3000.0);
        constant sweep_current   : real_list := (2000.0, 3000.0, 4000.0);
        constant sweep_voltage   : real_list := (500.0, 750.0, 1000.0, 1500.0);
        constant sweep_zero      : real_list := (0.1, 0.2, 0.3);
        constant sweep_b         : real_list := (0.7, 1.0);
        constant sweep_prefilter : real_list := (0.0, 500.0, 1000.0, 2000.0);
        constant voltages : real_list := (300.0, 500.0, 800.0);
        constant weights  : real_list := (1.0, 0.6, 0.3);
        constant observer_hz : real_list := (100.0, 30.0, 10.0);
        constant observer_current : real_list := (3000.0, 1500.0, 1000.0);
        constant plant_l1 : real_list := (0.6e-3, 0.83e-3, 1.1e-3);
        constant plant_c1 : real_list := (11.0e-6, 6.0e-6);
        constant prefilter_scan : real_list := (0.0, 500.0, 1000.0, 2000.0);
        type zero_scan_record is record
            b, zero, voltage_hz : real;
        end record;
        type zero_scan_array is array (0 to 4) of zero_scan_record;
        constant zero_scan : zero_scan_array := ((0.6, 0.2, 800.0), (1.0, 0.2, 800.0), (1.0, 0.05, 1200.0),
                                                 (1.0, 0.02, 1200.0), (1.0, 0.0, 1200.0));
        constant scan_current : real_list := (3000.0, 1000.0);
        variable f : figures_record;
    begin
        test_runner_setup(runner, runner_cfg);

        while test_suite loop
            -- the sweep a test a current loop's bandwidth (run side by side)
            if run("tune_the_loops_at_1500_hz") or run("tune_the_loops_at_2000_hz")
               or run("tune_the_loops_at_3000_hz") then
                for ci in currents'range loop
                    if running_test_case = "tune_the_loops_at_" & integer'image(integer(currents(ci))) & "_hz" then
                        for vi in voltages'range loop
                            if voltages(vi) < currents(ci) / 2.5 then
                                for bi in weights'range loop
                                    f := run_square(currents(ci), voltages(vi), weights(bi), 3, false);
                                    show(currents(ci), voltages(vi), weights(bi), f);
                                end loop;
                            end if;
                        end loop;
                    end if;
                end loop;

            elsif run("the_voltage_pis_zero") then
                -- the setpoint weight and the voltage PI's zero (a share of its bandwidth): with
                -- the observer's load current fed forward, little integral is needed, and a low
                -- zero leaves no slow tail after the step
                for n in 0 to 4 loop
                    f := run_square(g_current_hz, zero_scan(n).voltage_hz, zero_scan(n).b, 4, false, g_observer_voltage_hz,
                                    i_max, g_observer_current_hz, true, zero_scan(n).zero, 0.0);
                    info("b " & real'image(zero_scan(n).b) & ", the zero " & real'image(zero_scan(n).zero) & ":");
                    show(g_current_hz, zero_scan(n).voltage_hz, zero_scan(n).b, f);
                end loop;

            elsif run("the_prefilter") then
                -- the reference through the prefilter before the voltage PI, its slope fed forward
                -- (0 Hz: none), and the prefilter without the feedforward
                for n in 0 to 3 loop
                    f := run_square(g_current_hz, g_voltage_hz, g_setpoint_weight, 4, false, g_observer_voltage_hz,
                                    i_max, g_observer_current_hz, true, g_voltage_zero, prefilter_scan(n));
                    info("the prefilter " & real'image(prefilter_scan(n)) & " Hz, fed forward:");
                    show(g_current_hz, g_voltage_hz, g_setpoint_weight, f);
                end loop;
                f := run_square(g_current_hz, g_voltage_hz, g_setpoint_weight, 4, false, g_observer_voltage_hz,
                                i_max, g_observer_current_hz, true, g_voltage_zero, g_prefilter_hz, 0.0);
                info("the prefilter " & real'image(g_prefilter_hz) & " Hz, not fed forward:");
                show(g_current_hz, g_voltage_hz, g_setpoint_weight, f);

            elsif run("the_observers_voltage_bandwidth") then
                for n in 0 to 2 loop
                    f := run_square(g_current_hz, g_voltage_hz, g_setpoint_weight, 4, false, observer_hz(n));
                    info("the observer's voltage loop " & real'image(observer_hz(n)) & " Hz:");
                    show(g_current_hz, g_voltage_hz, g_setpoint_weight, f);
                end loop;

            elsif run("the_current_limit_holds") then
                -- 1 A: the 40 V steps slew at 1 A / 18 uF ~ 55 V/ms, no windup after
                f := run_square(g_current_hz, g_voltage_hz, g_setpoint_weight, 4, false, g_observer_voltage_hz, 1.0);
                show(g_current_hz, g_voltage_hz, g_setpoint_weight, f);
                check(f.i_peak < 1.3, "the inductor current's mean within the 1 A limit and the current loop's overshoot as it takes hold");
                check(f.overshoot < 10.0, "no windup: overshoot under 10 %");
                check(f.settling_time < 3.0e-3, "settled within 3 ms");

            elsif run("the_observers_current_bandwidth") then
                -- the board's 3 kHz oscillation (2026-10-10): the switched bridge and the
                -- sigma-delta's filter show it; the averaged model did not
                for n in 0 to 2 loop
                    f := run_square(g_current_hz, g_voltage_hz, g_setpoint_weight, 3, false, g_observer_voltage_hz,
                                    i_max, observer_current(n), true);
                    info("the observer's current loop " & real'image(observer_current(n)) & " Hz (switched, filtered):");
                    show(g_current_hz, g_voltage_hz, g_setpoint_weight, f);
                end loop;
                f := run_square(g_current_hz, g_voltage_hz, g_setpoint_weight, 3, false, g_observer_voltage_hz,
                                i_max, 3000.0, false);
                info("the observer's current loop 3000 Hz, the averaged model:");
                show(g_current_hz, g_voltage_hz, g_setpoint_weight, f);

            elsif run("the_plant_against_the_model") then
                -- the plant's L1 and C1 off the observer's and control's model. The board's
                -- oscillation at half the control's rate (the observer's current loop at 3 kHz,
                -- 2026-10-10) comes with the inductor below the model's: 0.6 mH oscillates at 3 kHz
                -- (54 V rms the reference's change a period, 64 % overshoot), not at 1 kHz
                for li in 0 to 2 loop
                    for ci in 0 to 1 loop
                        l1 := plant_l1(li);
                        c1 := plant_c1(ci);
                        for oi in 0 to 1 loop
                            f := run_square(g_current_hz, g_voltage_hz, g_setpoint_weight, 3, false, g_observer_voltage_hz,
                                            i_max, scan_current(oi), true);
                            info("plant L1 " & real'image(l1 * 1.0e3) & " mH, C1 " & real'image(c1 * 1.0e6) &
                                 " uF, the observer's current loop " & real'image(scan_current(oi)) & " Hz: overshoot " &
                                 integer'image(integer(f.overshoot)) & " %, steady +- " & real'image(f.steady_noise) &
                                 " V, the reference's change a period " & real'image(f.u_alternation) & " V rms");
                            -- the default 1 kHz holds with the inductor 30 % low or high
                            if scan_current(oi) = g_observer_current_hz then
                                check(f.u_alternation < 15.0, "no oscillation at half the control's rate");
                                -- with C1 at 6 uF the second stage resonates near the 40 kHz
                                -- switching: +-3 V of ripple on the voltage, ~7 % of the overshoot
                                check(f.overshoot < 25.0, "overshoot under 25 %");
                            end if;
                        end loop;
                    end loop;
                end loop;
                l1 := 0.83e-3;
                c1 := 11.0e-6;

            elsif run("the_bench_control_sweep") then
                -- the control's tuning on the bench's model (figures only): the current and voltage loops, the
                -- voltage PI's zero, the setpoint weight, the prefilter
                for ci in 0 to 2 loop
                    for vi in 0 to 3 loop
                        for zi in 0 to 2 loop
                            for bi in 0 to 1 loop
                                for pi in 0 to 3 loop
                                    f := run_square(sweep_current(ci), sweep_voltage(vi), sweep_b(bi), 3, false,
                                                    g_observer_voltage_hz, voltage_zero => sweep_zero(zi),
                                                    prefilter_hz => sweep_prefilter(pi));
                                    info("sweep " & real'image(sweep_current(ci)) & " " & real'image(sweep_voltage(vi)) & " " &
                                         real'image(sweep_zero(zi)) & " " & real'image(sweep_b(bi)) & " " &
                                         real'image(sweep_prefilter(pi)) & " : " & real'image(f.overshoot) & " " &
                                         real'image(f.rise_time) & " " & real'image(f.settling_time) & " " &
                                         real'image(f.steady_error) & " " & real'image(f.steady_noise) & " " &
                                         real'image(f.i_peak) & " " & real'image(f.u_alternation) & " " &
                                         integer'image(f.limited_steps));
                                end loop;
                            end loop;
                        end loop;
                    end loop;
                end loop;

            elsif run("the_bench") then
                -- figures only: how close the simulation comes to the bench (no checks)
                f := run_square(g_current_hz, g_voltage_hz, g_setpoint_weight, 4, true, g_observer_voltage_hz);
                show(g_current_hz, g_voltage_hz, g_setpoint_weight, f);

            elsif run("square_wave") then
                f := run_square(g_current_hz, g_voltage_hz, g_setpoint_weight, 4, true, g_observer_voltage_hz);
                show(g_current_hz, g_voltage_hz, g_setpoint_weight, f);
                check(f.overshoot < 10.0, "overshoot under 10 %");
                check(f.settling_time < 2.0e-3, "settled within 5 % in 2 ms");
                check(f.steady_noise < 1.0, "steady within 1 V rms");
                check(abs(f.steady_error) < 0.5, "the steady error within 0.5 V");
                check(f.i_peak <= i_max + 1.0, "the current within its limit (and the ripple of a period)");
            end if;
        end loop;

        test_runner_cleanup(runner);
        wait;
    end process;

end vunit_simulation;
