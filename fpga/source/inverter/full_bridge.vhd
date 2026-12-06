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
-- (dhb_bridge). Leg 1's high side on for duty of each period centered on its middle, leg 2 the
-- complement centered on its start (full_bridge_modulator_pkg): the bridge's output averages
-- (2 * duty - 1) * Vdc, 0.5 gives 0, 1.0 +Vdc, 0.0 -Vdc. A duty is taken g_request_clocks (8)
-- before a period starts and holds the whole period.
--
--   in   enable    - false: the carrier held at 0, all four gates off
--   in   period    - carrier period in clock counts (at least 16)
--   in   duty      - 0 .. 1 of leg 1's high side (kept within)
--   in   deadtime  - clock counts, both legs
--   out  leg1, leg2  the gates
--   out  period_start - each period's start; sample - its start and middle
--   out  adc_request  - g_adc_request_counts after the edge that starts the longer of the
--                       period's two parts (leg 1 high from leg1_on to leg1_off, leg 2 high from
--                       there across the period's end to leg1_on): leg1_on with a duty of 0.5 or
--                       more, else leg1_off. A measurement taken a set time after it sees no edge
--                       of this bridge for at least a quarter period less that time.
--   out  mid_request  - the middle of that longer part, g_mid_delay_counts on: the period's
--                       middle with a duty of 0.5 or more, else its start (the middle of leg 2's
--                       part across the period's end). The inductor current there is the period's
--                       average (centered, steady), and a filtered current taken the filter's
--                       delay later sees it, a quarter period at least from the edges.
entity full_bridge is
    generic(
        g_adc_request_counts : natural := 625;  -- 5 us at 125 MHz
        g_mid_delay_counts   : natural := 300   -- 2.4 us at 125 MHz
    );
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
    signal request_at   : dhb_count := 0;
    signal requesting   : boolean := false;
    signal mid_at       : dhb_count := 0;
    signal mid_requesting : boolean := false;
    signal at_middle    : boolean := true;

    -- dhb_deadtime's ports (u_deadtime)
    signal deadtime_in  : dhb_deadtime_in_record := dhb_deadtime_in_init;
    signal deadtime_out : dhb_deadtime_out_record;

    -- full_bridge_modulator's ports (u_modulator)
    signal modulator_in  : full_bridge_modulator_in_record := full_bridge_modulator_in_init;
    signal modulator_out : full_bridge_modulator_out_record;

begin

    bridge_out.leg1      <= gates(0);
    bridge_out.leg2      <= gates(1);
    deadtimes <= (bridge_in.deadtime, bridge_in.deadtime);

    modulator_in <= (modulation_requested => modulation_requested, period => bridge_in.period, duty => bridge_in.duty);
    u_modulator : entity work.full_bridge_modulator
    port map(clock, modulator_in, modulator_out);
    modulation_ready <= modulator_out.modulation_ready;
    switch_times <= modulator_out.switch_times;

    -- the shared carrier, the output bridge's times as two legs' (to_carrier_times); its modulator computes with a
    -- fixed_dsp: asked 8 clocks before a period ends
    carrier_in <= (enable => bridge_in.enable, switch_times => to_carrier_times(switch_times));
    u_carrier : entity work.bridge_carrier
    generic map(g_request_clocks => 8, g_minimum_period => 16)
    port map(clock, carrier_in, carrier_out);
    modulation_requested <= carrier_out.modulation_requested;
    bridge_out.period_start         <= carrier_out.period_start;
    bridge_out.adc_request          <= requesting;
    bridge_out.mid_request          <= mid_requesting;
    bridge_out.mid_at_middle        <= at_middle;

    -- the request's count in each period, from the times the carrier took at its start (the modulator's next
    -- ones come only near its end)
    adc_request : process(clock)
        variable at, mid : natural;
    begin
        if rising_edge(clock) then
            requesting     <= false;
            mid_requesting <= false;
            if carrier_out.period_start then
                if switch_times.leg1_off - switch_times.leg1_on >= switch_times.period / 2 then
                    at  := switch_times.leg1_on + g_adc_request_counts;
                    mid := switch_times.period / 2 + g_mid_delay_counts;
                    at_middle <= true;
                else
                    at  := switch_times.leg1_off + g_adc_request_counts;
                    mid := g_mid_delay_counts;
                    at_middle <= false;
                end if;
                if at >= switch_times.period then
                    at := switch_times.period - 1;
                end if;
                if mid >= switch_times.period then
                    mid := switch_times.period - 1;
                end if;
                request_at <= at;
                mid_at     <= mid;
            elsif bridge_in.enable then
                -- registered: on at the counts request_at and mid_at
                requesting     <= carrier_out.counter + 1 = request_at;
                mid_requesting <= carrier_out.counter + 1 = mid_at;
            end if;
        end if;
    end process;
    bridge_out.sample               <= carrier_out.sample;
    state                <= carrier_out.bridge_state;

    deadtime_in <= (enable => bridge_in.enable, leg_enable => "11", bridge_state => state, deadtime => deadtimes);
    u_deadtime : entity work.dhb_deadtime
    port map(clock, deadtime_in, deadtime_out);
    gates <= deadtime_out.gates;

end architecture rtl;
