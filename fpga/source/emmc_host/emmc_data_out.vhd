library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- A block of data to the card: on 1, 4 or 8 lines a bit a line a clock of the card, or (ddr, HS400) on 8 lines a
-- byte on each edge of the card's clock.
--
-- On the lines, after two clocks of the card (its due after the write command's answer): a start bit (0), the block's bytes (the high bits first: a byte a clock on 8 lines, its high
-- half first on 4, bit 7 first on DAT0 alone), a CRC16 of each line's own bits, an end bit (1). The lines used
-- are driven from the start bit to a clock after the end bit's rising edge, the others never.
--
-- With ddr a word goes out a clock, its first byte for the clock's rising edge and its second for the falling
-- one. Each line then has two CRC16s, of its rising edge bits and of its falling edge bits, sent a bit of each a
-- clock; the start and the end bit last a clock. The pin's two halves carry the two bytes, the card's clock a
-- quarter period behind them.
--
-- The words come by valid and ready (data_valid, data_ready): the first must wait at the start, and each next
-- one be there when its turn comes: a block is started when all of it is at hand. A word that is not there is
-- sent as ones and told (underrun).
--
-- After the block the card answers on DAT0: the CRC status (start 0, three bits, end 1: 010 when the block's
-- CRC was right), read from samples (emmc_sampler's, or in HS400 emmc_strobe_in's: the card sends it with the
-- strobe), and then busy (0) for as long as it programs, read from level_samples (emmc_sampler's always: busy
-- has no strobe). done comes when DAT0 is high again. A status that never starts ends the block there
-- (no_status).
entity emmc_data_out is
    port(
        clock : in std_logic;

        -- emmc_host_pkg's records
        strobes       : in emmc_clock_strobes_record;
        samples       : in emmc_samples_record;
        level_samples : in emmc_samples_record;
        data_in       : in emmc_data_out_in_record := emmc_data_out_in_init;
        data_out      : out emmc_data_out_out_record;
        pins          : out emmc_dat_pins_record
    );
end entity emmc_data_out;

architecture rtl of emmc_data_out is

    type states is (idle, starting, sending, crc_bits, end_bit, releasing, status_wait, status, status_end,
                    settling, busy_wait);
    signal state : states := idle;

    signal width       : emmc_bus_width := one_line;
    signal ddr         : boolean := false;
    signal word        : std_logic_vector(15 downto 0) := (others => '1');   -- the next word, waiting
    signal have_word   : boolean := false;
    signal to_fetch    : natural range 0 to max_block_words := 0;   -- words not yet taken from data
    signal words_left  : natural range 0 to max_block_words := 0;   -- words not yet in the shift register
    signal shift       : std_logic_vector(15 downto 0) := (others => '1');   -- the bus's order, the next bit left
    signal symbols_left : natural range 0 to 15 := 0;               -- of the shift register's word
    signal crcs        : crc16_array := (others => crc16_init);     -- with ddr: of the rising edges' bits
    signal crcs_late   : crc16_array := (others => crc16_init);     -- and of the falling edges'
    signal crc_count   : natural range 0 to 15 := 0;
    signal gap_count   : natural range 0 to write_gap_clocks := 0;

    signal lines       : std_logic_vector(7 downto 0) := (others => '1');   -- the pins' second halves
    signal lines_before : std_logic_vector(7 downto 0) := (others => '1');  -- and their first
    signal oe          : std_logic_vector(7 downto 0) := (others => '0');

    signal waited      : natural range 0 to crc_status_timeout_clocks := 0;
    signal status_bits : std_logic_vector(2 downto 0) := "000";
    signal status_count : natural range 0 to 3 := 0;
    signal settled     : natural range 0 to busy_settle_samples := 0;

    signal ready : boolean;
    signal done, status_error, no_status, underrun : boolean := false;

begin

    -- a word is taken whenever the waiting place is free and the block has words to come
    ready <= (state = starting or state = sending) and not have_word and to_fetch > 0;

    data_out <= (is_busy => state /= idle, data_ready => ready, done => done, status_error => status_error,
                 no_status => no_status, underrun => underrun,
                 strobe_wanted => ddr and state /= idle and state /= settling and state /= busy_wait,
                 card_is_busy => state = busy_wait);
    pins     <= (dat_hi => lines_before, dat_lo => lines, dat_oe => oe);

    process(clock)
        variable accepted : boolean;
        variable v        : std_logic_vector(15 downto 0);
        variable symbol   : std_logic_vector(7 downto 0);
        variable per_word : natural range 1 to 16;

        -- the CRCs' next bits on the lines
        procedure send_crc_bits is
        begin
            for i in 0 to 7 loop
                if ddr then
                    lines_before(i) <= crcs(i)(15);
                    lines(i)        <= crcs_late(i)(15);
                    crcs_late(i)    <= crcs_late(i)(14 downto 0) & '0';
                else
                    lines(i) <= crcs(i)(15) or not oe(i);
                end if;
                crcs(i) <= crcs(i)(14 downto 0) & '0';
            end loop;
        end procedure;
    begin
        if rising_edge(clock) then
            done <= false;
            -- a bit a clock: a line changes half a clock after the pin's register does, so its first half is
            -- the bit before. With two bytes a clock both halves are loaded together, below.
            if not ddr or state = idle then
                lines_before <= lines;
            end if;
            accepted := ready and data_in.data_valid;
            if accepted then
                to_fetch <= to_fetch - 1;
            end if;

            CASE state is
                WHEN idle =>
                    if data_in.start then
                        width        <= data_in.width;
                        ddr          <= data_in.ddr;
                        to_fetch     <= data_in.words;
                        words_left   <= data_in.words;
                        symbols_left <= 0;
                        have_word    <= false;
                        crcs         <= (others => crc16_init);
                        crcs_late    <= (others => crc16_init);
                        status_error <= false;
                        no_status    <= false;
                        underrun     <= false;
                        gap_count    <= 0;
                        state        <= starting;
                    end if;

                WHEN starting =>
                    -- the start bit goes on the lines used as every bit after it: as the card's clock falls, and
                    -- after write_gap_clocks of the card's clock
                    if strobes.tx_shift and gap_count < write_gap_clocks then
                        gap_count <= gap_count + 1;
                    elsif strobes.tx_shift then
                        if ddr then
                            oe           <= (others => '1');
                            lines        <= (others => '0');
                            lines_before <= (others => '0');
                        else
                            oe    <= line_mask(width);
                            lines <= not line_mask(width);
                        end if;
                        state <= sending;
                    end if;
                    if accepted then
                        word      <= data_in.data;
                        have_word <= true;
                    end if;

                WHEN sending =>
                    if strobes.tx_shift and symbols_left = 0 and words_left = 0 then
                        -- the block is out: the CRCs' first bits
                        send_crc_bits;
                        crc_count <= 15;
                        state     <= crc_bits;
                    elsif strobes.tx_shift then
                        if symbols_left /= 0 then
                            v := shift;
                            symbols_left <= symbols_left - 1;
                            if accepted then
                                word      <= data_in.data;
                                have_word <= true;
                            end if;
                        else
                            -- a new word: the one waiting, or the one arriving now
                            if have_word then
                                v := word(7 downto 0) & word(15 downto 8);
                                have_word <= false;
                            elsif accepted then
                                v := data_in.data(7 downto 0) & data_in.data(15 downto 8);
                            else
                                v := (others => '1');
                                underrun <= true;
                            end if;
                            words_left <= words_left - 1;
                            if ddr then
                                per_word := 1;
                            else
                                per_word := 16 / lines_of(width);
                            end if;
                            symbols_left <= per_word - 1;
                        end if;
                        if ddr then
                            -- the word's two bytes on the clock's two edges
                            lines_before <= v(15 downto 8);
                            lines        <= v(7 downto 0);
                            for i in 0 to 7 loop
                                crcs(i)      <= crc16_next(crcs(i), v(8 + i));
                                crcs_late(i) <= crc16_next(crcs_late(i), v(i));
                            end loop;
                        else
                            symbol := (others => '1');
                            case width is
                                when eight_lines => symbol := v(15 downto 8);
                                                    shift  <= v(7 downto 0) & x"FF";
                                when four_lines  => symbol(3 downto 0) := v(15 downto 12);
                                                    shift  <= v(11 downto 0) & x"F";
                                when one_line    => symbol(0) := v(15);
                                                    shift  <= v(14 downto 0) & '1';
                            end case;
                            lines <= symbol;
                            for i in 0 to 7 loop
                                crcs(i) <= crc16_next(crcs(i), symbol(i));
                            end loop;
                        end if;
                    elsif accepted then
                        word      <= data_in.data;
                        have_word <= true;
                    end if;

                WHEN crc_bits =>
                    if strobes.tx_shift then
                        if crc_count /= 0 then
                            send_crc_bits;
                            crc_count <= crc_count - 1;
                        else
                            lines <= (others => '1');            -- the end bit
                            if ddr then
                                lines_before <= (others => '1');
                            end if;
                            state <= end_bit;
                        end if;
                    end if;

                WHEN end_bit =>
                    -- a bit a clock: the end bit's rising edge comes with the next shift. Two bytes a clock: it
                    -- came with the shift that loaded it.
                    if strobes.tx_shift or ddr then
                        state <= releasing;
                    end if;

                WHEN releasing =>
                    oe     <= (others => '0');
                    waited <= 0;
                    state  <= status_wait;

                WHEN status_wait =>
                    if samples.valid and samples.dat(0) = '0' then
                        status_count <= 0;
                        state        <= status;
                    elsif strobes.rise then
                        if waited < crc_status_timeout_clocks - 1 then
                            waited <= waited + 1;
                        else
                            no_status <= true;
                            done      <= true;
                            state     <= idle;
                        end if;
                    end if;

                WHEN status =>
                    if samples.valid then
                        status_bits <= status_bits(1 downto 0) & samples.dat(0);
                        if status_count < 2 then
                            status_count <= status_count + 1;
                        else
                            state <= status_end;
                        end if;
                    end if;

                WHEN status_end =>
                    if samples.valid then                        -- the status's end bit
                        status_error <= status_bits /= "010";
                        settled      <= 0;
                        if ddr then
                            state <= settling;
                        else
                            state <= busy_wait;
                        end if;
                    end if;

                WHEN settling =>
                    -- the status came by the strobe: the lines' own samples are behind it
                    if level_samples.valid then
                        if settled < busy_settle_samples - 1 then
                            settled <= settled + 1;
                        else
                            state <= busy_wait;
                        end if;
                    end if;

                WHEN busy_wait =>
                    if level_samples.valid and level_samples.dat(0) = '1' then
                        done  <= true;
                        state <= idle;
                    end if;
            end CASE;

            if data_in.reset then
                state     <= idle;
                oe        <= (others => '0');
                lines     <= (others => '1');
                have_word <= false;
            end if;
        end if;
    end process;

end architecture rtl;
