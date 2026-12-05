library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.axi_master_pkg.all;

-- The FPGA logic's memory access (axi_master_pkg) from the register bus: a word of the SoC's memory written or
-- read through the fabric's AXI master, to try the path and as the example of its use. Registers:
--   0  RW  the byte address
--   1  RW  the word to write
--   2  W   1: write the word, 2: read a word (ignored while one is under way)
--      R   bit 0 an access under way, bit 1 the last one failed (the address outside the master's window, or
--          the memory's error response), bits 31..16 the accesses finished
--   3  R   the word last read
entity memory_access_test is
    generic(
        g_base_address : natural
    );
    port(
        clock           : in std_logic;
        bus_in          : in fpga_interconnect_record;
        bus_out         : out fpga_interconnect_record;
        memory_request  : out memory_request_record;
        memory_response : in memory_response_record
    );
end entity memory_access_test;

architecture rtl of memory_access_test is

    signal address    : std_logic_vector(31 downto 0) := (others => '0');
    signal write_word : std_logic_vector(31 downto 0) := (others => '0');
    signal read_word  : std_logic_vector(31 downto 0) := (others => '0');
    signal failed     : std_logic := '0';
    signal busy       : std_logic := '0';
    signal finished   : unsigned(15 downto 0) := (others => '0');
    signal request    : memory_request_record := init_memory_request;

begin

    memory_request <= request;
    busy <= '1' when memory_is_busy(memory_response) else '0';

    process(clock)
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            connect_data_to_address(bus_in, bus_out, g_base_address + 0, address);
            connect_data_to_address(bus_in, bus_out, g_base_address + 1, write_word);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 2,
                std_logic_vector(finished) & (15 downto 2 => '0') & failed & busy);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 3, read_word);

            init_memory_access(request);
            if write_is_requested_to_address(bus_in, g_base_address + 2) and not memory_is_busy(memory_response) then
                if get_data(bus_in) = 1 then
                    request_write(request, address, write_word);
                elsif get_data(bus_in) = 2 then
                    request_read(request, address);
                end if;
            end if;

            if write_is_done(memory_response) or read_is_ready(memory_response) then
                finished <= finished + 1;
                failed   <= '1' when access_failed(memory_response) else '0';
            end if;
            if read_is_ready(memory_response) then
                read_word <= get_read_data(memory_response);
            end if;
        end if;
    end process;

end architecture rtl;
