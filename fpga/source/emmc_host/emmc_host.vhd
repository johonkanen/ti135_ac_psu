library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;
    use work.axi_master_pkg.all;

-- The eMMC host (EMMC_HOST_PLAN.md): an SD host controller's registers on bus_in and bus_out, the data by ADMA2
-- on an AXI4 master port of 128 bit beats, the card behind DDIO pins. All in one clock (200 MHz) but the pins'
-- strobed registers and the write side of emmc_strobe_in's FIFO, which run on the card's data strobe.
--
-- The pins, as the parts expect them (emmc_host_pkg): the clock pin's register on a clock a quarter period
-- behind this one, CMD's and DAT's output registers on this one, their input registers on the tuned clock
-- (pins_in, brought to this clock) and on the strobe (strobe_pins, as they are).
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
        pins_in      : in emmc_pins_in_record;
        strobe_clock : in std_logic;
        strobe_pins  : in emmc_strobe_pins_record;
        settings     : out emmc_settings_record
    );
end entity emmc_host;

architecture rtl of emmc_host is

    signal clock_in    : emmc_clock_in_record;
    signal strobes     : emmc_clock_strobes_record;
    signal samples, strobed_samples, data_samples, command_samples : emmc_samples_record;
    signal command_in  : emmc_command_in_record;
    signal command_out : emmc_command_out_record;
    signal write_in    : emmc_data_out_in_record;
    signal write_out   : emmc_data_out_out_record;
    signal read_in     : emmc_data_in_in_record;
    signal read_out    : emmc_data_in_out_record;
    signal adma_in     : emmc_adma_in_record;
    signal adma_out    : emmc_adma_out_record;
    signal settings_i  : emmc_settings_record;
    signal cmd_pins_i  : emmc_cmd_pins_record;
    signal dat_pins_i  : emmc_dat_pins_record;
    signal cmd_oe, dat_oe : std_logic;
    signal rise, hs400 : boolean;
    signal rx_latency  : natural range 0 to max_rx_latency;

begin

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
    port map(clock => clock, bus_in => bus_in, bus_out => bus_out, interrupt => interrupt, clock_in => clock_in,
             strobes => strobes, pins_in => pins_in, command_in => command_in, command_out => command_out,
             write_in => write_in, write_out => write_out, read_in => read_in, read_out => read_out,
             adma_in => adma_in, adma_out => adma_out, settings => settings_i);

    u_adma : entity work.emmc_adma
    port map(clock => clock, adma_in => adma_in, adma_out => adma_out, axi_out => axi_out, axi_in => axi_in);

    u_clock : entity work.emmc_clock
    port map(clock => clock, clock_in => clock_in, strobes => strobes, pins => clock_pins);

    u_sampler : entity work.emmc_sampler
    port map(clock => clock, rise => rise, rx_latency => rx_latency, cmd_oe => cmd_oe, dat_oe => dat_oe,
             pins_in => pins_in, samples => samples);

    u_strobe_in : entity work.emmc_strobe_in
    port map(clock => clock, enable => hs400, strobe_clock => strobe_clock, strobe_pins => strobe_pins,
             samples => strobed_samples);

    -- in HS400 the blocks and their CRC status come by the strobe, and with the enhanced strobe the answers
    data_samples    <= strobed_samples when settings_i.hs400 else samples;
    command_samples <= strobed_samples when settings_i.hs400 and settings_i.enhanced else samples;

    u_command : entity work.emmc_command
    port map(clock => clock, strobes => strobes, samples => command_samples, level_samples => samples,
             command_in => command_in, command_out => command_out, pins => cmd_pins_i);

    u_data_out : entity work.emmc_data_out
    port map(clock => clock, strobes => strobes, samples => data_samples, level_samples => samples,
             data_in => write_in, data_out => write_out, pins => dat_pins_i);

    u_data_in : entity work.emmc_data_in
    port map(clock => clock, samples => data_samples, data_in => read_in, data_out => read_out);

end architecture rtl;
