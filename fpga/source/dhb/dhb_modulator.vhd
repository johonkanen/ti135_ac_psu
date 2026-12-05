library ieee;
    use ieee.std_logic_1164.all;

    use work.dhb_modulator_pkg.all;

-- The DHB modulator: on each request (the carrier's, shortly before a period ends) the switch
-- times of the next period from the switching period and the phase shift, the phase clamped to
-- +-max_phase. The computation is dhb_modulator_pkg's get_switch_times, which an ODE
-- simulation calls directly.
--
--   in   modulation_requested - strobe: compute the next period's switch times
--   in   period               - carrier period in clock counts
--   in   phase                - signed phase shift in clock counts, > 0 primary leads
--   in   max_phase            - |phase| limit in clock counts
--   out  modulation_ready     - pulses the clock switch_times is new
--   out  switch_times         - for the carrier
entity dhb_modulator is
    port(
        clock                : in std_logic;
        -- dhb_modulator_pkg's records
        modulator_in : in dhb_modulator_in_record := dhb_modulator_in_init;
        modulator_out : out dhb_modulator_out_record
    );
end entity dhb_modulator;

architecture rtl of dhb_modulator is

begin

    process(clock)
    begin
        if rising_edge(clock) then
            modulator_out.modulation_ready <= false;
            if modulator_in.modulation_requested then
                modulator_out.switch_times     <= get_switch_times(modulator_in.period, limit_phase(modulator_in.phase, modulator_in.period, modulator_in.max_phase));
                modulator_out.modulation_ready <= true;
            end if;
        end if;
    end process;

end architecture rtl;
