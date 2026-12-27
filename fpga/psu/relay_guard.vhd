library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;

-- Whether the output relay may close: no voltage on either side of it, the output filter's (vfilt_out) and the
-- terminal's (vac_out), with the output bridge off. A relay closed on a voltage burns its contacts: the filter keeps
-- up to 100 V after a trip, and the terminals may have a source on them.
--
-- The board ADC's readings as they come (its counts, the calibration not used: a gain of 0 or a converter that reads
-- 0 or full scale must not look like 0 V, whose reading is in the middle of the range), averaged over 64, some 0.6 ms:
-- single readings have the bridges' switching in them. quiet once every average of both has been under the limit for
-- g_quiet_ms, a cycle of 50 Hz, so that an AC voltage from outside is seen too. The bridge running, an average over
-- the limit or no new average in g_fresh_ms begins that again. With the bridge running the terminal, nothing
-- connected to it, floats at about half the link: nothing to be read there.
--
-- register map, offsets from g_base_address
--   0  R  the limit, ADC counts (84: 5 V); fixed, so that nothing written can take the protection away
--   1  R  bit0 quiet, bit1 the filter's last average over the limit, bit2 the terminal's, bit3 the filter alone quiet
--   2  R  the last averages less their zeros, counts, signed: bits 15:0 the filter's (-16.3 a volt), bits 31:16 the
--         terminal's (16.8 a volt)
entity relay_guard is
    generic(
        g_base_address  : natural := 1350;
        g_clocks_a_ms   : natural := 125000;
        g_quiet_ms      : natural := 20;
        g_fresh_ms      : natural := 4;
        g_limit         : natural := 84;      -- counts, some 16.5 a volt: 5 V
        g_filter_zero   : natural := 8153;    -- the readings at 0 V (daemon/src/scaling.rs)
        g_terminal_zero : natural := 8138
    );
    port(
        clock          : in std_logic;
        bus_in         : in fpga_interconnect_record;
        bus_out        : out fpga_interconnect_record;
        bridge_running : in boolean;
        filter         : in signed(31 downto 0);     -- counts, with a clock's ready at each new reading
        filter_ready   : in std_logic;
        terminal       : in signed(31 downto 0);
        terminal_ready : in std_logic;
        quiet          : out boolean;
        filter_quiet   : out boolean     -- the same of the filter alone: its terminals may be shorted
    );
end entity relay_guard;

architecture rtl of relay_guard is

    constant averaged_log2 : natural := 6;
    constant averaged      : natural := 2**averaged_log2;

    -- an average of 64 readings less their zero
    type average_record is record
        sum   : signed(23 downto 0);
        count : natural range 0 to averaged - 1;
        mean  : signed(15 downto 0);
        over  : boolean;
        ready : boolean;     -- a clock: mean is new, over a clock later
        age   : natural range 0 to 255;    -- ms since the last
    end record;
    constant init_average : average_record := (sum => (others => '0'), count => 0, mean => (others => '0'), over => true,
                                               ready => false, age => 255);

    signal filter_average, terminal_average : average_record := init_average;
    signal clocks      : natural range 0 to g_clocks_a_ms - 1 := 0;
    signal quiet_count : natural range 0 to g_quiet_ms := 0;
    signal quiet_r     : boolean := false;
    signal filter_count   : natural range 0 to g_quiet_ms := 0;
    signal filter_quiet_r : boolean := false;

    function bit_of(b : boolean) return std_logic is
    begin
        if b then return '1'; end if;
        return '0';
    end function;

    procedure average(signal a : inout average_record; reading : signed; ready : std_logic; zero : natural; ms : boolean) is
        variable sum : signed(23 downto 0);
    begin
        a.ready <= false;
        if ms and a.age < 255 then
            a.age <= a.age + 1;
        end if;
        if ready = '1' then
            sum := a.sum + resize(reading(15 downto 0), 24) - to_signed(zero, 24);
            if a.count = averaged - 1 then
                a.mean  <= sum(15 + averaged_log2 downto averaged_log2);
                a.ready <= true;
                a.sum   <= (others => '0');
                a.count <= 0;
            else
                a.sum   <= sum;
                a.count <= a.count + 1;
            end if;
        end if;
        if a.ready then
            a.over <= abs(resize(a.mean, 17)) >= g_limit;
            a.age  <= 0;
        end if;
    end procedure;

begin

    quiet        <= quiet_r;
    filter_quiet <= filter_quiet_r;

    process(clock)
        variable ms : boolean;
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 0, std_logic_vector(to_unsigned(g_limit, 32)));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 1,
                (31 downto 4 => '0') & bit_of(filter_quiet_r) & bit_of(terminal_average.over) & bit_of(filter_average.over) & bit_of(quiet_r));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 2,
                std_logic_vector(terminal_average.mean) & std_logic_vector(filter_average.mean));

            ms := clocks = g_clocks_a_ms - 1;
            clocks <= 0 when ms else clocks + 1;

            average(filter_average, filter, filter_ready, g_filter_zero, ms);
            average(terminal_average, terminal, terminal_ready, g_terminal_zero, ms);

            quiet_r <= quiet_count = g_quiet_ms;
            if bridge_running or filter_average.over or terminal_average.over
                or filter_average.age > g_fresh_ms or terminal_average.age > g_fresh_ms
            then
                quiet_count <= 0;
                quiet_r     <= false;
            elsif ms and quiet_count < g_quiet_ms then
                quiet_count <= quiet_count + 1;
            end if;

            filter_quiet_r <= filter_count = g_quiet_ms;
            if bridge_running or filter_average.over or filter_average.age > g_fresh_ms then
                filter_count   <= 0;
                filter_quiet_r <= false;
            elsif ms and filter_count < g_quiet_ms then
                filter_count <= filter_count + 1;
            end if;
        end if;
    end process;

end architecture rtl;
