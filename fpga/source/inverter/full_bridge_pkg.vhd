library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;

-- full_bridge's ports: the output bridge, complementary modulation from a duty.
package full_bridge_pkg is

    type full_bridge_in_record is record
        enable   : boolean;
        period   : dhb_count;   -- clock counts
        duty     : fixed_number;   -- 0 .. 1
        deadtime : dhb_count;   -- clock counts
        mid_delay : dhb_count;  -- the mid request's counts past the longer part's middle (the filter's delay)
    end record;

    constant full_bridge_in_init : full_bridge_in_record :=
        (enable => false, period => 0, duty => fixed_zero, deadtime => 0, mid_delay => 170);

    type full_bridge_out_record is record
        leg1         : dhb_leg_gates;
        leg2         : dhb_leg_gates;
        period_start : boolean;   -- each period's start
        sample       : boolean;   -- its start and middle
        adc_request  : boolean;   -- a set time after each of leg 1's edges (the shorter part's left out when short)
        adc_after_rising : boolean;  -- with adc_request: after leg 1's rising edge (else its falling one)
        mid_request  : boolean;   -- each period's start and middle, a set time on (the current filter's delay)
        mid_is_middle : boolean;  -- with mid_request: the period's middle one (else its start's)
    end record;

end package full_bridge_pkg;
