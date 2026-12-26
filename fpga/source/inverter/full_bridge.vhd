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
--   out  adc_request  - g_adc_request_counts after each of leg 1's edges (leg 1 high from leg1_on
--                       to leg1_off, leg 2 high from there across the period's end to leg1_on):
--                       twice a period, the one after leg1_off in the next period when it falls past
--                       this one's end. A measurement after one edge alone has an error flipping
--                       with the edge (the edges' common mode tails and the ripple's slope have
--                       opposite signs: 8 V on the bench's output voltage, issues.md 21); the mean
--                       of the two has a constant one. The request after the edge that starts the
--                       shorter part is left out when that part is shorter than g_min_part_counts
--                       (its measurement would see the next edge, and the board ADC takes a request
--                       only some 4 us after the last): at large duties one edge's again.
--   out  adc_after_rising - with adc_request: the request follows leg 1's rising edge (leg1_on), else its
--                       falling edge (leg1_off): each edge's measurement error its own (ad_subsystem's offsets)
--   out  mid_request  - each period's start and middle, bridge_in.mid_delay on: the middles of
--                       leg 2's part (across the period's start) and of leg 1's; the inductor
--                       current there is the period's average, and a filtered current taken the
--                       filter's delay later sees it. Like adc_request, each has an error flipping
--                       with the part: the currents' users average them (sdm_adc).
--   out  mid_is_middle - with mid_request: the period's middle one (else its start's)
--   out  mid_start_weight - the start's sample's weight in their average, eighths (full_bridge_pkg's
--                       get_mid_weight from this period's parts): half, less as leg 2's part gets narrow, more as
--                       leg 1's does. Held from the period's start on
entity full_bridge is
    generic(
        g_adc_request_counts : natural := 625;  -- 5 us at 125 MHz
        g_min_part_counts    : natural := 1250  -- 10 us at 125 MHz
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
    -- the requests' counts in this period (none: past its end); the one after leg1_off carried into the next
    signal on_request_at    : natural := 0;
    signal off_request_at   : natural := 0;
    signal carried_at       : natural := 0;
    signal carry_next       : natural := 0;
    signal requesting       : boolean := false;
    signal after_rising     : boolean := false;
    signal start_mid_at     : natural := 0;
    signal middle_mid_at    : natural := 0;
    signal mid_requesting   : boolean := false;
    signal mid_middle       : boolean := false;
    signal start_weight     : mid_weight := mid_weight_half;
    signal parts            : fb_switch_times := fb_switch_times_init;
    constant none           : natural := natural'high;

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
    bridge_out.mid_is_middle        <= mid_middle;
    bridge_out.mid_start_weight     <= start_weight;
    bridge_out.adc_after_rising     <= after_rising;

    -- the request's count in each period, from the times the carrier took at its start (the modulator's next
    -- ones come only near its end)
    adc_request : process(clock)
        variable high_part, low_part, on_at, off_at : natural;
        variable use_on, use_off : boolean;
    begin
        if rising_edge(clock) then
            requesting     <= false;
            mid_requesting <= false;
            if not bridge_in.enable then
                carry_next <= none;
                carried_at <= none;
            elsif carrier_out.period_start then
                high_part := switch_times.leg1_off - switch_times.leg1_on;
                low_part  := switch_times.period - high_part;
                -- after each edge, the shorter part's left out when too short
                use_on  := high_part >= low_part or high_part >= g_min_part_counts;
                use_off := low_part > high_part or low_part >= g_min_part_counts;
                on_at   := switch_times.leg1_on + g_adc_request_counts;
                off_at  := switch_times.leg1_off + g_adc_request_counts;
                on_request_at  <= none;
                off_request_at <= none;
                if use_on and on_at < switch_times.period then
                    on_request_at <= on_at;
                end if;
                -- the last period's carried request, and this one's into the next
                carried_at <= carry_next;
                carry_next <= none;
                if use_off then
                    if off_at < switch_times.period then
                        off_request_at <= off_at;
                    else
                        carry_next <= off_at - switch_times.period;
                    end if;
                end if;
                parts         <= switch_times;
                start_mid_at  <= bridge_in.mid_delay;
                middle_mid_at <= switch_times.period / 2 + bridge_in.mid_delay;
            else
                -- registered: on at the counts
                requesting <= carrier_out.counter + 1 = on_request_at or carrier_out.counter + 1 = off_request_at
                              or carrier_out.counter + 1 = carried_at;
                after_rising <= carrier_out.counter + 1 = on_request_at;
                mid_requesting <= carrier_out.counter + 1 = start_mid_at or carrier_out.counter + 1 = middle_mid_at;
                mid_middle     <= carrier_out.counter + 1 = middle_mid_at;
            end if;
            -- a clock after the period's start, long before its middle's sample
            start_weight <= get_mid_weight(parts.leg1_off - parts.leg1_on, parts.period - (parts.leg1_off - parts.leg1_on));
        end if;
    end process;
    bridge_out.sample               <= carrier_out.sample;
    state                <= carrier_out.bridge_state;

    deadtime_in <= (enable => bridge_in.enable, leg_enable => "11", bridge_state => state, deadtime => deadtimes);
    u_deadtime : entity work.dhb_deadtime
    port map(clock, deadtime_in, deadtime_out);
    gates <= deadtime_out.gates;

end architecture rtl;
