library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;

-- The output bridge's complementary (bipolar) modulation as functions, in clock counts, so the
-- same ones serve the RTL (full_bridge_modulator computes get_switch_times' result on a
-- fixed_dsp, bridge_carrier maps it with dhb_modulator_pkg's get_bridge_state of to_carrier_times) and an ODE simulation
-- (get_segments). Split as the DHB's (dhb_modulator_pkg): the modulator gives each period's
-- switch times, the carrier maps them onto its count, dhb_deadtime adds the dead time.
--
-- Center aligned (symmetric): leg 1's high side is on for duty * period counts centered on the
-- period's middle, from leg1_on = (period - high) / 2 up to leg1_off = leg1_on + high, leg 2 its
-- complement (centered on the period's start, across the period's end): the bridge's output
-- averages (2 * duty - 1) * Vdc. Each part's middle is at a fixed place, the period's middle or
-- its start, whatever the duty: there the inductor current is the period's average. The bridge
-- state bit 0 is leg 1's ('1' its high side), bit 1 leg 2's.
package full_bridge_modulator_pkg is

    type fb_switch_times is record
        period   : dhb_count;   -- clock counts
        leg1_on  : dhb_count;   -- leg 1 high from it ...
        leg1_off : dhb_count;   -- ... up to it, centered on the period's middle
    end record;

    -- the times of leg 1 high for high counts of the period, centered
    function centered(period, high : dhb_count) return fb_switch_times;

    constant fb_switch_times_init : fb_switch_times := (others => 0);

    -- the duty kept within 0 .. 1
    function limit_duty(duty : fixed_number) return fixed_number;

    -- the switch times of a period: leg1_off = floor(duty * period), as the fixed_dsp gives
    -- it (the duty's 20 fractional bits off)
    function get_switch_times(period : dhb_count; duty : fixed_number) return fb_switch_times;

    -- the bridge state at a count: "10" leg 1 high (leg 2 low), "01" the other way
    function get_bridge_state(counter : dhb_count; times : fb_switch_times) return dhb_bridge_state;

    -- the same times as bridge_carrier takes them (dhb_modulator_pkg's: each leg high from its on count up to its
    -- off count): leg 1 from 0 to leg1_off, leg 2 from there to the period's end
    function to_carrier_times(times : fb_switch_times) return dhb_switch_times;

    -- a period's segments for an ODE simulation: from start, the state, in clock counts
    type fb_segment is record
        start : dhb_count;
        state : dhb_bridge_state;
    end record;
    type fb_segment_array is array (0 to 2) of fb_segment;
    function get_segments(times : fb_switch_times) return fb_segment_array;

    -- full_bridge_modulator's ports
    type full_bridge_modulator_in_record is record
        modulation_requested : boolean;   -- the carrier's: compute the next period's times
        period               : dhb_count;
        duty                 : fixed_number;
    end record;

    constant full_bridge_modulator_in_init : full_bridge_modulator_in_record :=
        (modulation_requested => false, period => 0, duty => fixed_zero);

    type full_bridge_modulator_out_record is record
        modulation_ready : boolean;
        switch_times     : fb_switch_times;
    end record;

end package full_bridge_modulator_pkg;

package body full_bridge_modulator_pkg is

    constant one : fixed_number := to_fixed(1.0);

    function limit_duty(duty : fixed_number) return fixed_number is
    begin
        if duty < fixed_zero then
            return fixed_zero;
        elsif duty > one then
            return one;
        end if;
        return duty;
    end function;

    function centered(period, high : dhb_count) return fb_switch_times is
        variable on_count : dhb_count := (period - high) / 2;
    begin
        return (period => period, leg1_on => on_count, leg1_off => on_count + high);
    end function;

    function get_switch_times(period : dhb_count; duty : fixed_number) return fb_switch_times is
        variable product : signed(63 downto 0);
    begin
        product := limit_duty(duty) * to_signed(period, 32);
        return centered(period, to_integer(shift_right(product, fixed_radix)(16 downto 0)));
    end function;

    function get_bridge_state(counter : dhb_count; times : fb_switch_times) return dhb_bridge_state is
    begin
        if counter >= times.leg1_on and counter < times.leg1_off then
            return "10";
        end if;
        return "01";
    end function;

    -- leg 2 high from leg1_off across the period's end up to leg1_on (the carrier wraps an interval whose off is
    -- below its on); with leg 1 never high, leg 2 the whole period
    function to_carrier_times(times : fb_switch_times) return dhb_switch_times is
    begin
        if times.leg1_off = times.leg1_on then
            return (period => times.period, primary_on => times.leg1_on, primary_off => times.leg1_off,
                    secondary_on => 0, secondary_off => times.period);
        end if;
        return (period => times.period, primary_on => times.leg1_on, primary_off => times.leg1_off,
                secondary_on => times.leg1_off, secondary_off => times.leg1_on);
    end function;

    function get_segments(times : fb_switch_times) return fb_segment_array is
    begin
        return ((start => 0, state => "01"), (start => times.leg1_on, state => "10"),
                (start => times.leg1_off, state => "01"));
    end function;

end package body full_bridge_modulator_pkg;
