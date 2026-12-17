library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;
    use work.axi_master_pkg.all;

-- The eMMC host (EMMC_HOST_PLAN.md): an SD host controller's registers on bus_in and bus_out, the data by ADMA2
-- on an AXI4 master port of 128 bit beats, the card behind DDIO pins. All in one clock (200 MHz) but the pins'
-- input registers and the write side of emmc_strobe_in's FIFO, which run on the receive clock.
--
-- The pins, as the parts expect them (emmc_host_pkg): CMD's and DAT's output registers on a clock, the clock
-- pin's on one a quarter period behind it (the PLL's output 3, by clock_shift); the input registers on rx_clock,
-- which is the tuned clock (the PLL's output 2, by rx_phase) or the card's data strobe, by a clock multiplexer
-- that settings.rx_by_strobe turns.
--
-- The multiplexer is turned to the strobe only while something comes by it (emmc_sdhci). What the strobe
-- brings counts from strobe_settle_clocks after the turn (the other clock's last values are out of
-- emmc_strobe_in's FIFO by then, and a short pulse of the turning has passed); what the tuned clock brings
-- counts again clocked_settle_clocks after the turn back.
entity emmc_host is
    generic(
        g_fifo_address_bits : positive := 11
    );
    port(
        clock        : in std_logic;

        -- emmc_host_pkg's records: the software's side
        bus_in       : in emmc_bus_in_record := emmc_bus_in_init;
        bus_out      : out emmc_bus_out_record;
        interrupt    : out std_logic;
        -- the memory (axi_master_pkg's records)
        axi_out      : out axi_master_out_record;
        axi_in       : in axi_master_in_record;
        -- the card
        clock_pins   : out emmc_clock_pins_record;
        cmd_pins     : out emmc_cmd_pins_record;
        dat_pins     : out emmc_dat_pins_record;
        rx_clock     : in std_logic;
        rx_pins      : in emmc_rx_pins_record;
        settings     : out emmc_settings_record;
        pll          : out emmc_pll_shift_record
    );
end entity emmc_host;

architecture rtl of emmc_host is

    signal clock_in    : emmc_clock_in_record;
    signal strobes     : emmc_clock_strobes_record;
    signal samples, data_samples, command_samples : emmc_samples_record;
    signal command_in  : emmc_command_in_record;
    signal command_out : emmc_command_out_record;
    signal write_in    : emmc_data_out_in_record;
    signal write_out   : emmc_data_out_out_record;
    signal read_in     : emmc_data_in_in_record;
    signal read_out    : emmc_data_in_out_record;
    signal adma_in     : emmc_adma_in_record;
    signal adma_out    : emmc_adma_out_record;
    signal settings_i  : emmc_settings_record;
    signal bus_out_i   : emmc_bus_out_record;
    signal interrupt_i : std_logic;
    signal axi_out_i   : axi_master_out_record;
    signal clock_pins_i : emmc_clock_pins_record;
    signal pll_i       : emmc_pll_shift_record;
    signal cmd_pins_i  : emmc_cmd_pins_record;
    signal dat_pins_i  : emmc_dat_pins_record;
    signal cmd_oe, dat_oe : std_logic;
    signal rise, hs400 : boolean;
    signal rx_latency  : natural range 0 to max_rx_latency;
    signal pins_in     : emmc_pins_in_record;
    signal strobe_pins : emmc_strobe_pins_record;
    signal raw_samples, strobed : emmc_samples_record;
    signal rx_falling, capture_falling, phase_load : boolean;
    signal rx_phase, clock_shift : std_logic_vector(2 downto 0);

    constant strobe_settle_clocks  : positive := 12;
    constant clocked_settle_clocks : positive := 8;
    signal strobe_settled  : natural range 0 to strobe_settle_clocks := 0;
    signal clocked_settled : natural range 0 to clocked_settle_clocks := clocked_settle_clocks;
    signal strobe_enable   : boolean := false;
    signal clocked_enable  : boolean := true;

begin

    -- the ports from signals of this architecture: an out port as an instance's actual is what Efinity's
    -- synthesis has got wrong (PLAN.md)
    bus_out    <= bus_out_i;
    interrupt  <= interrupt_i;
    axi_out    <= axi_out_i;
    clock_pins <= clock_pins_i;
    pll        <= pll_i;
    settings   <= settings_i;
    cmd_pins   <= cmd_pins_i;
    dat_pins   <= dat_pins_i;
    cmd_oe     <= cmd_pins_i.cmd_oe;
    dat_oe     <= dat_pins_i.dat_oe(0);
    rise       <= strobes.rise;
    hs400      <= settings_i.hs400;
    rx_latency <= settings_i.rx_latency;

    u_sdhci : entity work.emmc_sdhci
    generic map(g_fifo_address_bits => g_fifo_address_bits)
    port map(clock => clock, bus_in => bus_in, bus_out => bus_out_i, interrupt => interrupt_i, clock_in => clock_in,
             strobes => strobes, pins_in => pins_in, command_in => command_in, command_out => command_out,
             write_in => write_in, write_out => write_out, read_in => read_in, read_out => read_out,
             adma_in => adma_in, adma_out => adma_out, settings => settings_i);

    u_adma : entity work.emmc_adma
    port map(clock => clock, adma_in => adma_in, adma_out => adma_out, axi_out => axi_out_i, axi_in => axi_in);

    u_clock : entity work.emmc_clock
    port map(clock => clock, clock_in => clock_in, strobes => strobes, pins => clock_pins_i);

    u_sampler : entity work.emmc_sampler
    port map(clock => clock, rise => rise, rx_latency => rx_latency, cmd_oe => cmd_oe, dat_oe => dat_oe,
             pins_in => pins_in, samples => raw_samples);

    rx_falling      <= settings_i.rx_falling;
    capture_falling <= settings_i.rx_capture_falling;
    phase_load      <= settings_i.phase_load;
    rx_phase        <= settings_i.rx_phase;
    clock_shift     <= settings_i.clock_shift;

    u_rx_sync : entity work.emmc_rx_sync
    port map(clock => clock, rx_pins => rx_pins, rx_falling => rx_falling, capture_falling => capture_falling,
             pins_in => pins_in);

    u_pll_shift : entity work.emmc_pll_shift
    port map(clock => clock, load => phase_load, rx_phase => rx_phase, clock_shift => clock_shift,
             is_busy => open, pll => pll_i);

    strobe_pins <= (cmd => rx_pins.cmd_hi, dat_hi => rx_pins.dat_hi, dat_lo => rx_pins.dat_lo);

    process(clock)
    begin
        if rising_edge(clock) then
            if not settings_i.rx_by_strobe then
                strobe_settled <= 0;
            elsif strobe_settled < strobe_settle_clocks then
                strobe_settled <= strobe_settled + 1;
            end if;
            if settings_i.rx_by_strobe then
                clocked_settled <= 0;
            elsif clocked_settled < clocked_settle_clocks then
                clocked_settled <= clocked_settled + 1;
            end if;
            strobe_enable  <= settings_i.rx_by_strobe and strobe_settled = strobe_settle_clocks;
            clocked_enable <= not settings_i.rx_by_strobe and clocked_settled = clocked_settle_clocks;
        end if;
    end process;

    u_strobe_in : entity work.emmc_strobe_in
    port map(clock => clock, enable => strobe_enable, strobe_clock => rx_clock, strobe_pins => strobe_pins,
             samples => strobed);

    -- the tuned clock's samples do not count while the registers are on the strobe
    samples <= (valid => raw_samples.valid and clocked_enable, cmd => raw_samples.cmd, dat => raw_samples.dat,
                dat_late => raw_samples.dat_late);

    -- in HS400 a read's blocks and a written block's CRC status come by the strobe, and with the enhanced strobe
    -- the answers; the busy after an answer or a block is the lines' own
    data_samples    <= strobed when settings_i.hs400 else samples;
    command_samples <= strobed when settings_i.enhanced else samples;

    u_command : entity work.emmc_command
    port map(clock => clock, strobes => strobes, samples => command_samples, level_samples => samples,
             command_in => command_in, command_out => command_out, pins => cmd_pins_i);

    u_data_out : entity work.emmc_data_out
    port map(clock => clock, strobes => strobes, samples => data_samples, level_samples => samples,
             data_in => write_in, data_out => write_out, pins => dat_pins_i);

    u_data_in : entity work.emmc_data_in
    port map(clock => clock, samples => data_samples, data_in => read_in, data_out => read_out);

end architecture rtl;
