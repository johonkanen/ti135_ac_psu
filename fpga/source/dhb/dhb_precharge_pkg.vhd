library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.dhb_modulator_pkg.all;

-- dhb_precharge's ports: the secondary DC link's precharge through the primary leg's widening pulses.
package dhb_precharge_pkg is

    type dhb_precharge_in_record is record
        start             : boolean;
        stop              : boolean;
        period_start      : boolean;   -- the carrier's
        primary_voltage   : integer;   -- the DC links, the same scaling
        secondary_voltage : integer;
        settings          : dhb_precharge_settings;
    end record;

    constant dhb_precharge_in_init : dhb_precharge_in_record :=
        (start => false, stop => false, period_start => false, primary_voltage => 0, secondary_voltage => 0, settings => (deadtime_start => 0, deadtime_final => 0, ramp_step => 0, ramp_periods => 0, margin => 0, timeout_periods => 0));

    type dhb_precharge_out_record is record
        deadtime   : dhb_count;   -- the primary's dead time now
        leg_enable : std_logic_vector(0 to 1);
        state      : dhb_precharge_state;
    end record;

end package dhb_precharge_pkg;
