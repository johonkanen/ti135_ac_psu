library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- The pins' input registers, which run on the tuned PLL output, brought to the host's clock: pins_in for
-- emmc_sampler.
--
-- The tuned clock is the host's own, shifted by the PLL: the two have a fixed place to each other, which the
-- software moves. So the registers' values are not synchronised as from a clock unknown: they are taken on the
-- host clock's rising edge, or with capture_falling on its falling edge and from there on the rising one, and
-- the software chooses the edge that is far from where the registers change (by the timing report's delays,
-- for each phase it uses). The second way is a clock longer: the receive latency counts it.
--
-- rx_falling takes the registers' falling edge values instead of the rising edge ones: the sampling point half a
-- period on, which the PLL's phase steps alone do not reach where they are fine.
entity emmc_rx_sync is
    port(
        clock           : in std_logic;
        rx_pins         : in emmc_rx_pins_record;    -- in the receive clocks' domains
        rx_falling      : in boolean;
        capture_falling : in boolean;
        pins_in         : out emmc_pins_in_record
    );
end entity emmc_rx_sync;

architecture rtl of emmc_rx_sync is

    signal chosen, on_falling, on_rising, late : std_logic_vector(16 downto 0) := (others => '1');   -- CMD, DAT, DAT's other edge

begin

    chosen <= rx_pins.cmd_lo & rx_pins.dat_lo & rx_pins.dat_hi when rx_falling else
              rx_pins.cmd_hi & rx_pins.dat_hi & rx_pins.dat_lo;

    process(clock)
    begin
        if falling_edge(clock) then
            on_falling <= chosen;
        end if;
    end process;

    process(clock)
    begin
        if rising_edge(clock) then
            on_rising <= chosen;
            late      <= on_falling;
        end if;
    end process;

    pins_in <= (cmd => late(16), dat => late(15 downto 8), dat_other => late(7 downto 0)) when capture_falling else
               (cmd => on_rising(16), dat => on_rising(15 downto 8), dat_other => on_rising(7 downto 0));

end architecture rtl;
