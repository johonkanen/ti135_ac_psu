library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;

-- full_bridge's ports: the output bridge, complementary modulation from a duty.
package full_bridge_pkg is

    -- the mid samples' weights, eighths: the period's start sample (the middle of leg 2's part) has this, the
    -- middles' (of leg 1's) the rest. Half each while both parts are wide; as one gets narrow the edges' spikes,
    -- still decaying 5 us on, are in its sample (issues.md 32), so its weight goes down in steps to none
    subtype mid_weight is natural range 0 to 8;
    constant mid_weight_half : mid_weight := 4;
    -- the narrow part's width, clock counts at 125 MHz: under it no weight (6.1 us: the filter's delay after its
    -- middle is 4.4 us from its first edge), a step more every 128 counts, half from 1152 (9.2 us)
    constant mid_no_weight_counts   : natural := 768;
    constant mid_weight_step_counts : natural := 128;
    function get_mid_weight(high_part, low_part : natural) return mid_weight;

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
        mid_start_weight : mid_weight;  -- with the middle one: the start's sample's weight, from the period's parts
    end record;

end package full_bridge_pkg;

package body full_bridge_pkg is

    -- the narrow part's sample's weight, 0 .. 4
    function narrow_weight(counts : natural) return mid_weight is
    begin
        for step in 0 to mid_weight_half - 1 loop
            if counts < mid_no_weight_counts + step * mid_weight_step_counts then
                return step;
            end if;
        end loop;
        return mid_weight_half;
    end function;

    function get_mid_weight(high_part, low_part : natural) return mid_weight is
    begin
        if low_part <= high_part then
            return narrow_weight(low_part);
        end if;
        return 8 - narrow_weight(high_part);
    end function;

end package body full_bridge_pkg;
