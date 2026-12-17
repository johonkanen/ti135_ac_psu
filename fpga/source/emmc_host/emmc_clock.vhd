library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- The card's clock, made by counting this clock: half_period clocks high and as many low, or with half_period 0
-- a period a clock (the pin's DDIO register: high in the first half, low in the second). The clock idles low.
--
-- enable and run are looked at between periods only: a period begun is finished, so the card never sees a
-- short pulse, and the clock can be held (run false) at any period for as long as the host needs: the card
-- waits with its lines as they are.
--
-- The strobes for the parts that send and receive:
--   rise      with the pin registers' first high clock of a period
--   tx_shift  the clock before the pin registers fall (half_period 0: before the period's one clock), so that
--             a line register that takes its next bit on tx_shift changes as the card's clock falls
entity emmc_clock is
    port(
        clock : in std_logic;

        -- emmc_host_pkg's records
        clock_in  : in emmc_clock_in_record := emmc_clock_in_init;
        strobes   : out emmc_clock_strobes_record;
        pins      : out emmc_clock_pins_record
    );
end entity emmc_clock;

architecture rtl of emmc_clock is

    signal level    : std_logic := '0';   -- the divided clock, and the pin's second half
    signal clk_hi   : std_logic := '0';   -- the pin's first half: the divided clock or the undivided one's period
    signal count    : natural range 0 to max_half_period := 0;
    signal in_period : boolean := false;
    signal period   : natural range 0 to max_half_period := 0;   -- half_period as the period under way began with

    signal tx_shift : boolean := false;
    signal rise     : boolean := false;
    signal is_idle  : boolean := true;

begin

    strobes <= (tx_shift => tx_shift, rise => rise, is_idle => is_idle);
    pins    <= (clk_hi => clk_hi, clk_lo => level);

    process(clock)
        variable go : boolean;

        procedure begin_period is
        begin
            in_period <= true;
            period    <= clock_in.half_period;
            level     <= '1';
            clk_hi    <= '1';
            rise      <= true;
            count     <= 1;
            tx_shift  <= clock_in.half_period = 1;
        end procedure;
    begin
        if rising_edge(clock) then
            go := clock_in.enable and clock_in.run;
            tx_shift <= false;
            rise     <= false;
            if not in_period then
                clk_hi <= '0';
            end if;

            if in_period then
                -- a divided period: high for period clocks, low for as many
                if count < period then
                    count    <= count + 1;
                    tx_shift <= level = '1' and count = period - 1;
                elsif level = '1' then
                    level  <= '0';
                    clk_hi <= '0';
                    count  <= 1;
                elsif go and clock_in.half_period /= 0 then
                    begin_period;
                else
                    in_period <= false;
                end if;
            elsif tx_shift and period = 0 then
                -- the undivided clock: the period announced by tx_shift, and the next announced with it
                clk_hi   <= '1';
                rise     <= true;
                tx_shift <= go and clock_in.half_period = 0;
            elsif go then
                if clock_in.half_period = 0 then
                    period   <= 0;
                    tx_shift <= true;
                else
                    begin_period;
                end if;
            end if;

            is_idle <= not in_period and not tx_shift and not go;
        end if;
    end process;

end architecture rtl;
