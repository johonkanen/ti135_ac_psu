library ieee;
    use ieee.std_logic_1164.all;

    use work.dhb_modulator_pkg.all;
    use work.dhb_precharge_pkg.all;

-- Precharge of the DHB's secondary DC link. The DHB is a DC link isolator: the secondary DC
-- link follows the primary's, so the primary DC link voltage is the reference.
--
-- Only the primary leg switches; the secondary's gates stay off and its body diodes rectify
-- the transformer's pulses into the secondary DC link. The primary's dead time starts at
-- deadtime_start, most of a half period, so each switch is on for a few clocks and the
-- transformer sees very short voltage pulses. Every ramp_periods carrier periods the dead time
-- comes down by ramp_step, widening the pulses, until the secondary voltage is within margin of
-- the primary's: charged, the dead time held where it got. A dead time down at deadtime_final
-- without the voltage there for timeout_periods periods is a failure: the primary stops too.
--
-- The voltages are in any unit, the same for both (the caller scales the two measurements).
--
--   in   start            - strobe: from idle, a precharge from deadtime_start
--   in   stop             - strobe: back to idle, the bridge off
--   in   period_start     - the carrier's strobe, the ramp's time base
--   in   primary_voltage, secondary_voltage
--   in   settings         - see dhb_precharge_settings
--   out  deadtime         - the primary leg's, to dhb_deadtime
--   out  leg_enable       - "10" while charging and charged, "00" otherwise
--   out  state
entity dhb_precharge is
    port(
        clock             : in std_logic;
        -- dhb_precharge_pkg's records
        precharge_in : in dhb_precharge_in_record := dhb_precharge_in_init;
        precharge_out : out dhb_precharge_out_record
    );
end entity dhb_precharge;

architecture rtl of dhb_precharge is

    signal phase_of_charge : dhb_precharge_state := idle;
    signal dt              : dhb_count := 0;
    signal ramp_count      : dhb_count := 0;     -- periods since the last ramp step
    signal stalled         : natural range 0 to 2**24-1 := 0;   -- periods at deadtime_final

begin

    precharge_out.deadtime   <= dt;
    precharge_out.state      <= phase_of_charge;
    precharge_out.leg_enable <= "10" when phase_of_charge = charging or phase_of_charge = charged else "00";

    process(clock)
    begin
        if rising_edge(clock) then
            if precharge_in.stop then
                phase_of_charge <= idle;
            else
                case phase_of_charge is
                    when idle | failed =>
                        if precharge_in.start then
                            phase_of_charge <= charging;
                            dt              <= precharge_in.settings.deadtime_start;
                            ramp_count      <= 0;
                            stalled         <= 0;
                        end if;

                    when charging =>
                        if precharge_in.period_start then
                            if precharge_in.secondary_voltage >= precharge_in.primary_voltage - precharge_in.settings.margin then
                                phase_of_charge <= charged;
                            elsif dt <= precharge_in.settings.deadtime_final then
                                -- the pulses are at full width and the voltage is not there
                                if stalled >= precharge_in.settings.timeout_periods then
                                    phase_of_charge <= failed;
                                else
                                    stalled <= stalled + 1;
                                end if;
                            elsif ramp_count + 1 >= precharge_in.settings.ramp_periods then
                                ramp_count <= 0;
                                if dt - precharge_in.settings.deadtime_final > precharge_in.settings.ramp_step then
                                    dt <= dt - precharge_in.settings.ramp_step;
                                else
                                    dt <= precharge_in.settings.deadtime_final;
                                end if;
                            else
                                ramp_count <= ramp_count + 1;
                            end if;
                        end if;

                    when charged =>
                        null;   -- held until stop, or the converter's run mode takes over
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
