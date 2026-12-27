library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.scope_pkg.all;
    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.full_bridge_pkg.all;

-- output_bridge_test's ports: the output bridge's driver (open loop steps, voltage mode, the closed loop and the
-- waveform).
package output_bridge_test_pkg is

    type output_bridge_test_in_record is record
        allowed           : boolean;        -- the DHB running
        trip              : boolean;        -- the protection's: everything off
        dc_voltage        : fixed_number;   -- the bridge's DC link, voltage mode's
        control_u         : fixed_number;   -- the closed loop's bridge reference (output_control_processor), with
        control_ready     : boolean;        --   a clock's ready
        waveform_ref      : fixed_number;   -- the waveform player's point held
        waveform_finished : boolean;
        stop              : boolean;        -- pulses
        arm               : boolean;
        discharge         : boolean;        -- a level: the run is a discharge of the DC link (output_bridge_test)
        filter_voltage    : fixed_number;   -- the output filter's, where a discharge begins
    end record;

    constant output_bridge_test_in_init : output_bridge_test_in_record :=
        (allowed => false, trip => false, dc_voltage => fixed_zero, control_u => fixed_zero, control_ready => false,
         waveform_ref => fixed_zero, waveform_finished => false, stop => false, arm => false, discharge => false,
         filter_voltage => fixed_zero);

    type output_bridge_test_out_record is record
        leg1              : dhb_leg_gates;
        leg2              : dhb_leg_gates;
        sample            : boolean;        -- the carrier's: each period's start and middle
        adc_request       : boolean;        -- the board ADC's synchronous conversion (output_bridge_driver)
        adc_after_edge    : boolean;        -- with it: after a switching edge (the bridge on)
        adc_after_rising  : boolean;        -- with it: after leg 1's rising edge (else its falling one)
        sync_offset_rising  : signed(15 downto 0);  -- counts taken off a reading after leg 1's rising edge (register 15)
        sync_offset_falling : signed(15 downto 0);  -- after its falling edge (register 16)
        timer_period_end  : boolean;        -- the 40 kHz sample timer's last clock of a period (the DHB's starts' mark)
        mid_request       : boolean;        -- the filtered currents' samples, twice a period (output_bridge_driver)
        mid_is_middle     : boolean;        -- with mid_request: the period's middle one
        mid_start_weight  : mid_weight;     -- the start's sample's weight, eighths (full_bridge_pkg)
        running           : boolean;
        applied_reference : fixed_number;   -- the voltage reference the bridge applies now
        closed_loop       : boolean;        -- the closed loop running
        voltage_reference : fixed_number;   -- its reference
        period_start      : boolean;
        waveform_start    : boolean;        -- to the waveform player
        waveform_step     : boolean;
        active            : boolean;        -- armed or running, its ramp down too
        discharge_at_zero : boolean;        -- a discharge running, the output filter brought to 0 V
        probe             : scope_sample;
    end record;

end package output_bridge_test_pkg;
