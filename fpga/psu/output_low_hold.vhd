library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.dhb_modulator_pkg.all;

-- The output bridge's gates on their way to the pins, a clock late, with both low side switches held on while hold is
-- high: the output filter's two ends on the secondary link's negative side, 0 V over the filter, and the terminal
-- ACOUT2 there too instead of floating (the supply sequencer's, while the output relay closes).
--
-- Whatever hold does: the switches are held on only once every gate of the bridge has been low for
-- g_dead_clocks, off at once with a gate of the bridge high or with trip, and the bridge's gates are kept low until
-- g_dead_clocks after them. Nothing here looks at the filter's voltage: with the low sides on it is shorted through
-- the inductor (some 7 ohm of sqrt(L / C): 5 V in it makes 0.7 A, 100 V would make 13 A), so hold only with the filter
-- near 0 V (relay_guard's filter_quiet).
entity output_low_hold is
    generic(
        g_dead_clocks : natural := 25     -- 200 ns, twice the bridge's dead time
    );
    port(
        clock    : in std_logic;
        leg1_in  : in dhb_leg_gates;
        leg2_in  : in dhb_leg_gates;
        hold     : in boolean;
        trip     : in boolean;
        leg1_out : out dhb_leg_gates;
        leg2_out : out dhb_leg_gates;
        held     : out boolean
    );
end entity output_low_hold;

architecture rtl of output_low_hold is
    signal leg1, leg2  : dhb_leg_gates := dhb_leg_gates_off;
    signal holding     : boolean := false;
    signal bridge_low  : natural range 0 to g_dead_clocks := 0;   -- clocks with every gate of the bridge low
    signal since_hold  : natural range 0 to g_dead_clocks := g_dead_clocks;   -- clocks since the switches were held on
begin

    leg1_out <= leg1;
    leg2_out <= leg2;
    held     <= holding;

    process(clock)
        variable bridge_on, hold_now : boolean;
    begin
        if rising_edge(clock) then
            bridge_on := (leg1_in.high or leg1_in.low or leg2_in.high or leg2_in.low) = '1';
            if bridge_on then
                bridge_low <= 0;
            elsif bridge_low < g_dead_clocks then
                bridge_low <= bridge_low + 1;
            end if;

            hold_now := hold and not trip and not bridge_on and bridge_low = g_dead_clocks;
            holding  <= hold_now;
            if hold_now then
                since_hold <= 0;
            elsif since_hold < g_dead_clocks then
                since_hold <= since_hold + 1;
            end if;

            if hold_now then
                leg1 <= (high => '0', low => '1');
                leg2 <= (high => '0', low => '1');
            elsif since_hold < g_dead_clocks or trip then
                leg1 <= dhb_leg_gates_off;
                leg2 <= dhb_leg_gates_off;
            else
                leg1 <= leg1_in;
                leg2 <= leg2_in;
            end if;
        end if;
    end process;

end architecture rtl;
