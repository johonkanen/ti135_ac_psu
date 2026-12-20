library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- The FPGA's pins between the host's parts and the card, as the parts expect them:
--   outputs  DDIO registers on the host's clock: what the parts hold in a clock is on the pin in the next, _hi in
--            its first half and _lo in its second; the output enable a register beside them
--   clock    the same, the pin g_clock_shift later (the PLL output a quarter period behind)
--   inputs   registers on a clock rx_phase after the host's, their values taken into the host's clock on its
--            next edge (rx_phase more than 0 and less than a period: the crossing itself is not modelled)
-- CMD and DAT have the card's pull-ups.
entity emmc_pins_model is
    generic(
        g_clock_shift : time := 1.25 ns
    );
    port(
        clock      : in std_logic;
        rx_phase   : in time := 2 ns;
        clock_pins : in emmc_clock_pins_record;
        cmd_pins   : in emmc_cmd_pins_record;
        dat_pins   : in emmc_dat_pins_record;
        pins_in    : out emmc_pins_in_record;

        emmc_clk   : out std_logic;
        emmc_cmd   : inout std_logic;
        emmc_dat   : inout std_logic_vector(7 downto 0)
    );
end entity emmc_pins_model;

architecture behavioural of emmc_pins_model is

    signal clk_lo_r, clk_pin : std_logic := '0';
    signal cmd_lo_r, cmd_out : std_logic := '1';
    signal cmd_oe_r : std_logic := '0';
    signal dat_lo_r, dat_out : std_logic_vector(7 downto 0) := (others => '1');
    signal dat_oe_r : std_logic_vector(7 downto 0) := (others => '0');

    signal rx_clock : std_logic := '0';
    signal cmd_in_r : std_logic := '1';
    signal dat_in_r : std_logic_vector(7 downto 0) := (others => '1');

begin

    outputs : process(clock)
    begin
        if rising_edge(clock) then
            clk_pin  <= clock_pins.clk_hi;
            clk_lo_r <= clock_pins.clk_lo;
            cmd_out  <= cmd_pins.cmd_hi;
            cmd_lo_r <= cmd_pins.cmd_lo;
            cmd_oe_r <= cmd_pins.cmd_oe;
            dat_out  <= dat_pins.dat_hi;
            dat_lo_r <= dat_pins.dat_lo;
            dat_oe_r <= dat_pins.dat_oe;
        elsif falling_edge(clock) then
            clk_pin <= clk_lo_r;
            cmd_out <= cmd_lo_r;
            dat_out <= dat_lo_r;
        end if;
    end process;

    emmc_clk <= transport clk_pin after g_clock_shift;
    emmc_cmd <= cmd_out when cmd_oe_r = '1' else 'Z';
    emmc_cmd <= 'H';
    lines : for i in 0 to 7 generate
        emmc_dat(i) <= dat_out(i) when dat_oe_r(i) = '1' else 'Z';
        emmc_dat(i) <= 'H';
    end generate;

    rx_clock <= transport clock after rx_phase;

    inputs : process(rx_clock)
    begin
        if rising_edge(rx_clock) then
            cmd_in_r <= to_x01(emmc_cmd);
            dat_in_r <= to_x01(emmc_dat);
        end if;
    end process;

    process(clock)
    begin
        if rising_edge(clock) then
            pins_in <= (cmd => cmd_in_r, dat => dat_in_r, dat_other => (others => '1'));
        end if;
    end process;

end architecture behavioural;
