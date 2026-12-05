library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;


-- gate_power's ports: the six gate driver supplies' PWM.
package gate_power_pkg is

    type gate_power_in_record is record
        force_on : boolean;   -- the supply sequencer's hold: all six enabled
    end record;

    constant gate_power_in_init : gate_power_in_record :=
        (force_on => false);

    type gate_power_out_record is record
        pwm    : std_logic_vector(1 to 6);   -- the supplies' transformer drives
        all_on : boolean;   -- all six on now
    end record;

end package gate_power_pkg;
