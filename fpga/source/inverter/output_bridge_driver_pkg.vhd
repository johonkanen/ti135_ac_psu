library ieee;
    use ieee.std_logic_1164.all;

    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.full_bridge_pkg.all;

-- output_bridge_driver's ports: the output bridge (a full bridge at 40 kHz) armed, started, stopped and brought
-- down, its duty or voltage reference, whatever drives it (output_bridge_test from its registers, the supply
-- sequencer through it). The user's process, a combinational one, assigns the record (init first) and calls:
--
--     arm_output(driver_in);                 -- start at the sample timer's next period once allowed
--     stop_output(driver_in);                -- stop; in closed loop the output brought down first
--     if output_is_running(driver_out) ...   -- the bridge switching
--     if output_is_active(driver_out) ...    -- armed or running, its ramp down too
--
-- The driver's events (driver_out.events) say on the clock they happen which of its steps it takes, for a user
-- that keeps state of its own alongside (the test's references and counts).
package output_bridge_driver_pkg is

    -- taken at the start
    type output_bridge_settings is record
        voltage_mode    : boolean;        -- a voltage reference through voltage_modulator, not a duty
        closed_loop     : boolean;        -- the reference the control's (control_u); with voltage_mode
        start_duty      : fixed_number;   -- the first periods' duty, open loop
        start_reference : fixed_number;   -- the first periods' voltage reference, voltage mode
        from_reference  : boolean;        -- voltage mode: the first period at start_reference too, not at 0 V
    end record;

    constant output_bridge_settings_init : output_bridge_settings :=
        (voltage_mode => false, closed_loop => false, start_duty => to_fixed(0.5), start_reference => fixed_zero,
         from_reference => false);

    type output_bridge_driver_in_record is record
        arm             : boolean;          -- a clock's pulse
        stop            : boolean;          -- a clock's pulse
        allowed         : boolean;          -- the DHB running: the bridge off at once without it
        trip            : boolean;          -- the protection's: off at once
        dc_voltage      : fixed_number;     -- the bridge's DC link, voltage mode's
        control_u       : fixed_number;     -- closed loop: the control's bridge reference, with
        control_ready   : boolean;          --   a clock's ready
        deadtime        : dhb_count;        -- clock counts, any time
        mid_delay       : dhb_count;        -- the mid request past the longer part's middle, clock counts
        settings        : output_bridge_settings;
        -- at each period start while running: the run ends (open loop) or is brought down (closed loop) ...
        finish          : boolean;
        -- ... and in open loop the step: the duty, or the voltage reference in voltage mode, from this period
        step            : boolean;
        step_duty       : fixed_number;
        step_reference  : fixed_number;
    end record;

    constant output_bridge_driver_in_init : output_bridge_driver_in_record :=
        (arm => false, stop => false, allowed => false, trip => false, dc_voltage => fixed_zero,
         control_u => fixed_zero, control_ready => false, deadtime => 13, mid_delay => 170,
         settings => output_bridge_settings_init,
         finish => false, step => false, step_duty => to_fixed(0.5), step_reference => fixed_zero);

    -- which of the driver's steps happens on this clock (at most one)
    type output_bridge_events is record
        stopped       : boolean;   -- everything off: a trip, the DHB gone, or a stop outside a closed loop run
        bringing_down : boolean;   -- a stop in a closed loop run: the output brought down
        arming        : boolean;
        starting      : boolean;   -- the run starts with the settings
        closed_period : boolean;   -- a period starts in a closed loop run
        open_period   : boolean;   -- a period starts in an open loop run
    end record;

    type output_bridge_driver_out_record is record
        leg1, leg2        : dhb_leg_gates;
        sample            : boolean;        -- the carrier's (each period's start and middle), a timer's when off
        adc_request       : boolean;        -- 5 us after each of leg 1's edges (full_bridge), a timer's when off
        adc_after_edge    : boolean;        -- with adc_request: after a switching edge (the bridge on), its error the edge's
        adc_after_rising  : boolean;        -- with it: after leg 1's rising edge (else its falling one)
        mid_request       : boolean;        -- the period's start and middle and the current filter's delay, a timer's when off
        mid_is_middle     : boolean;        -- with mid_request: the period's middle one (else its start's)
        mid_start_weight  : mid_weight;     -- the start's sample's weight, eighths (full_bridge); half when off
        period_start      : boolean;
        running           : boolean;        -- the bridge switching
        armed             : boolean;
        active            : boolean;        -- armed or running, its ramp down too
        run_state         : boolean;        -- the run's state (running before allowed and trip gate it)
        closed_loop       : boolean;        -- the run's mode
        ramping_down      : boolean;        -- closed loop: the output being brought down
        applied_reference : fixed_number;   -- the voltage reference the bridge applies now
        timer_period_end  : boolean;        -- the sample timer's last clock of a period
        events            : output_bridge_events;
    end record;

    procedure arm_output(signal driver_in : out output_bridge_driver_in_record);
    procedure stop_output(signal driver_in : out output_bridge_driver_in_record);
    function output_is_running(driver_out : output_bridge_driver_out_record) return boolean;
    function output_is_active(driver_out : output_bridge_driver_out_record) return boolean;

end package output_bridge_driver_pkg;

package body output_bridge_driver_pkg is

    procedure arm_output(signal driver_in : out output_bridge_driver_in_record) is
    begin
        driver_in.arm <= true;
    end procedure;

    procedure stop_output(signal driver_in : out output_bridge_driver_in_record) is
    begin
        driver_in.stop <= true;
    end procedure;

    function output_is_running(driver_out : output_bridge_driver_out_record) return boolean is
    begin
        return driver_out.running;
    end function;

    function output_is_active(driver_out : output_bridge_driver_out_record) return boolean is
    begin
        return driver_out.active;
    end function;

end package body output_bridge_driver_pkg;
