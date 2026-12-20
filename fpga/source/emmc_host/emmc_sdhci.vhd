library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- The host as software sees it: the registers of an SD host controller (SDHCI, version 3.00) and what they set
-- going in the host's parts, so that the stock sdhci drivers of Linux and U-Boot drive it.
--
-- The registers (byte addresses; written a byte at a time by the bus's strobes):
--   00 argument 2 (kept only)              04 block size (11..0), block count (31..16)
--   08 argument                            0C transfer mode (15..0), command (31..16): written, its top byte
--   10..1C the answer                         sends the command
--   20 the buffer's data (PIO)             24 present state
--   28 host control 1, power, block gap    2C clock control, timeout (19..16), software reset (26..24)
--   30 interrupt status (1 clears)         34 status enable     38 signal enable
--   3C host control 2 (31..16)             40, 44 capabilities
--   54 ADMA error                          58 ADMA table address
--   FC version (31..16)
--   100 vendor: the receive latency (3..0), the hold test (12: a read's card clock
--       held one clock in four at random, which only the right receive latency or one less reads through: how a driver
--       finds the latency), the eMMC's RST_n (16), the card's pins
--       and the memory port taken from the host beside this one (24)
--   104 vendor: the receive clock's phase (2..0, the PLL's steps), the lines taken on its falling edge (3) and
--       from the pins' registers on this clock's falling edge (4), the clock pin's phase (10..8); a write sets
--       the PLL                                                                  108 vendor: "eMMC"
--   10C vendor, read only: the card's data strobe as its probe clock finds it: how many of that clock's
--       rising edges found the strobe's pin high (15..0) and how many of its falling edges (31..16), counted
--       on without end: the difference over what the card has sent tells which half of the strobe the
--       probe's edges are in, and so, with the probe's phase, where the strobe's edges are
--   110 vendor: the probe's phase (2..0, the PLL's steps); a write sets that PLL output only, the receive
--       clock and the clock pin run on undisturbed
--   114 vendor, read only: the strobe by windows: of the last 4096 probe clocks in which the strobe ran, in how
--       many the probe's rising edge found it high (12..0), and the window's number (23..16). In the probe
--       clock's domain: to be read twice the same
--
-- A command with data: the transfer mode tells the direction, block size and count the blocks. The data goes
-- through the buffer (emmc_fifo): by ADMA2 (transfer mode's DMA bit, host control 1's DMA select 2) between the
-- buffer and the memory, else by the buffer data register, a block at a time as buffer read ready and buffer
-- write ready tell. HS400 is two bytes a clock, by the tuned clock like all else (emmc_sampler): the card's
-- strobe clocks nothing here, its pin is only looked at (10C).
-- A read holds the card's clock while the buffer is nearly full; a written block starts when
-- all of it is in the buffer. Transfer complete comes when a read's data is all in the memory (by the register:
-- all read by the software), when a write's last block has left the card's busy, and after an answer with busy when
-- the busy ends.
--
-- Not served, and for the driver's glue to know (EMMC_HOST_PLAN.md): the automatic CMD12 and CMD23, SDMA, the
-- controller's own tuning (execute tuning), block sizes that are not multiples of 4, block gaps, suspend, card
-- detection (the card is there), the presets.
entity emmc_sdhci is
    generic(
        g_fifo_address_bits : positive := 11;    -- the buffer: 2**g_fifo_address_bits words of 32 bits
        g_hold_margin       : positive := 64     -- a read holds the card's clock with fewer words than this free
    );
    port(
        clock     : in std_logic;

        -- emmc_host_pkg's records
        bus_in    : in emmc_bus_in_record := emmc_bus_in_init;
        bus_out   : out emmc_bus_out_record;
        interrupt : out std_logic;

        -- the system's reset: every register as after configuration, so the card's pins go back to the other
        -- host (the vendor register's bit 24) whatever the software had set when the system was reset
        reset       : in boolean := false;
        clock_in    : out emmc_clock_in_record;
        strobes     : in emmc_clock_strobes_record;
        pins_in     : in emmc_pins_in_record;             -- the lines' levels, for the present state
        command_in  : out emmc_command_in_record;
        command_out : in emmc_command_out_record;
        write_in    : out emmc_data_out_in_record;
        write_out   : in emmc_data_out_out_record;
        read_in     : out emmc_data_in_in_record;
        read_out    : in emmc_data_in_out_record;
        adma_in     : out emmc_adma_in_record;
        adma_out    : in emmc_adma_out_record;
        -- the strobe's pin as its probe clock's edges found it high: counts of the rising edges (15..0) and of
        -- the falling ones (31..16), free running, in the probe clock's domain (read at 10C)
        ds_counts   : in std_logic_vector(31 downto 0) := (others => '0');
        ds_window   : in std_logic_vector(23 downto 0) := (others => '0');   -- and by windows (read at 114)
        settings    : out emmc_settings_record
    );
end entity emmc_sdhci;

architecture rtl of emmc_sdhci is

    subtype word is std_logic_vector(31 downto 0);
    constant fifo_depth : positive := 2**g_fifo_address_bits;

    -- the capabilities: timeout clock 50 MHz, base clock 200 MHz, blocks of 512 bytes, 8 lines, ADMA2, high
    -- speed, 1.8 V; SDR50, SDR104 (HS200), and HS400 where Linux's sdhci looks for it (bit 31)
    constant capabilities   : word := x"042CC8B2";
    constant capabilities_1 : word := x"80000003";
    constant version        : word := x"00020000";     -- specification 3.00
    constant vendor_id      : word := x"654D4D43";

    -- the registers that are kept as written
    signal reg00, reg04, reg08, reg0c : word := (others => '0');
    signal reg28 : word := (others => '0');
    signal reg2c : word := (others => '0');
    signal int_status, int_enable, int_signal : word := (others => '0');
    signal reg3c : word := (others => '0');
    signal reg58 : word := (others => '0');
    signal reg100 : word := x"00010003";
    signal reg104 : word := x"00000600";
    signal phase_load   : boolean := false;
    signal reg110       : std_logic_vector(2 downto 0) := "000";    -- the probe's phase
    signal probe_load   : boolean := false;
    signal response : std_logic_vector(127 downto 0) := (others => '0');
    signal adma_error : std_logic_vector(2 downto 0) := "000";

    -- interrupt status bits
    constant int_command_complete  : natural := 0;
    constant int_transfer_complete : natural := 1;
    constant int_buffer_write      : natural := 4;
    constant int_buffer_read       : natural := 5;
    constant int_command_timeout   : natural := 16;
    constant int_command_crc       : natural := 17;
    constant int_command_end_bit   : natural := 18;
    constant int_command_index     : natural := 19;
    constant int_data_timeout      : natural := 20;
    constant int_data_crc          : natural := 21;
    constant int_data_end_bit      : natural := 22;
    constant int_adma              : natural := 25;

    -- the transfer under way
    signal transfer_active : boolean := false;
    signal is_read      : boolean := false;
    signal uses_dma     : boolean := false;
    signal block_words  : natural range 1 to max_block_words / 2 := 128;   -- of 32 bits
    signal blocks_left  : unsigned(15 downto 0) := (others => '0');   -- on the card's side
    signal card_done    : boolean := false;                     -- a read's last block is in
    signal dma_done     : boolean := false;
    signal busy_pending : boolean := false;                     -- an answer with busy, the busy not ended
    type write_states is (write_idle, write_answer, write_data, write_block);
    signal write_state  : write_states := write_idle;
    signal card_runs    : boolean := true;
    -- the hold test's clocks: a shift register that does not repeat in 127, so that no other latency reads right
    signal hold_phase   : std_logic_vector(6 downto 0) := "1010101";

    -- the buffer register's blocks
    signal pio_active   : boolean := false;
    signal pio_blocks   : unsigned(15 downto 0) := (others => '0');   -- still to open
    signal pio_left     : natural range 0 to max_block_words / 2 := 0;   -- words of the open block

    -- 16 bit words to and from the bus parts
    signal read_half    : std_logic_vector(15 downto 0) := (others => '0');
    signal have_half    : boolean := false;
    signal rx_push      : boolean := false;
    signal rx_word      : word := (others => '0');
    signal second_half  : boolean := false;

    signal timer        : unsigned(30 downto 0) := (others => '0');

    -- pulses to the parts
    signal command_start, command_reset : boolean := false;
    signal command_index : natural range 0 to 63 := 0;
    signal command_response : emmc_response_type := no_response;
    signal check_crc, check_index : boolean := false;
    signal read_start, read_reset, write_start, write_reset : boolean := false;
    signal adma_start, adma_stop : boolean := false;
    signal fifo_flush   : boolean := false;

    -- the buffer
    signal fifo_write, fifo_read, fifo_valid : boolean;
    signal fifo_write_data, fifo_read_data : word;
    signal fifo_count : natural range 0 to fifo_depth;

    signal pio_push, pio_pop, tx_pop, dma_take, dma_give : boolean;
    signal tx_valid : boolean;
    signal tx_data  : std_logic_vector(15 downto 0);
    signal width    : emmc_bus_width;
    signal hs400    : boolean;
    signal rdata    : word := (others => '0');

    function merge(old, data : word; strb : std_logic_vector(3 downto 0)) return word is
        variable v : word := old;
    begin
        for b in 0 to 3 loop
            if strb(b) = '1' then
                v(8*b+7 downto 8*b) := data(8*b+7 downto 8*b);
            end if;
        end loop;
        return v;
    end function;

    function to_bit(b : boolean) return std_logic is
    begin
        if b then return '1'; end if;
        return '0';
    end function;

begin

    u_fifo : entity work.emmc_fifo
    generic map(g_address_bits => g_fifo_address_bits)
    port map(clock => clock, flush => fifo_flush, write => fifo_write, write_data => fifo_write_data,
             read => fifo_read, read_data => fifo_read_data, read_valid => fifo_valid, count => fifo_count);

    -- the buffer's two sides, by the transfer's direction and its way to the system
    pio_push <= bus_in.write and bus_in.address(9 downto 2) = x"08" and pio_active and not is_read and pio_left /= 0;
    pio_pop  <= bus_in.read and bus_in.address(9 downto 2) = x"08" and pio_active and is_read and pio_left /= 0;
    dma_give <= adma_out.word_out_valid;
    dma_take <= uses_dma and is_read and fifo_valid and adma_out.word_in_ready;
    tx_valid <= fifo_valid and write_state = write_block;
    tx_pop   <= tx_valid and write_out.data_ready and second_half;

    fifo_write      <= rx_push or dma_give or pio_push;
    fifo_write_data <= rx_word when rx_push else adma_out.word_out when dma_give else bus_in.wdata;
    fifo_read       <= dma_take or pio_pop or tx_pop;

    width <= eight_lines when reg28(5) = '1' else four_lines when reg28(1) = '1' else one_line;
    hs400 <= reg3c(18 downto 16) = "101";

    clock_in <= (enable => reg2c(2) = '1' and reg2c(0) = '1', run => card_runs,
                 half_period => to_integer(unsigned(std_logic_vector'(reg2c(7 downto 6) & reg2c(15 downto 8)))));

    command_in <= (start => command_start, index => command_index, argument => reg08, response => command_response,
                   check_crc => check_crc, check_index => check_index, reset => command_reset);

    read_in <= (start => read_start, more => blocks_left > 1, width => width, ddr => hs400,
                words => 2 * block_words, reset => read_reset);

    write_in <= (start => write_start, width => width, ddr => hs400, words => 2 * block_words,
                 data => tx_data, data_valid => tx_valid, reset => write_reset);
    tx_data <= fifo_read_data(31 downto 16) when second_half else fifo_read_data(15 downto 0);

    adma_in <= (start => adma_start, to_memory => is_read, table_address => reg58, stop => adma_stop,
                word_in => fifo_read_data, word_in_valid => uses_dma and is_read and fifo_valid,
                word_out_ready => uses_dma and not is_read and transfer_active and fifo_count < fifo_depth - 2);

    settings <= (rx_latency => to_integer(unsigned(reg100(3 downto 0))), hs400 => hs400,
                 rst_n => reg100(16), owns_pins => reg100(24) = '1', rx_phase => reg104(2 downto 0), clock_shift => reg104(10 downto 8),
                 phase_load => phase_load, probe_phase => reg110, probe_load => probe_load, rx_falling => reg104(3) = '1', rx_capture_falling => reg104(4) = '1');

    interrupt <= '1' when (int_status and int_signal) /= x"00000000" else '0';
    bus_out   <= (rdata => rdata);

    process(clock)
        variable raise   : word;
        variable written : word;
        variable address : std_logic_vector(9 downto 2);
        variable abort   : boolean;
        variable blocks  : unsigned(15 downto 0);
        variable waiting : boolean;
        variable present : word;
        variable any_error : boolean;
        variable size_words : natural range 0 to 1023;
    begin
        if rising_edge(clock) then
            raise := (others => '0');
            abort := false;
            command_start <= false;
            command_reset <= false;
            read_start    <= false;
            read_reset    <= false;
            write_start   <= false;
            write_reset   <= false;
            adma_start    <= false;
            adma_stop     <= false;
            fifo_flush    <= false;
            rx_push       <= false;
            phase_load    <= false;
            probe_load    <= false;
            address := std_logic_vector(bus_in.address(9 downto 2));

            ----------------------------------------------------------------
            -- from the card: 16 bit words into the buffer's 32, the blocks' ends
            if read_out.data_valid then
                if have_half then
                    rx_word <= read_out.data & read_half;
                    rx_push <= true;
                else
                    read_half <= read_out.data;
                end if;
                have_half <= not have_half;
            end if;

            if read_out.done and transfer_active and is_read then
                if read_out.crc_error or read_out.end_bit_error then
                    raise(int_data_crc)     := to_bit(read_out.crc_error);
                    raise(int_data_end_bit) := to_bit(read_out.end_bit_error and not read_out.crc_error);
                    abort := true;
                else
                    reg04(31 downto 16) <= std_logic_vector(unsigned(reg04(31 downto 16)) - 1);
                    blocks_left         <= blocks_left - 1;
                    if blocks_left = 1 then
                        card_done <= true;
                    end if;
                end if;
            end if;

            -- to the card: the buffer's words in halves
            if tx_valid and write_out.data_ready then
                second_half <= not second_half;
            end if;

            ----------------------------------------------------------------
            -- the command's answer
            if command_out.done then
                response <= x"00" & command_out.response;
                any_error := command_out.timeout or command_out.crc_error or command_out.end_bit_error
                             or command_out.index_error;
                raise(int_command_timeout) := to_bit(command_out.timeout);
                raise(int_command_crc)     := to_bit(command_out.crc_error);
                raise(int_command_end_bit) := to_bit(command_out.end_bit_error);
                raise(int_command_index)   := to_bit(command_out.index_error);
                if any_error then
                    abort := transfer_active;
                else
                    raise(int_command_complete) := '1';
                    busy_pending <= command_response = short_response_busy;
                    if write_state = write_answer then
                        write_state <= write_data;
                    end if;
                end if;
            end if;

            if busy_pending and command_out.busy_done then
                busy_pending <= false;
                raise(int_transfer_complete) := '1';
            end if;

            ----------------------------------------------------------------
            -- a write's blocks: each when all of it is in the buffer
            CASE write_state is
                WHEN write_idle | write_answer =>
                    null;

                WHEN write_data =>
                    if fifo_count >= block_words then
                        write_start <= true;
                        second_half <= false;
                        write_state <= write_block;
                    elsif uses_dma and dma_done then
                        -- the table has given less than the blocks need
                        adma_error <= "111";
                        raise(int_adma) := '1';
                        abort := true;
                    end if;

                WHEN write_block =>
                    if write_out.done then
                        if write_out.no_status then
                            raise(int_data_timeout) := '1';
                            abort := true;
                        elsif write_out.status_error then
                            raise(int_data_crc) := '1';
                            abort := true;
                        else
                            reg04(31 downto 16) <= std_logic_vector(unsigned(reg04(31 downto 16)) - 1);
                            blocks_left         <= blocks_left - 1;
                            if blocks_left = 1 then
                                raise(int_transfer_complete) := '1';
                                transfer_active <= false;
                                write_state     <= write_idle;
                            else
                                write_state <= write_data;
                            end if;
                        end if;
                    end if;
            end CASE;

            ----------------------------------------------------------------
            -- ADMA2's end, and a read's
            if adma_out.done and uses_dma and transfer_active then
                if adma_out.failed then
                    adma_error <= '0' & adma_out.error_state;
                    raise(int_adma) := '1';
                    abort := true;
                else
                    dma_done <= true;
                end if;
            end if;

            if transfer_active and is_read then
                if uses_dma then
                    if card_done and dma_done and fifo_count = 0 then
                        raise(int_transfer_complete) := '1';
                        transfer_active <= false;
                    elsif (dma_done and fifo_count /= 0)
                          or (card_done and fifo_count = 0 and adma_out.word_in_ready) then
                        -- the table and the blocks are not of a length: data after the table's end, or the
                        -- table wanting more when the last block is in
                        adma_error <= "111";
                        raise(int_adma) := '1';
                        abort := true;
                    end if;
                elsif card_done and pio_blocks = 0 and pio_left = 0 then
                    -- by the buffer register: when the software has taken the last word (U-Boot's sdhci stops
                    -- reading at transfer complete)
                    raise(int_transfer_complete) := '1';
                    transfer_active <= false;
                end if;
            end if;

            -- a read holds the card's clock while the buffer has little room
            hold_phase <= hold_phase(5 downto 0) & (hold_phase(6) xor hold_phase(5));
            card_runs  <= not (transfer_active and is_read and not card_done
                               and (fifo_count > fifo_depth - g_hold_margin
                                    or (reg100(12) = '1' and hold_phase(1 downto 0) = "00")));

            ----------------------------------------------------------------
            -- the buffer register's blocks: one opened when it is all there, or has all its room
            if pio_active and pio_left = 0 and pio_blocks /= 0 then
                if is_read then
                    if fifo_count >= block_words then
                        pio_left   <= block_words;
                        pio_blocks <= pio_blocks - 1;
                        raise(int_buffer_read) := '1';
                    end if;
                elsif transfer_active and fifo_depth - fifo_count >= block_words then
                    pio_left   <= block_words;
                    pio_blocks <= pio_blocks - 1;
                    raise(int_buffer_write) := '1';
                end if;
            end if;
            if pio_push or pio_pop then
                pio_left <= pio_left - 1;
            end if;

            ----------------------------------------------------------------
            -- the data's time limit: the timeout register's n gives 2**(13 + n) periods of the 50 MHz the
            -- capabilities tell of
            waiting := (transfer_active and is_read and not card_done and not read_out.is_receiving and card_runs)
                       or (write_state = write_block and write_out.card_is_busy) or busy_pending;
            if not waiting then
                timer <= (others => '0');
            elsif timer(15 + to_integer(unsigned(reg2c(19 downto 16)))) = '1' then
                timer <= (others => '0');
                raise(int_data_timeout) := '1';
                busy_pending <= false;
                abort := true;
            else
                timer <= timer + 1;
            end if;

            ----------------------------------------------------------------
            -- the software's writes
            if bus_in.write then
                CASE address is
                    WHEN x"00" => reg00 <= merge(reg00, bus_in.wdata, bus_in.wstrb);
                    WHEN x"01" => reg04 <= merge(reg04, bus_in.wdata, bus_in.wstrb);
                    WHEN x"02" => reg08 <= merge(reg08, bus_in.wdata, bus_in.wstrb);

                    WHEN x"03" =>
                        written := merge(reg0c, bus_in.wdata, bus_in.wstrb);
                        reg0c   <= written;
                        -- the command's top byte sends it
                        if bus_in.wstrb(3) = '1' and not command_out.is_busy then
                            command_start <= true;
                            command_index <= to_integer(unsigned(written(29 downto 24)));
                            check_crc     <= written(19) = '1';
                            check_index   <= written(20) = '1';
                            case written(17 downto 16) is
                                when "00"   => command_response <= no_response;
                                when "01"   => command_response <= long_response;
                                when "10"   => command_response <= short_response;
                                when others => command_response <= short_response_busy;
                            end case;
                            if written(23 downto 22) = "11" then
                                abort := transfer_active;        -- an abort command ends the data
                            end if;
                            if written(5) = '1' then
                                blocks := unsigned(reg04(31 downto 16));
                            else
                                blocks := to_unsigned(1, 16);
                            end if;
                            size_words := to_integer(unsigned(reg04(11 downto 2)));
                            if size_words > max_block_words / 2 then
                                size_words := max_block_words / 2;
                            end if;
                            if written(21) = '1' and blocks /= 0 and size_words /= 0 then
                                -- with data
                                abort           := false;
                                transfer_active <= true;
                                is_read         <= written(4) = '1';
                                uses_dma        <= written(0) = '1' and reg28(4 downto 3) = "10";
                                block_words     <= size_words;
                                blocks_left     <= blocks;
                                card_done       <= false;
                                dma_done        <= false;
                                have_half       <= false;
                                second_half     <= false;
                                fifo_flush      <= true;
                                pio_active      <= not (written(0) = '1' and reg28(4 downto 3) = "10");
                                pio_blocks      <= blocks;
                                pio_left        <= 0;
                                adma_error      <= "000";
                                read_start      <= written(4) = '1';
                                adma_start      <= written(0) = '1' and reg28(4 downto 3) = "10";
                                if written(4) = '1' then
                                    write_state <= write_idle;
                                else
                                    write_state <= write_answer;
                                end if;
                            end if;
                        end if;

                    WHEN x"0A" => reg28 <= merge(reg28, bus_in.wdata, bus_in.wstrb);

                    WHEN x"0B" =>
                        written := merge(reg2c, bus_in.wdata, bus_in.wstrb);
                        reg2c   <= x"00" & written(23 downto 0);
                        if bus_in.wstrb(3) = '1' then
                            -- software reset: of the command's side, of the data's, of all
                            if written(25) = '1' or written(24) = '1' then
                                command_reset  <= true;
                                busy_pending  <= false;
                            end if;
                            if written(26) = '1' or written(24) = '1' then
                                abort := true;
                                pio_active <= false;
                            end if;
                            if written(24) = '1' then
                                reg00 <= (others => '0');  reg04 <= (others => '0');  reg08 <= (others => '0');
                                reg0c <= (others => '0');  reg28 <= (others => '0');  reg2c <= (others => '0');
                                reg3c <= (others => '0');  reg58 <= (others => '0');
                                int_enable <= (others => '0');
                                int_signal <= (others => '0');
                                int_status <= (others => '0');
                                raise := (others => '0');
                            end if;
                        end if;

                    WHEN x"0C" => null;        -- the status: below
                    WHEN x"0D" => int_enable <= merge(int_enable, bus_in.wdata, bus_in.wstrb);
                    WHEN x"0E" => int_signal <= merge(int_signal, bus_in.wdata, bus_in.wstrb);
                    WHEN x"0F" => reg3c(31 downto 16) <= merge(reg3c, bus_in.wdata, bus_in.wstrb)(31 downto 16);
                    WHEN x"16" => reg58 <= merge(reg58, bus_in.wdata, bus_in.wstrb);
                    WHEN x"40" => reg100 <= merge(reg100, bus_in.wdata, bus_in.wstrb);
                    WHEN x"41" => reg104 <= merge(reg104, bus_in.wdata, bus_in.wstrb);
                                  phase_load <= true;
                    WHEN x"44" =>
                        if bus_in.wstrb(0) = '1' then
                            reg110     <= bus_in.wdata(2 downto 0);
                            probe_load <= true;
                        end if;
                    WHEN others => null;
                end CASE;
            end if;

            -- the interrupt status: a 1 written clears, what has come is set where it is enabled
            if not (bus_in.write and address = x"0B" and bus_in.wstrb(3) = '1' and bus_in.wdata(24) = '1') then
                written := int_status;
                if bus_in.write and address = x"0C" then
                    written := int_status and not merge(x"00000000", bus_in.wdata, bus_in.wstrb);
                end if;
                int_status <= written or (raise and int_enable);
            end if;

            ----------------------------------------------------------------
            -- the system's reset
            if reset then
                abort := true;
                command_reset  <= true;
                busy_pending   <= false;
                pio_active     <= false;
                reg00 <= (others => '0');  reg04 <= (others => '0');  reg08 <= (others => '0');
                reg0c <= (others => '0');  reg28 <= (others => '0');  reg2c <= (others => '0');
                reg3c <= (others => '0');  reg58 <= (others => '0');
                int_enable <= (others => '0');
                int_signal <= (others => '0');
                int_status <= (others => '0');
                reg100 <= x"00010003";
                reg104 <= x"00000600";
                reg110 <= "000";
            end if;

            ----------------------------------------------------------------
            -- a transfer given up: the parts stopped, the buffer emptied
            if abort then
                transfer_active <= false;
                write_state     <= write_idle;
                card_done       <= false;
                read_reset      <= true;
                write_reset     <= true;
                adma_stop       <= true;
                fifo_flush      <= true;
                pio_left        <= 0;
                pio_blocks      <= (others => '0');
            end if;

            ----------------------------------------------------------------
            -- the software's reads, answered on the next clock
            present := (others => '0');
            present(0)  := to_bit(command_out.is_busy);
            present(1)  := to_bit(transfer_active or busy_pending or adma_out.is_busy or write_out.is_busy);
            present(2)  := present(1);
            present(8)  := to_bit(transfer_active and not is_read);
            present(9)  := to_bit(transfer_active and is_read);
            present(10) := to_bit(pio_active and not is_read and pio_left /= 0);
            present(11) := to_bit(pio_active and is_read and pio_left /= 0);
            present(19 downto 16) := "1111";         -- a card is there and may be written
            present(23 downto 20) := pins_in.dat(3 downto 0);
            present(24) := pins_in.cmd;

            CASE address is
                WHEN x"00" => rdata <= reg00;
                WHEN x"01" => rdata <= reg04;
                WHEN x"02" => rdata <= reg08;
                WHEN x"03" => rdata <= reg0c;
                WHEN x"04" => rdata <= response(31 downto 0);
                WHEN x"05" => rdata <= response(63 downto 32);
                WHEN x"06" => rdata <= response(95 downto 64);
                WHEN x"07" => rdata <= response(127 downto 96);
                WHEN x"08" => rdata <= fifo_read_data;
                WHEN x"09" => rdata <= present;
                WHEN x"0A" => rdata <= reg28;
                WHEN x"0B" => rdata <= reg2c;
                              rdata(1) <= reg2c(0);                 -- the internal clock is stable at once
                WHEN x"0C" => rdata <= int_status;
                              rdata(15) <= to_bit(int_status(31 downto 16) /= x"0000");
                WHEN x"0D" => rdata <= int_enable;
                WHEN x"0E" => rdata <= int_signal;
                WHEN x"0F" => rdata <= reg3c;
                WHEN x"10" => rdata <= capabilities;
                WHEN x"11" => rdata <= capabilities_1;
                WHEN x"15" => rdata <= x"0000000" & '0' & adma_error;
                WHEN x"16" => rdata <= reg58;
                WHEN x"3F" => rdata <= version;
                WHEN x"40" => rdata <= reg100;
                WHEN x"41" => rdata <= reg104;
                WHEN x"44" => rdata <= x"0000000" & '0' & reg110;
                WHEN x"45" => rdata <= x"00" & ds_window;
                WHEN x"42" => rdata <= vendor_id;
                WHEN x"43" => rdata <= ds_counts;
                WHEN others => rdata <= (others => '0');
            end CASE;
        end if;
    end process;

end architecture rtl;
