library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- The phases of the PLL's two shifted outputs set by its dynamic phase shift: output 2, the input registers'
-- clock (rx_phase), and output 3, the clock pin's (clock_shift), each in the PLL's steps of half a period of its
-- post-divided clock. load sets both, one after the other.
--
-- The PLL's ports (from memory of Efinix's Titanium interfaces guide, which is not at hand: to be checked): the
-- steps on shift, the outputs they go to on shift_sel (a bit an output), taken while shift_ena is high. Here
-- the steps and the selection stand g_setup_clocks before shift_ena, which is high for g_enable_clocks, and
-- g_hold_clocks after it.
entity emmc_pll_shift is
    generic(
        g_setup_clocks  : positive := 4;
        g_enable_clocks : positive := 8;
        g_hold_clocks   : positive := 16
    );
    port(
        clock       : in std_logic;
        load        : in boolean;                          -- a clock's pulse
        rx_phase    : in std_logic_vector(2 downto 0);
        clock_shift : in std_logic_vector(2 downto 0);
        is_busy     : out boolean;
        pll         : out emmc_pll_shift_record
    );
end entity emmc_pll_shift;

architecture rtl of emmc_pll_shift is

    type states is (idle, setup, enable, hold);
    signal state  : states := idle;
    signal second : boolean := false;                      -- output 3's turn
    signal again  : boolean := false;                      -- a load came while the last was under way
    signal count  : natural range 0 to g_setup_clocks + g_enable_clocks + g_hold_clocks := 0;
    signal pll_r  : emmc_pll_shift_record := (shift => "000", shift_sel => "00000", shift_ena => '0');

begin

    pll     <= pll_r;
    is_busy <= state /= idle or again;

    process(clock)
        procedure begin_output(is_second : boolean) is
        begin
            second <= is_second;
            if is_second then
                pll_r.shift     <= clock_shift;
                pll_r.shift_sel <= "01000";
            else
                pll_r.shift     <= rx_phase;
                pll_r.shift_sel <= "00100";
            end if;
            count <= 0;
            state <= setup;
        end procedure;
    begin
        if rising_edge(clock) then
            if load then
                again <= true;
            end if;

            CASE state is
                WHEN idle =>
                    if again or load then
                        again <= false;
                        begin_output(false);
                    end if;

                WHEN setup =>
                    if count < g_setup_clocks - 1 then
                        count <= count + 1;
                    else
                        pll_r.shift_ena <= '1';
                        count <= 0;
                        state <= enable;
                    end if;

                WHEN enable =>
                    if count < g_enable_clocks - 1 then
                        count <= count + 1;
                    else
                        pll_r.shift_ena <= '0';
                        count <= 0;
                        state <= hold;
                    end if;

                WHEN hold =>
                    if count < g_hold_clocks - 1 then
                        count <= count + 1;
                    elsif not second then
                        begin_output(true);
                    else
                        pll_r.shift_sel <= "00000";
                        state <= idle;
                    end if;
            end CASE;
        end if;
    end process;

end architecture rtl;
