library ieee;
    use ieee.std_logic_1164.all;

    use work.dhb_modulator_pkg.all;

-- bridge_carrier's ports: the carrier of a two leg bridge, the DHB's and the output bridge's.
package bridge_carrier_pkg is

    type bridge_carrier_in_record is record
        -- false: the counter held at 0, the bridge state "00", and the modulator asked every clock, so a rising
        -- enable starts a period with switch times already computed
        enable       : boolean;
        -- from the modulator: taken at the start of a period
        switch_times : dhb_switch_times;
    end record;

    constant bridge_carrier_in_init : bridge_carrier_in_record := (enable => false, switch_times => dhb_switch_times_init);

    type bridge_carrier_out_record is record
        modulation_requested : boolean;            -- strobe g_request_clocks before a period ends
        period_start         : boolean;            -- strobe the clock a period starts (count 0)
        sample               : boolean;            -- strobe at each period's start and middle
        bridge_state         : dhb_bridge_state;   -- '1' a leg's high side, to dhb_deadtime
        counter              : dhb_count;          -- the carrier count
    end record;

    constant bridge_carrier_out_init : bridge_carrier_out_record :=
        (modulation_requested => false, period_start => false, sample => false, bridge_state => "00", counter => 0);

end package bridge_carrier_pkg;
