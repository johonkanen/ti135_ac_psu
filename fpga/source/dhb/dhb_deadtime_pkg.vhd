library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.dhb_modulator_pkg.all;

-- dhb_deadtime's ports: a two leg bridge's state turned into its four gates, with the dead time.
package dhb_deadtime_pkg is

    type dhb_deadtime_in_record is record
        enable       : boolean;   -- false: every gate off
        leg_enable   : std_logic_vector(0 to 1);   -- a leg's gates allowed
        bridge_state : dhb_bridge_state;   -- from the carrier, '1' a leg's high side
        deadtime     : dhb_count_array;   -- clock counts, a leg
    end record;

    constant dhb_deadtime_in_init : dhb_deadtime_in_record :=
        (enable => false, leg_enable => "00", bridge_state => "00", deadtime => (0, 0));

    type dhb_deadtime_out_record is record
        gates : dhb_gates;
    end record;

end package dhb_deadtime_pkg;
