library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;

-- voltage_modulator's ports: a voltage reference turned into the bridge's duty with its DC link's voltage.
package voltage_modulator_pkg is

    type voltage_modulator_in_record is record
        request           : boolean;   -- a clock's pulse
        voltage_reference : fixed_number;
        dc_voltage        : fixed_number;
    end record;

    constant voltage_modulator_in_init : voltage_modulator_in_record :=
        (request => false, voltage_reference => fixed_zero, dc_voltage => fixed_zero);

    type voltage_modulator_out_record is record
        duty    : fixed_number;
        limited : boolean;   -- the duty at an end of its range
        ready   : boolean;   -- a clock's pulse
    end record;

end package voltage_modulator_pkg;
