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
-- and a block (axi_master_pkg's bursts) of a counting pattern: its word i (the i'th 32 bit word from the block's
-- address) is the pattern's first word + i, so a block written here and one written by Linux check alike:
--   4  RW  the block's byte address (a 16 byte beat's)
--   5  RW  its beats, 1..256 (a block must not cross a 4 kB page; a larger number is refused)
--   6  RW  the pattern's first word
--   7  W   1: write the block, 2: read the block and check it against the pattern (ignored while an access is
--          under way)
--      R   bit 0 a block under way, bit 1 the last one failed (as register 2's), bit 2 the last read found words
--          that differ from the pattern, bits 31..16 the blocks finished
--   8  R   the words of the last block read that differ from the pattern
--   9  R   the clocks (125 MHz) the last block took, from its request to the end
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

    signal block_address  : std_logic_vector(31 downto 0) := (others => '0');
    signal block_beats    : std_logic_vector(31 downto 0) := (others => '0');
    signal pattern_start  : std_logic_vector(31 downto 0) := (others => '0');
    signal block_busy     : std_logic := '0';
    signal block_failed   : std_logic := '0';
    signal blocks_done    : unsigned(15 downto 0) := (others => '0');
    signal next_word      : unsigned(31 downto 0) := (others => '0');   -- the pattern's word of the next beat
    signal differing      : unsigned(31 downto 0) := (others => '0');
    signal block_clocks   : unsigned(31 downto 0) := (others => '0');
    signal block_differs  : std_logic;

    -- the beats asked for in register 5, none (refused) if more than a block's
    function beats_of(value : std_logic_vector(31 downto 0)) return block_beats_range is
    begin
        if unsigned(value) > max_block_beats then
            return 0;
        end if;
        return to_integer(unsigned(value(8 downto 0)));
    end function;

    -- the pattern's beat from word: bits 31..0 the beat's first word in the memory
    function pattern_beat(word : unsigned(31 downto 0)) return std_logic_vector is
    begin
        return std_logic_vector(word + 3) & std_logic_vector(word + 2) & std_logic_vector(word + 1)
             & std_logic_vector(word);
    end function;

begin

    memory_request <= request;
    busy <= '1' when memory_is_busy(memory_response) else '0';
    block_differs <= '0' when differing = 0 else '1';

    process(clock)
        variable beat  : std_logic_vector(127 downto 0);
        variable count : unsigned(31 downto 0);
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            connect_data_to_address(bus_in, bus_out, g_base_address + 0, address);
            connect_data_to_address(bus_in, bus_out, g_base_address + 1, write_word);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 2,
                std_logic_vector(finished) & (15 downto 2 => '0') & failed & busy);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 3, read_word);
            connect_data_to_address(bus_in, bus_out, g_base_address + 4, block_address);
            connect_data_to_address(bus_in, bus_out, g_base_address + 5, block_beats);
            connect_data_to_address(bus_in, bus_out, g_base_address + 6, pattern_start);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 7,
                std_logic_vector(blocks_done) & (15 downto 3 => '0') & block_differs & block_failed & block_busy);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 8, std_logic_vector(differing));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 9, std_logic_vector(block_clocks));

            init_memory_access(request);
            if write_is_requested_to_address(bus_in, g_base_address + 2) and not memory_is_busy(memory_response) then
                if get_data(bus_in) = 1 then
                    request_write(request, address, write_word);
                elsif get_data(bus_in) = 2 then
                    request_read(request, address);
                end if;
            end if;

            if write_is_requested_to_address(bus_in, g_base_address + 7) and not memory_is_busy(memory_response) then
                next_word <= unsigned(pattern_start);
                if get_data(bus_in) = 1 then
                    request_block_write(request, block_address, beats_of(block_beats));
                    block_busy   <= '1';
                    block_clocks <= (others => '0');
                elsif get_data(bus_in) = 2 then
                    request_block_read(request, block_address, beats_of(block_beats));
                    differing    <= (others => '0');
                    block_busy   <= '1';
                    block_clocks <= (others => '0');
                end if;
            end if;
            if block_busy = '1' then
                block_clocks <= block_clocks + 1;
            end if;

            -- a write's beats when they are wanted, a read's checked as they come
            if block_data_is_wanted(memory_response) then
                write_block_data(request, pattern_beat(next_word));
                next_word <= next_word + 4;
            end if;
            if block_data_is_ready(memory_response) then
                beat  := get_block_data(memory_response);
                count := differing;
                for w in 0 to 3 loop
                    if unsigned(beat(32*w+31 downto 32*w)) /= next_word + w then
                        count := count + 1;
                    end if;
                end loop;
                differing <= count;
                next_word <= next_word + 4;
            end if;
            if block_is_done(memory_response) then
                block_busy   <= '0';
                block_failed <= '1' when access_failed(memory_response) else '0';
                blocks_done  <= blocks_done + 1;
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
