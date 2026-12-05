library ieee;
    use ieee.std_logic_1164.all;

    use work.dhb_modulator_pkg.all;
    use work.bridge_carrier_pkg.all;
    use work.dhb_bridge_pkg.all;
    use work.dhb_deadtime_pkg.all;
    use work.dhb_precharge_pkg.all;

-- The dual active half bridge as a DC link isolator: the modulator, carrier, dead time and
-- precharge joined, and the sequence
--
--   off         - all four gates off
--   precharging - only the primary switches, its pulses widening until the secondary DC link
--                 is at the primary's voltage (dhb_precharge)
--   running     - from the period start after the precharge: both legs at 50 %, the secondary
--                 phase shifted by phase, both with run_deadtime (100 ns)
--   failed      - the precharge did not get there; the gates off until stop or a new start
--
-- stop turns everything off at once, from any state. start begins a precharge from off or
-- failed. The ports are dhb_bridge_pkg's records; clock stays a port of its own.
--
--   in   dhb_in.start, dhb_in.stop - strobes
--   in   dhb_in.phase              - signed phase shift in clock counts when running, > 0 the
--                                    primary leads
--   in   dhb_in.primary_voltage, dhb_in.secondary_voltage - the DC links, any unit the same
--                                    for both
--   in   dhb_in.settings           - see dhb_bridge_settings
--   out  dhb_out.primary_gates     - the primary leg's high and low side gates
--   out  dhb_out.secondary_gates   - the secondary leg's
--   out  dhb_out.state
--   out  dhb_out.period_start      - strobe at each carrier period start, e.g. to sample the
--                                    control
--   out  dhb_out.charged           - the precharge got there; running from the next period
--                                    start
entity dhb_bridge is
    port(
        clock   : in std_logic;
        dhb_in  : in dhb_input_record;
        dhb_out : out dhb_output_record := dhb_output_init
    );
end entity dhb_bridge;

architecture rtl of dhb_bridge is

    alias start             is dhb_in.start;
    alias stop              is dhb_in.stop;
    alias phase             is dhb_in.phase;
    alias primary_voltage   is dhb_in.primary_voltage;
    alias secondary_voltage is dhb_in.secondary_voltage;
    alias settings          is dhb_in.settings;

    signal mode                 : dhb_mode := off;
    signal enable               : boolean;
    signal modulation_requested : boolean;
    signal modulation_ready     : boolean;
    signal switch_times         : dhb_switch_times;
    signal carrier_period_start : boolean;
    signal bridge_state         : dhb_bridge_state;
    signal counter              : dhb_count;
    signal phase_now            : dhb_phase;
    signal deadtime             : dhb_count_array;
    signal leg_enable           : std_logic_vector(0 to 1);
    signal gates                : dhb_gates;

    signal precharge_settings   : dhb_precharge_settings;
    signal precharge_start      : boolean;
    signal precharge_stop       : boolean;
    signal precharge_deadtime   : dhb_count;
    signal precharge_leg_enable : std_logic_vector(0 to 1);
    signal precharge_state      : dhb_precharge_state;

    signal carrier_in  : bridge_carrier_in_record := bridge_carrier_in_init;
    signal carrier_out : bridge_carrier_out_record;

    -- dhb_modulator's ports (u_modulator)
    signal modulator_in  : dhb_modulator_in_record := dhb_modulator_in_init;
    signal modulator_out : dhb_modulator_out_record;

    -- dhb_deadtime's ports (u_deadtime)
    signal deadtime_in  : dhb_deadtime_in_record := dhb_deadtime_in_init;
    signal deadtime_out : dhb_deadtime_out_record;

    -- dhb_precharge's ports (u_precharge)
    signal precharge_in  : dhb_precharge_in_record := dhb_precharge_in_init;
    signal precharge_out : dhb_precharge_out_record;

begin

    dhb_out.state        <= mode;
    dhb_out.period_start <= carrier_period_start;
    dhb_out.charged      <= precharge_state = charged;
    enable       <= mode = precharging or mode = running;

    -- the primary alone at phase 0 while precharging (the secondary is off then anyway)
    phase_now  <= phase when mode = running else 0;
    deadtime   <= (settings.run_deadtime, settings.run_deadtime) when mode = running else
                  (precharge_deadtime, settings.run_deadtime);
    leg_enable <= "11" when mode = running else
                  precharge_leg_enable when mode = precharging else "00";

    -- the precharge ramps down to the dead time of running
    precharge_settings <= (settings.precharge.deadtime_start, settings.run_deadtime,
                           settings.precharge.ramp_step, settings.precharge.ramp_periods,
                           settings.precharge.margin, settings.precharge.timeout_periods);
    precharge_start <= start and (mode = off or mode = failed);
    precharge_stop  <= stop or mode = running;   -- running, the precharge idles

    sequencer : process(clock)
    begin
        if rising_edge(clock) then
            if stop then
                mode <= off;
            else
                case mode is
                    when off | failed =>
                        if start then
                            mode <= precharging;
                        end if;
                    when precharging =>
                        if precharge_state = failed then
                            mode <= failed;
                        elsif precharge_state = charged and carrier_period_start then
                            mode <= running;
                        end if;
                    when running =>
                        null;
                end case;
            end if;
        end if;
    end process;

    modulator_in <= (modulation_requested => modulation_requested, period => settings.period, phase => phase_now, max_phase => settings.max_phase);
    u_modulator : entity work.dhb_modulator
    port map(clock, modulator_in, modulator_out);
    modulation_ready <= modulator_out.modulation_ready;
    switch_times <= modulator_out.switch_times;

    carrier_in <= (enable => enable, switch_times => switch_times);
    u_carrier : entity work.bridge_carrier
    generic map(g_request_clocks => 3, g_minimum_period => 4)
    port map(clock, carrier_in, carrier_out);
    modulation_requested <= carrier_out.modulation_requested;
    carrier_period_start <= carrier_out.period_start;
    bridge_state         <= carrier_out.bridge_state;
    counter              <= carrier_out.counter;

    deadtime_in <= (enable => enable, leg_enable => leg_enable, bridge_state => bridge_state, deadtime => deadtime);
    u_deadtime : entity work.dhb_deadtime
    port map(clock, deadtime_in, deadtime_out);
    gates <= deadtime_out.gates;

    dhb_out.primary_gates   <= gates(primary);
    dhb_out.secondary_gates <= gates(secondary);

    precharge_in <= (start => precharge_start, stop => precharge_stop, period_start => carrier_period_start, primary_voltage => primary_voltage, secondary_voltage => secondary_voltage, settings => precharge_settings);
    u_precharge : entity work.dhb_precharge
    port map(clock, precharge_in, precharge_out);
    precharge_deadtime <= precharge_out.deadtime;
    precharge_leg_enable <= precharge_out.leg_enable;
    precharge_state <= precharge_out.state;

end architecture rtl;
