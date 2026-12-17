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
--   strobed  the same lines in DDIO registers clocked by the card's data strobe g_strobe_delay after the pin
--            (the global clock network's delay and the pins' input delays: about a quarter period), resynchronised:
--            on the strobe's rising edge dat_hi and cmd take the lines and dat_lo what the falling edge before
--            took
-- CMD and DAT have the card's pull-ups, the strobe its pull-down.
entity emmc_pins_model is
    generic(
        g_clock_shift  : time := 1.25 ns;
        g_strobe_delay : time := 1.25 ns
    );
    port(
        clock      : in std_logic;
        rx_phase   : in time := 2 ns;
        clock_pins : in emmc_clock_pins_record;
        cmd_pins   : in emmc_cmd_pins_record;
        dat_pins   : in emmc_dat_pins_record;
        pins_in    : out emmc_pins_in_record;
        strobe_clock : out std_logic;
        strobe_pins  : out emmc_strobe_pins_record;

        emmc_clk   : out std_logic;
        emmc_cmd   : inout std_logic;
        emmc_dat   : inout std_logic_vector(7 downto 0);
        emmc_ds    : inout std_logic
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

    signal ds_clock   : std_logic := '0';
    signal dat_fall   : std_logic_vector(7 downto 0) := (others => '1');
    signal strobe_r   : emmc_strobe_pins_record := emmc_strobe_pins_init;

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
            pins_in <= (cmd => cmd_in_r, dat => dat_in_r);
        end if;
    end process;

    emmc_ds  <= 'L';
    ds_clock <= transport to_x01(emmc_ds) after g_strobe_delay;
    strobe_clock <= ds_clock;
    strobe_pins  <= strobe_r;

    strobed : process(ds_clock)
    begin
        if rising_edge(ds_clock) then
            strobe_r <= (cmd => to_x01(emmc_cmd), dat_hi => to_x01(emmc_dat), dat_lo => dat_fall);
        elsif falling_edge(ds_clock) then
            dat_fall <= to_x01(emmc_dat);
        end if;
    end process;

end architecture behavioural;
