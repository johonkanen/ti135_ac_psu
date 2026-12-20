library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use work.emmc_host_pkg.all;
    use work.axi_master_pkg.all;

-- The eMMC host: emmc_sdhci's registers and sequencing, the buffer's way to the memory (emmc_adma), the card's
-- clock (emmc_clock), a command and its answer (emmc_command), a block out and its CRC status (emmc_data_out),
-- a block in (emmc_data_in), and what the card sends as samples (emmc_sampler) of the pins' input registers
-- brought to this clock (emmc_rx_sync).
--
-- One clock, the PLL's 200 MHz, but for the pins' input registers: they run on the receive clock (rx_clock), the
-- PLL's tuned output, whose phase the software sets (emmc_pll_shift) and finds by reading: a tuning block in
-- HS200, any block in HS400. HS400 is two bytes a clock from the registers' two edges, by the same clock: the
-- card's data strobe is not a clock here (through this FPGA's fabric and clock network it came to the
-- registers more than a period late: EMMC_HOST_PLAN.md). Its pin is counted as the receive clock finds it.
entity emmc_host is
    generic(
        g_fifo_address_bits : positive := 11
    );
    port(
        clock        : in std_logic;
        reset        : in boolean := false;                 -- the system's reset, in this clock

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
        rx_clock     : in std_logic;                        -- (not used: the lines' registers' clock)
        probe_clock  : in std_logic;                        -- the strobe's registers' clock
        rx_pins      : in emmc_rx_pins_record;
        settings     : out emmc_settings_record;
        pll          : out emmc_pll_shift_record
    );
end entity emmc_host;

architecture rtl of emmc_host is

    signal clock_in    : emmc_clock_in_record;
    signal strobes     : emmc_clock_strobes_record;
    signal samples : emmc_samples_record;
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
    signal rise : boolean;
    signal rx_latency  : natural range 0 to max_rx_latency;
    signal pins_in     : emmc_pins_in_record;
    -- the strobe's pin as the receive clock's edges found it (vendor register 0x10C): in that clock's domain
    signal ds_hi_count, ds_lo_count : unsigned(15 downto 0) := (others => '0');
    signal ds_counts : std_logic_vector(31 downto 0);
    signal window_total  : unsigned(11 downto 0) := (others => '0');
    signal window_high, window_result : unsigned(12 downto 0) := (others => '0');
    signal window_number : unsigned(7 downto 0) := (others => '0');
    signal ds_window : std_logic_vector(23 downto 0);
    signal probe_phase : std_logic_vector(2 downto 0);
    signal probe_load  : boolean;
    signal rx_falling, capture_falling, phase_load : boolean;
    signal rx_phase, clock_shift : std_logic_vector(2 downto 0);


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
    rx_latency <= settings_i.rx_latency;

    u_sdhci : entity work.emmc_sdhci
    generic map(g_fifo_address_bits => g_fifo_address_bits)
    port map(clock => clock, bus_in => bus_in, bus_out => bus_out_i, interrupt => interrupt_i, reset => reset,
             clock_in => clock_in,
             strobes => strobes, pins_in => pins_in, command_in => command_in, command_out => command_out,
             write_in => write_in, write_out => write_out, read_in => read_in, read_out => read_out,
             adma_in => adma_in, adma_out => adma_out, ds_counts => ds_counts, ds_window => ds_window,
             settings => settings_i);

    u_adma : entity work.emmc_adma
    port map(clock => clock, adma_in => adma_in, adma_out => adma_out, axi_out => axi_out_i, axi_in => axi_in);

    u_clock : entity work.emmc_clock
    port map(clock => clock, clock_in => clock_in, strobes => strobes, pins => clock_pins_i);

    u_sampler : entity work.emmc_sampler
    port map(clock => clock, rise => rise, rx_latency => rx_latency, cmd_oe => cmd_oe, dat_oe => dat_oe,
             pins_in => pins_in, other_before => rx_falling, samples => samples);

    rx_falling      <= settings_i.rx_falling;
    capture_falling <= settings_i.rx_capture_falling;
    phase_load      <= settings_i.phase_load;
    rx_phase        <= settings_i.rx_phase;
    clock_shift     <= settings_i.clock_shift;
    probe_phase     <= settings_i.probe_phase;
    probe_load      <= settings_i.probe_load;

    u_rx_sync : entity work.emmc_rx_sync
    port map(clock => clock, rx_pins => rx_pins, rx_falling => rx_falling, capture_falling => capture_falling,
             pins_in => pins_in);

    u_pll_shift : entity work.emmc_pll_shift
    port map(clock => clock, load => phase_load, rx_phase => rx_phase, clock_shift => clock_shift,
             load_probe => probe_load, probe_phase => probe_phase,
             is_busy => open, pll => pll_i);

    -- The card's data strobe (HS400) clocks nothing: its pin has input registers like the lines', on a clock
    -- of their own, the probe (a PLL output as the receive clock is, with its own phase: emmc_pll_shift). Here
    -- is counted how often the probe's rising and falling edges found the strobe high. While the card sends,
    -- the strobe runs with the card's clock: an edge of the probe within the strobe's high half is counted
    -- each clock, one in its low half never, and one at the strobe's own edge about half the times. So the
    -- software keeps the probe at the strobe's edge by these counts, while the card is read as ever, and knows
    -- from the probe's phase where the lines' middle is: a quarter period after the strobe's rising edge.
    process(probe_clock)
    begin
        if rising_edge(probe_clock) then
            if rx_pins.ds_hi = '1' then
                ds_hi_count <= ds_hi_count + 1;
            end if;
            if rx_pins.ds_lo = '1' then
                ds_lo_count <= ds_lo_count + 1;
            end if;
        end if;
    end process;
    ds_counts <= std_logic_vector(ds_lo_count) & std_logic_vector(ds_hi_count);

    -- For the following of the strobe while the card is read at speed, where the counts above pass over many
    -- times between two looks: the last 4096 of the probe's clocks in which the strobe ran (an edge of the
    -- probe found it high), and in how many of them it was the rising edge that did. Each window done is
    -- numbered, so the software sees a new one.
    process(probe_clock)
    begin
        if rising_edge(probe_clock) then
            if rx_pins.ds_hi = '1' or rx_pins.ds_lo = '1' then
                if window_total = 4095 then
                    window_total <= (others => '0');
                    window_high  <= (others => '0');
                    if rx_pins.ds_hi = '1' then
                        window_result <= window_high + 1;
                    else
                        window_result <= window_high;
                    end if;
                    window_number <= window_number + 1;
                else
                    window_total <= window_total + 1;
                    if rx_pins.ds_hi = '1' then
                        window_high <= window_high + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;
    ds_window <= std_logic_vector(window_number) & "000" & std_logic_vector(window_result);

    u_command : entity work.emmc_command
    port map(clock => clock, strobes => strobes, samples => samples, level_samples => samples,
             command_in => command_in, command_out => command_out, pins => cmd_pins_i);

    u_data_out : entity work.emmc_data_out
    port map(clock => clock, strobes => strobes, samples => samples, level_samples => samples,
             data_in => write_in, data_out => write_out, pins => dat_pins_i);

    u_data_in : entity work.emmc_data_in
    port map(clock => clock, samples => samples, data_in => read_in, data_out => read_out);

end architecture rtl;
