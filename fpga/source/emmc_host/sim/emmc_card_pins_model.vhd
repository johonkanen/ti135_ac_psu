library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- The card's pins and its eMMC PLL as emmc_host_soc has them (Efinix's names), for the host's testbench:
--   outputs  CMD's and DAT's DDIO registers on the host's clock: what the host holds in a clock is on the pin in
--            the next, _HI in its first half and _LO in its second; the output enables registers beside them
--   clock    the same on the PLL's output 3, later by its phase: steps of g_phase_step set by pll_SHIFT with
--            pll_SHIFT_SEL's bit 3 while pll_SHIFT_ENA is high
--   inputs   one DDIO register pair a pin, the strobe's too, resynchronised (_HI and _LO change on their
--            clock's rising edge, _LO to what its falling edge before took). The lines' clock is the receive
--            clock, the PLL's output 2: the host's clock later by its phase (pll_SHIFT_SEL's bit 2). The
--            strobe's is the probe, output 4 (bit 4).
-- CMD and DAT have the card's pull-ups, the strobe its pull-down.
entity emmc_card_pins_model is
    generic(
        g_phase_step   : time := 208.333 ps       -- 15 degrees of 5 ns
    );
    port(
        clock           : in std_logic;
        emmc_clk_HI     : in std_logic;
        emmc_clk_LO     : in std_logic;
        emmc_cmd_OUT_HI : in std_logic;
        emmc_cmd_OUT_LO : in std_logic;
        emmc_cmd_OE     : in std_logic;
        emmc_cmd_IN_HI  : out std_logic;
        emmc_cmd_IN_LO  : out std_logic;
        emmc_dat_OUT_HI : in std_logic_vector(7 downto 0);
        emmc_dat_OUT_LO : in std_logic_vector(7 downto 0);
        emmc_dat_OE     : in std_logic_vector(7 downto 0);
        emmc_dat_IN_HI  : out std_logic_vector(7 downto 0);
        emmc_dat_IN_LO  : out std_logic_vector(7 downto 0);
        emmc_ds_IN_HI   : out std_logic;
        emmc_ds_IN_LO   : out std_logic;
        rx_clock        : out std_logic;
        probe_clock     : out std_logic;
        pll_SHIFT       : in std_logic_vector(2 downto 0);
        pll_SHIFT_SEL   : in std_logic_vector(4 downto 0);
        pll_SHIFT_ENA   : in std_logic;

        emmc_clk        : out std_logic;
        emmc_cmd        : inout std_logic;
        emmc_dat        : inout std_logic_vector(7 downto 0);
        emmc_ds         : inout std_logic
    );
end entity emmc_card_pins_model;

architecture behavioural of emmc_card_pins_model is

    signal rx_phase, clock_shift, probe_phase : time := 0 ns;
    signal probe_i : std_logic := '0';
    signal clock_i : std_logic := '0';
    signal ds_fall : std_logic := '0';

    signal clk_lo_r, clk_pin : std_logic := '0';
    signal cmd_lo_r, cmd_out : std_logic := '1';
    signal cmd_oe_r : std_logic := '0';
    signal dat_lo_r, dat_out : std_logic_vector(7 downto 0) := (others => '1');
    signal dat_oe_r : std_logic_vector(7 downto 0) := (others => '0');

    signal cmd_fall : std_logic := '1';
    signal dat_fall : std_logic_vector(7 downto 0) := (others => '1');

begin

    -- the PLL's dynamic phase shift
    process(clock)
    begin
        if rising_edge(clock) and pll_SHIFT_ENA = '1' then
            if pll_SHIFT_SEL(2) = '1' then
                rx_phase <= to_integer(unsigned(pll_SHIFT)) * g_phase_step;
            end if;
            if pll_SHIFT_SEL(3) = '1' then
                clock_shift <= to_integer(unsigned(pll_SHIFT)) * g_phase_step;
            end if;
            if pll_SHIFT_SEL(4) = '1' then
                probe_phase <= to_integer(unsigned(pll_SHIFT)) * g_phase_step;
            end if;
        end if;
    end process;

    outputs : process(clock)
    begin
        if rising_edge(clock) then
            clk_pin  <= emmc_clk_HI;
            clk_lo_r <= emmc_clk_LO;
            cmd_out  <= emmc_cmd_OUT_HI;
            cmd_lo_r <= emmc_cmd_OUT_LO;
            cmd_oe_r <= emmc_cmd_OE;
            dat_out  <= emmc_dat_OUT_HI;
            dat_lo_r <= emmc_dat_OUT_LO;
            dat_oe_r <= emmc_dat_OE;
        elsif falling_edge(clock) then
            clk_pin <= clk_lo_r;
            cmd_out <= cmd_lo_r;
            dat_out <= dat_lo_r;
        end if;
    end process;

    emmc_clk <= transport clk_pin after clock_shift;
    emmc_cmd <= cmd_out when cmd_oe_r = '1' else 'Z';
    emmc_cmd <= 'H';
    lines : for i in 0 to 7 generate
        emmc_dat(i) <= dat_out(i) when dat_oe_r(i) = '1' else 'Z';
        emmc_dat(i) <= 'H';
    end generate;
    emmc_ds <= 'L';

    -- the receive clock: the PLL's output 2
    clock_i <= transport clock after rx_phase;

    rx_clock <= clock_i;

    -- the strobe's registers on the probe: the PLL's output 4
    probe_i     <= transport clock after probe_phase;
    probe_clock <= probe_i;

    process(probe_i)
    begin
        if rising_edge(probe_i) then
            emmc_ds_IN_HI <= to_x01(emmc_ds);
            emmc_ds_IN_LO <= ds_fall;
        elsif falling_edge(probe_i) then
            ds_fall <= to_x01(emmc_ds);
        end if;
    end process;

    process(clock_i)
    begin
        if rising_edge(clock_i) then
            emmc_cmd_IN_HI <= to_x01(emmc_cmd);
            emmc_cmd_IN_LO <= cmd_fall;
            emmc_dat_IN_HI <= to_x01(emmc_dat);
            emmc_dat_IN_LO <= dat_fall;
        elsif falling_edge(clock_i) then
            cmd_fall <= to_x01(emmc_cmd);
            dat_fall <= to_x01(emmc_dat);
        end if;
    end process;

end architecture behavioural;
