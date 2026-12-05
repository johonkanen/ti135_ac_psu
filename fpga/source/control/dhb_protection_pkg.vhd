library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;


-- dhb_protection's ports: the trips on the scaled measurements.
package dhb_protection_pkg is

    type dhb_protection_in_record is record
        clear : boolean;   -- a clock's pulse: the latched trip cleared (the sequencer's)
    end record;

    constant dhb_protection_in_init : dhb_protection_in_record :=
        (clear => false);

    type dhb_protection_out_record is record
        trip : boolean;   -- latched: everything off until cleared
    end record;

end package dhb_protection_pkg;
