library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- The host's data buffer: a one-clock FIFO of 32 bit words in a block RAM, the next word to read always shown
-- (read_valid with it) and taken by read on the clock it is shown, a word a clock when they are there. A word
-- written is shown two clocks later at the earliest. Writes to a full FIFO and reads from an empty one are
-- ignored; flush empties it.
entity emmc_fifo is
    generic(
        g_address_bits : positive := 11     -- 2**g_address_bits words
    );
    port(
        clock      : in std_logic;
        flush      : in boolean;
        write      : in boolean;
        write_data : in std_logic_vector(31 downto 0);
        read       : in boolean;
        read_data  : out std_logic_vector(31 downto 0);
        read_valid : out boolean;
        count      : out natural range 0 to 2**g_address_bits     -- words in it
    );
end entity emmc_fifo;

architecture rtl of emmc_fifo is

    constant depth : positive := 2**g_address_bits;
    type memory_array is array (0 to depth-1) of std_logic_vector(31 downto 0);
    signal memory : memory_array := (others => (others => '0'));

    subtype pointer is unsigned(g_address_bits downto 0);   -- one extra bit tells full from empty
    signal write_pointer, read_pointer : pointer := (others => '0');
    signal write_seen : pointer := (others => '0');          -- the write pointer a clock ago: what the RAM shows
    signal ram_out    : std_logic_vector(31 downto 0) := (others => '0');

    signal valid : boolean;
    signal fill  : natural range 0 to depth;

begin

    valid      <= read_pointer /= write_seen;
    fill       <= to_integer(write_pointer - read_pointer);
    read_valid <= valid;
    read_data  <= ram_out;
    count      <= fill;

    process(clock)
        variable next_read : pointer;
    begin
        if rising_edge(clock) then
            next_read := read_pointer;
            if read and valid then
                next_read := read_pointer + 1;
            end if;
            -- the RAM is read a clock ahead, at the word that is next after this clock
            ram_out      <= memory(to_integer(next_read(g_address_bits-1 downto 0)));
            read_pointer <= next_read;
            write_seen   <= write_pointer;

            if write and fill < depth then
                memory(to_integer(write_pointer(g_address_bits-1 downto 0))) <= write_data;
                write_pointer <= write_pointer + 1;
            end if;

            if flush then
                write_pointer <= (others => '0');
                read_pointer  <= (others => '0');
                write_seen    <= (others => '0');
            end if;
        end if;
    end process;

end architecture rtl;
