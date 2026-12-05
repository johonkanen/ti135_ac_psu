library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.bridge_carrier_pkg.all;
    use work.full_bridge_modulator_pkg.all;
    use work.dhb_deadtime_pkg.all;
    use work.full_bridge_pkg.all;

-- The output bridge, complementary (bipolar) modulation of a full bridge: the modulator
-- (full_bridge_modulator: the switch times from the duty), the carrier (bridge_carrier:
-- the times onto the count) and the dead time (dhb_deadtime) joined, as the DHB's
-- (dhb_bridge). Leg 1's high side on for duty of each period, leg 2 the complement: the
-- bridge's output averages (2 * duty - 1) * Vdc, 0.5 gives 0, 1.0 +Vdc, 0.0 -Vdc. A duty is
-- taken g_request_clocks (8) before a period starts and holds the whole period.
--
--   in   enable    - false: the carrier held at 0, all four gates off
--   in   period    - carrier period in clock counts (at least 16)
--   in   duty      - 0 .. 1 of leg 1's high side (kept within)
--   in   deadtime  - clock counts, both legs
--   out  leg1, leg2  the gates
--   out  period_start - each period's start; sample - its start and middle
entity full_bridge is
    port(
        clock        : in std_logic;
        -- full_bridge_pkg's records
        bridge_in : in full_bridge_in_record := full_bridge_in_init;
        bridge_out : out full_bridge_out_record
    );
end entity full_bridge;

architecture rtl of full_bridge is

    signal modulation_requested, modulation_ready : boolean;
    signal switch_times : fb_switch_times;
    signal state        : dhb_bridge_state;
    signal carrier_in   : bridge_carrier_in_record := bridge_carrier_in_init;
    signal carrier_out  : bridge_carrier_out_record;
    signal gates        : dhb_gates;
    signal deadtimes    : dhb_count_array;

    -- dhb_deadtime's ports (u_deadtime)
    signal deadtime_in  : dhb_deadtime_in_record := dhb_deadtime_in_init;
    signal deadtime_out : dhb_deadtime_out_record;

    -- full_bridge_modulator's ports (u_modulator)
    signal modulator_in  : full_bridge_modulator_in_record := full_bridge_modulator_in_init;
    signal modulator_out : full_bridge_modulator_out_record;

    -- the ports' records by the names used here
    signal enable : boolean;
    signal period : dhb_count;
    signal duty : fixed_number;
    signal deadtime : dhb_count;
    signal leg1 : dhb_leg_gates;
    signal leg2 : dhb_leg_gates;
    signal period_start : boolean;
    signal sample : boolean;

begin

    enable <= bridge_in.enable;
    period <= bridge_in.period;
    duty <= bridge_in.duty;
    deadtime <= bridge_in.deadtime;
    bridge_out <= (leg1 => leg1, leg2 => leg2, period_start => period_start, sample => sample);

    leg1      <= gates(0);
    leg2      <= gates(1);
    deadtimes <= (deadtime, deadtime);

    modulator_in <= (modulation_requested => modulation_requested, period => period, duty => duty);
    u_modulator : entity work.full_bridge_modulator
    port map(clock, modulator_in, modulator_out);
    modulation_ready <= modulator_out.modulation_ready;
    switch_times <= modulator_out.switch_times;

    -- the shared carrier, the output bridge's times as two legs' (to_carrier_times); its modulator computes with a
    -- fixed_dsp: asked 8 clocks before a period ends
    carrier_in <= (enable => enable, switch_times => to_carrier_times(switch_times));
    u_carrier : entity work.bridge_carrier
    generic map(g_request_clocks => 8, g_minimum_period => 16)
    port map(clock, carrier_in, carrier_out);
    modulation_requested <= carrier_out.modulation_requested;
    period_start         <= carrier_out.period_start;
    sample               <= carrier_out.sample;
    state                <= carrier_out.bridge_state;

    deadtime_in <= (enable => enable, leg_enable => "11", bridge_state => state, deadtime => deadtimes);
    u_deadtime : entity work.dhb_deadtime
    port map(clock, deadtime_in, deadtime_out);
    gates <= deadtime_out.gates;

end architecture rtl;
