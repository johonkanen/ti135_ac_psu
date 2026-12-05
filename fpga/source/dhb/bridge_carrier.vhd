library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.dhb_modulator_pkg.all;
    use work.bridge_carrier_pkg.all;

-- The carrier of a two leg bridge (the DHB's, the output bridge's): a counter of 0 .. period-1 that maps the switch
-- times onto it, the bridge state being dhb_modulator_pkg's get_bridge_state of the count (each leg high from its
-- on count up to its off count). New switch times (and with them a new period) are taken only at the start of a
-- period, so a change never cuts a pulse short; the next ones are requested g_request_clocks before the period
-- ends, in time for the modulator (3 for a registered one, more for one that computes with a fixed_dsp).
--
-- Enabled before the modulator has given the times of a period (shorter than g_minimum_period), it waits for
-- them as when off: the counter at 0, the bridge state "00", the modulator asked every clock.
--
-- A phase step of d counts of the DHB moves one secondary edge by d, so one secondary half cycle is d longer or
-- shorter than the others: the transformer sees a volt-second imbalance of d counts once. Change the phase in
-- small steps (a rate limited control loop) to keep it small.
--
-- The ports are bridge_carrier_pkg's records.
entity bridge_carrier is
    generic(
        g_request_clocks : positive := 3;
        g_minimum_period : positive := 4
    );
    port(
        clock       : in std_logic;
        carrier_in  : in bridge_carrier_in_record;
        carrier_out : out bridge_carrier_out_record := bridge_carrier_out_init
    );
end entity bridge_carrier;

architecture rtl of bridge_carrier is

    signal count   : dhb_count := 0;
    signal times   : dhb_switch_times := dhb_switch_times_init;
    signal running : boolean := false;

begin

    carrier_out.counter <= count;

    process(clock)
        variable next_count : dhb_count;
        variable next_times : dhb_switch_times;
    begin
        if rising_edge(clock) then
            carrier_out.modulation_requested <= false;
            carrier_out.period_start         <= false;
            carrier_out.sample               <= false;

            if not carrier_in.enable or (not running and carrier_in.switch_times.period < g_minimum_period) then
                -- off, or enabled before the modulator has given times of a period: wait
                carrier_out.modulation_requested <= true;
                running                  <= false;
                count                    <= 0;
                carrier_out.bridge_state <= "00";
            else
                -- the count and the times of this clock's state
                if not running or count >= times.period - 1 then
                    next_count := 0;
                    next_times := carrier_in.switch_times;
                    times      <= carrier_in.switch_times;
                    carrier_out.period_start <= true;
                    carrier_out.sample       <= true;
                else
                    next_count := count + 1;
                    next_times := times;
                    if next_count = next_times.period / 2 then
                        carrier_out.sample <= true;
                    end if;
                end if;
                running                  <= true;
                count                    <= next_count;
                carrier_out.bridge_state <= get_bridge_state(next_count, next_times);
                -- the next times g_request_clocks before the end; every clock while the ones held are not a
                -- period yet
                if next_count = next_times.period - g_request_clocks or next_times.period < g_minimum_period then
                    carrier_out.modulation_requested <= true;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
