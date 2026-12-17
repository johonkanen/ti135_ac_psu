library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;
    use work.emmc_model_pkg.all;

-- The host's bus parts joined as the host will join them, with the pins' model and the eMMC's behind them: what
-- the testbenches of the parts drive.
entity emmc_link is
    generic(
        g_nac          : positive := 60;
        g_block_gap    : positive := 2;
        g_write_busy   : natural  := 20;
        g_legacy_delay : time := 5 ns;
        g_hs_delay     : time := 8 ns;
        g_hs200_delay  : time := 3 ns;
        g_hs400_delay  : time := 1.5 ns;
        g_strobe_delay : time := 1.25 ns
    );
    port(
        clock        : in std_logic;
        clock_in     : in emmc_clock_in_record;
        rx_latency   : in natural range 0 to max_rx_latency;
        rx_phase     : in time;
        hs400        : in boolean;      -- blocks and their CRC status by the strobe, two bytes a clock
        enhanced     : in boolean;      -- with hs400: the answers by the strobe too
        strobes      : out emmc_clock_strobes_record;
        command_in   : in emmc_command_in_record;
        command_out  : out emmc_command_out_record;
        write_in     : in emmc_data_out_in_record;
        write_out    : out emmc_data_out_out_record;
        read_in      : in emmc_data_in_in_record;
        read_out     : out emmc_data_in_out_record;
        model_control : in emmc_model_control_record;
        model_status  : out emmc_model_status_record;
        card_clock    : out std_logic
    );
end entity emmc_link;

architecture simulation of emmc_link is

    signal strobes_i  : emmc_clock_strobes_record;
    signal samples    : emmc_samples_record;          -- the clocked ones
    signal strobed_samples, data_samples, command_samples : emmc_samples_record;
    signal strobe_clock : std_logic;
    signal strobe_pins  : emmc_strobe_pins_record;
    signal emmc_ds      : std_logic;
    signal clock_pins : emmc_clock_pins_record;
    signal cmd_pins   : emmc_cmd_pins_record;
    signal dat_pins   : emmc_dat_pins_record;
    signal pins_in    : emmc_pins_in_record;

    signal emmc_clk : std_logic;
    signal emmc_cmd : std_logic;
    signal emmc_dat : std_logic_vector(7 downto 0);

begin

    strobes <= strobes_i;
    card_clock <= emmc_clk;

    u_clock : entity work.emmc_clock
    port map(clock => clock, clock_in => clock_in, strobes => strobes_i, pins => clock_pins);

    u_sampler : entity work.emmc_sampler
    port map(clock => clock, rise => strobes_i.rise, rx_latency => rx_latency, cmd_oe => cmd_pins.cmd_oe,
             dat_oe => dat_pins.dat_oe(0), pins_in => pins_in, samples => samples);

    u_strobe_in : entity work.emmc_strobe_in
    port map(clock => clock, enable => hs400, strobe_clock => strobe_clock, strobe_pins => strobe_pins,
             samples => strobed_samples);

    data_samples    <= strobed_samples when hs400 else samples;
    command_samples <= strobed_samples when hs400 and enhanced else samples;

    u_command : entity work.emmc_command
    port map(clock => clock, strobes => strobes_i, samples => command_samples, level_samples => samples,
             command_in => command_in, command_out => command_out, pins => cmd_pins);

    u_data_out : entity work.emmc_data_out
    port map(clock => clock, strobes => strobes_i, samples => data_samples, level_samples => samples,
             data_in => write_in, data_out => write_out, pins => dat_pins);

    u_data_in : entity work.emmc_data_in
    port map(clock => clock, samples => data_samples, data_in => read_in, data_out => read_out);

    u_pins : entity work.emmc_pins_model
    generic map(g_strobe_delay => g_strobe_delay)
    port map(clock => clock, rx_phase => rx_phase, clock_pins => clock_pins, cmd_pins => cmd_pins,
             dat_pins => dat_pins, pins_in => pins_in, strobe_clock => strobe_clock, strobe_pins => strobe_pins,
             emmc_clk => emmc_clk, emmc_cmd => emmc_cmd, emmc_dat => emmc_dat, emmc_ds => emmc_ds);

    u_emmc : entity work.emmc_model
    generic map(g_nac => g_nac, g_block_gap => g_block_gap, g_write_busy => g_write_busy,
                g_legacy_delay => g_legacy_delay, g_hs_delay => g_hs_delay, g_hs200_delay => g_hs200_delay,
                g_hs400_delay => g_hs400_delay)
    port map(clk => emmc_clk, cmd => emmc_cmd, dat => emmc_dat, ds => emmc_ds, control => model_control,
             status => model_status);

end architecture simulation;
