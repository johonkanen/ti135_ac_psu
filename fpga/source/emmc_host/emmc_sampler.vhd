library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- The card's lines as its clock's rising edges saw them answered: a sample for each rising edge the host has
-- launched, taken rx_latency clocks after emmc_clock's rise strobe (the way through the clock pin, the card, the
-- input pins' registers and what brings them to this clock). The receiving parts count samples, not clocks, so
-- they do not know the latency, the clock's rate or whether the clock was held on the way.
--
-- A line the host drove at a sample's edge reads '1' in it: the command's own bits never look like an answer's
-- start, and a block's never like its CRC status.
--
-- rx_latency is right when the sample of an edge holds what the card sent on that edge. With the undivided
-- clock running without holds any value gives the same stream; a clock held finds a wrong one (the bits around
-- the hold are doubled or lost), one clock too few excepted: the card holds its last bit while the clock stands.
entity emmc_sampler is
    port(
        clock : in std_logic;

        rise       : in boolean;                               -- emmc_clock's
        rx_latency : in natural range 0 to max_rx_latency;
        cmd_oe     : in std_logic;                             -- as given to the pins
        dat_oe     : in std_logic;
        pins_in    : in emmc_pins_in_record;
        -- two bytes a clock by this clock: dat_late is the registers' other edge (pins_in.dat_other), as it is
        -- now when that is the falling edge before (dat the rising edge's), as it was a clock ago when it is the
        -- rising edge before (dat the falling edge's: other_before)
        other_before : in boolean := false;
        samples    : out emmc_samples_record
    );
end entity emmc_sampler;

architecture rtl of emmc_sampler is

    subtype delay_line is std_logic_vector(max_rx_latency downto 0);
    signal rises   : delay_line := (others => '0');   -- bit k: k clocks ago
    signal cmd_oes : delay_line := (others => '0');
    signal dat_oes : delay_line := (others => '0');

    signal samples_r : emmc_samples_record := emmc_samples_init;
    signal other_was : std_logic_vector(7 downto 0) := (others => '1');

begin

    samples <= samples_r;

    process(clock)
        variable rise_now : std_logic;
        variable taps_rise, taps_cmd, taps_dat : delay_line;
    begin
        if rising_edge(clock) then
            if rise then rise_now := '1'; else rise_now := '0'; end if;
            taps_rise := rises(max_rx_latency-1 downto 0) & rise_now;
            taps_cmd  := cmd_oes(max_rx_latency-1 downto 0) & cmd_oe;
            taps_dat  := dat_oes(max_rx_latency-1 downto 0) & dat_oe;
            rises   <= taps_rise;
            cmd_oes <= taps_cmd;
            dat_oes <= taps_dat;

            other_was <= pins_in.dat_other;
            samples_r.valid <= taps_rise(rx_latency) = '1';
            if taps_rise(rx_latency) = '1' then
                samples_r.cmd <= pins_in.cmd or taps_cmd(rx_latency);
                if taps_dat(rx_latency) = '1' then
                    samples_r.dat      <= (others => '1');
                    samples_r.dat_late <= (others => '1');
                else
                    samples_r.dat <= pins_in.dat;
                    if other_before then
                        samples_r.dat_late <= other_was;
                    else
                        samples_r.dat_late <= pins_in.dat_other;
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
