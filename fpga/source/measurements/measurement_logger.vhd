library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.fixed_format_pkg.all;
    use work.measurement_scaler_pkg.all;
    use work.measurement_logger_pkg.all;
    use work.axi_master_pkg.all;
    use work.ring_writer_pkg.all;

-- The measurement log: every value measurement_scaler puts out, with its channel and the clock it came at, as a
-- 16 byte record (measurement_logger_pkg has the layout and the registers) around a ring in the SoC's memory,
-- through a ring_writer of its own (an AXI4 master in axi_clock's domain). The software gives the ring's place and
-- restarts the log; from then on record n is at the ring's record n modulo its length, and the count of records in
-- the memory says how far the log has got. A value that comes while the ring's FIFO is full is dropped and
-- counted; nothing is written before the first restart, or while the place is refused.
entity measurement_logger is
    generic(
        g_base_address  : natural;
        g_channels      : positive;
        g_first_address : unsigned(31 downto 0) := x"00000000";
        g_last_address  : unsigned(31 downto 0) := x"ffffffff"
    );
    port(
        clock     : in std_logic;
        bus_in    : in fpga_interconnect_record;
        bus_out   : out fpga_interconnect_record;
        -- the scaler's output (measurement_scaler_pkg)
        scaled    : in scaled_measurements_record(values(0 to g_channels-1));
        -- the ring writer's memory port (axi_master_pkg)
        axi_clock : in std_logic;
        axi_reset : in std_logic;
        axi_out   : out axi_master_out_record;
        axi_in    : in axi_master_in_record
    );
end entity measurement_logger;

architecture rtl of measurement_logger is

    signal clocks         : unsigned(63 downto 0) := (others => '0');
    signal ring_address   : std_logic_vector(31 downto 0) := (others => '0');
    signal ring_records   : std_logic_vector(31 downto 0) := (others => '0');
    signal ring_in        : ring_write_in_record := init_ring_write_in;
    signal ring_out       : ring_write_out_record;
    signal number         : unsigned(31 downto 0) := (others => '0');   -- the next record's
    signal dropped        : unsigned(31 downto 0) := (others => '0');
    signal written_high   : unsigned(31 downto 0) := (others => '0');   -- the laps of ring_out.written
    signal last_written   : unsigned(31 downto 0) := (others => '0');
    signal held_written   : unsigned(31 downto 0) := (others => '0');   -- register 4
    signal held_clocks    : unsigned(31 downto 0) := (others => '0');   -- register 7
    signal status         : std_logic_vector(31 downto 0);
    signal ring_ok        : boolean;   -- a ring given, accepted and restarted

    function to_std_logic(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;

begin

    ring_ok <= ring_is_ready(ring_out) and not ring_out.refused;
    status  <= std_logic_vector(ring_out.errors) & (15 downto 2 => '0')
             & to_std_logic(ring_out.refused) & to_std_logic(ring_ok);

    process(clock)
    begin
        if rising_edge(clock) then
            clocks <= clocks + 1;

            init_bus(bus_out);
            connect_data_to_address(bus_in, bus_out, g_base_address + log_ring_address, ring_address);
            connect_data_to_address(bus_in, bus_out, g_base_address + log_ring_records, ring_records);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + log_command_status, status);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + log_written_low,
                std_logic_vector(last_written));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + log_written_high,
                std_logic_vector(held_written));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + log_dropped, std_logic_vector(dropped));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + log_clocks_low,
                std_logic_vector(clocks(31 downto 0)));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + log_clocks_high,
                std_logic_vector(held_clocks));
            -- the high words with the low words read
            if data_is_requested_from_address(bus_in, g_base_address + log_written_low) then
                held_written <= written_high;
            end if;
            if data_is_requested_from_address(bus_in, g_base_address + log_clocks_low) then
                held_clocks <= clocks(63 downto 32);
            end if;

            -- the records in the memory, as 64 bits: ring_out.written rises from 0 after a restart, a lap of 2^32
            -- records is a few minutes
            if ring_ok then
                last_written <= get_written(ring_out);
                if get_written(ring_out) < last_written then
                    written_high <= written_high + 1;
                end if;
            end if;

            init_ring_write(ring_in);
            if scaled.ready then
                if ring_ok and not ring_is_full(ring_out) then
                    write_record(ring_in, to_log_record(clocks, scaled.channel, scaled.values(scaled.channel), number));
                    number <= number + 1;
                elsif ring_ok then
                    dropped <= dropped + 1;
                end if;
            end if;

            if write_is_requested_to_address(bus_in, g_base_address + log_command_status)
                and get_data(bus_in) = log_restart_command
            then
                restart_ring(ring_in, ring_address, unsigned(ring_records));
                number       <= (others => '0');
                dropped      <= (others => '0');
                written_high <= (others => '0');
                last_written <= (others => '0');
            end if;
        end if;
    end process;

    u_ring_writer : entity work.ring_writer
    generic map(g_first_address => g_first_address, g_last_address => g_last_address)
    port map(
        clock     => clock,
        ring_in   => ring_in,
        ring_out  => ring_out,
        axi_clock => axi_clock,
        axi_reset => axi_reset,
        axi_out   => axi_out,
        axi_in    => axi_in
    );

end architecture rtl;
