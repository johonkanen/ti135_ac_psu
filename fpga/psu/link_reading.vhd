library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- A DC link's reading for the scaler: link_sync's synchronous conversions while they are used, else the board
-- ADC's free running position. The synchronous ones are used while enabled and the last one came within
-- recent_clocks (link_sync's register: 62500, 500 us): none come while the DHB does not switch (the boost alone in a start, a stop),
-- and on the secondary the output bridge's requests can take their places. The choice is a clock late: a
-- synchronous reading that starts their use is itself not strobed, the next one is.
--
--   in   enabled      - link_sync's enable
--   in   recent_clocks - how long the last synchronous reading is used with none new
--   in   sync_value   - the synchronous conversion's result, sync_new a clock's strobe with a new one
--   in   free_value   - the free running position's, free_new its strobe
--   out  value, ready - to the scaler: the value and its strobe
--   out  sync_used    - the synchronous readings are the ones handed on
entity link_reading is
    port(
        clock      : in std_logic;
        enabled    : in boolean;
        recent_clocks : in natural range 0 to 2**20-1 := 62500;
        sync_value : in signed(31 downto 0);
        sync_new   : in boolean;
        free_value : in signed(31 downto 0);
        free_new   : in boolean;
        value      : out signed(31 downto 0);
        ready      : out std_logic;
        sync_used  : out boolean
    );
end entity link_reading;

architecture rtl of link_reading is
    signal age  : natural range 0 to 2**20-1 := 2**20-1;
    signal used : boolean := false;
begin

    process(clock)
    begin
        if rising_edge(clock) then
            if sync_new then
                age <= 0;
            elsif age < 2**20-1 then
                age <= age + 1;
            end if;
            used <= enabled and age < recent_clocks;
        end if;
    end process;

    sync_used <= used;
    value <= sync_value when used else free_value;
    ready <= '1' when (used and sync_new) or (not used and free_new) else '0';

end architecture rtl;
