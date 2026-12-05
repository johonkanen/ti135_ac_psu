library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;

-- dhb_voltage_controller's ports: the DHB's voltage control, its phase shift for dhb_bridge.
package dhb_voltage_controller_pkg is

    type dhb_voltage_controller_in_record is record
        run : boolean;   -- the bridge running: else the integrator cleared, the phase 0
    end record;

    constant dhb_voltage_controller_in_init : dhb_voltage_controller_in_record :=
        (run => true);

    type dhb_voltage_controller_out_record is record
        phase             : dhb_phase;   -- carrier clock counts, > 0 the primary leads
        secondary_voltage : fixed_number;   -- the secondary DC link, low pass filtered
    end record;

end package dhb_voltage_controller_pkg;
