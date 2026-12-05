library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.dhb_modulator_pkg.all;
    use work.scope_pkg.all;

-- input_boost_control's ports (its steps on the processor: boost_step_pkg).
package input_boost_control_pkg is

    type input_boost_control_in_record is record
        trip    : boolean;   -- the protection's
        inhibit : boolean;   -- the face panel's STOP: no boost meanwhile
        start   : boolean;   -- a clock's pulse (the sequencer's)
    end record;

    constant input_boost_control_in_init : input_boost_control_in_record :=
        (trip => false, inhibit => false, start => false);

    type input_boost_control_out_record is record
        running      : boolean;
        at_reference : boolean;   -- the link at the reference
        leg1         : dhb_leg_gates;
        leg2         : dhb_leg_gates;
        probe        : scope_sample;
    end record;

end package input_boost_control_pkg;
