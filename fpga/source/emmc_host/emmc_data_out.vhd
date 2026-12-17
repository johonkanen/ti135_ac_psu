library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- A block of data to the card, on 1, 4 or 8 lines, a bit a line a clock of the card.
--
-- On the lines: a start bit (0), the block's bytes (the high bits first: a byte a clock on 8 lines, its high
-- half first on 4, bit 7 first on DAT0 alone), a CRC16 of each line's own bits, an end bit (1). The lines used
-- are driven from the start bit to a clock after the end bit's rising edge, the others never.
--
-- The words come by valid and ready (data_valid, data_ready): the first must wait at the start, and each next
-- one be there when its turn comes: a block is started when all of it is at hand. A word that is not there is
-- sent as ones and told (underrun).
--
-- After the block the card answers on DAT0, read from emmc_sampler's samples: the CRC status (start 0, three
-- bits, end 1: 010 when the block's CRC was right) and then busy (0) for as long as it programs. done comes
-- when DAT0 is high again. A status that never starts ends the block there (no_status).
--
-- Not here yet: two bytes a clock (HS400's writes), and the CRC status as the strobe brings it.
entity emmc_data_out is
    port(
        clock : in std_logic;

        -- emmc_host_pkg's records
        strobes  : in emmc_clock_strobes_record;
        samples  : in emmc_samples_record;
        data_in  : in emmc_data_out_in_record := emmc_data_out_in_init;
        data_out : out emmc_data_out_out_record;
        pins     : out emmc_dat_pins_record
    );
end entity emmc_data_out;

architecture rtl of emmc_data_out is

    type states is (idle, starting, sending, crc_bits, end_bit, releasing, status_wait, status, status_end, busy_wait);
    signal state : states := idle;

    signal width       : emmc_bus_width := one_line;
    signal word        : std_logic_vector(15 downto 0) := (others => '1');   -- the next word, waiting
    signal have_word   : boolean := false;
    signal to_fetch    : natural range 0 to max_block_words := 0;   -- words not yet taken from data
    signal words_left  : natural range 0 to max_block_words := 0;   -- words not yet in the shift register
    signal shift       : std_logic_vector(15 downto 0) := (others => '1');   -- the bus's order, the next bit left
    signal symbols_left : natural range 0 to 15 := 0;               -- of the shift register's word
    signal crcs        : crc16_array := (others => crc16_init);
    signal crc_count   : natural range 0 to 15 := 0;

    signal lines       : std_logic_vector(7 downto 0) := (others => '1');   -- the pins' second halves
    signal lines_before : std_logic_vector(7 downto 0) := (others => '1');  -- and their first
    signal oe          : std_logic_vector(7 downto 0) := (others => '0');

    signal waited      : natural range 0 to crc_status_timeout_samples := 0;
    signal status_bits : std_logic_vector(2 downto 0) := "000";
    signal status_count : natural range 0 to 3 := 0;

    signal ready : boolean;
    signal done, status_error, no_status, underrun : boolean := false;

begin

    -- a word is taken whenever the waiting place is free and the block has words to come
    ready <= (state = starting or state = sending) and not have_word and to_fetch > 0;

    data_out <= (is_busy => state /= idle, data_ready => ready, done => done, status_error => status_error,
                 no_status => no_status, underrun => underrun, card_is_busy => state = busy_wait);
    pins     <= (dat_hi => lines_before, dat_lo => lines, dat_oe => oe);

    process(clock)
        variable accepted : boolean;
        variable v        : std_logic_vector(15 downto 0);
        variable symbol   : std_logic_vector(7 downto 0);
        variable per_word : natural range 1 to 16;
    begin
        if rising_edge(clock) then
            done         <= false;
            lines_before <= lines;
            accepted     := ready and data_in.data_valid;
            if accepted then
                to_fetch <= to_fetch - 1;
            end if;

            CASE state is
                WHEN idle =>
                    if data_in.start then
                        width        <= data_in.width;
                        to_fetch     <= data_in.words;
                        words_left   <= data_in.words;
                        symbols_left <= 0;
                        have_word    <= false;
                        crcs         <= (others => crc16_init);
                        status_error <= false;
                        no_status    <= false;
                        underrun     <= false;
                        state        <= starting;
                    end if;

                WHEN starting =>
                    -- the start bit goes on the lines used as every bit after it: as the card's clock falls
                    if strobes.tx_shift then
                        oe    <= line_mask(width);
                        lines <= not line_mask(width);
                        state <= sending;
                    end if;
                    if accepted then
                        word      <= data_in.data;
                        have_word <= true;
                    end if;

                WHEN sending =>
                    if strobes.tx_shift and symbols_left = 0 and words_left = 0 then
                        -- the block is out: the CRCs' first bits
                        for i in 0 to 7 loop
                            lines(i) <= crcs(i)(15) or not oe(i);
                            crcs(i)  <= crcs(i)(14 downto 0) & '0';
                        end loop;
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
                            per_word := 16 / lines_of(width);
                            symbols_left <= per_word - 1;
                        end if;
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
                    elsif accepted then
                        word      <= data_in.data;
                        have_word <= true;
                    end if;

                WHEN crc_bits =>
                    if strobes.tx_shift then
                        if crc_count /= 0 then
                            for i in 0 to 7 loop
                                lines(i) <= crcs(i)(15) or not oe(i);
                                crcs(i)  <= crcs(i)(14 downto 0) & '0';
                            end loop;
                            crc_count <= crc_count - 1;
                        else
                            lines <= (others => '1');            -- the end bit
                            state <= end_bit;
                        end if;
                    end if;

                WHEN end_bit =>
                    if strobes.tx_shift then
                        state <= releasing;                      -- the end bit's edge is out or on its way
                    end if;

                WHEN releasing =>
                    oe     <= (others => '0');
                    waited <= 0;
                    state  <= status_wait;

                WHEN status_wait =>
                    if samples.valid then
                        if samples.dat(0) = '0' then
                            status_count <= 0;
                            state        <= status;
                        elsif waited < crc_status_timeout_samples - 1 then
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
                        state        <= busy_wait;
                    end if;

                WHEN busy_wait =>
                    if samples.valid and samples.dat(0) = '1' then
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
