library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- A block of data from the card on 1, 4 or 8 lines, a bit a line a clock of the card: the clocked path (legacy,
-- high speed, HS200), read from emmc_sampler's samples.
--
-- After start the block's start bit is awaited on DAT0 (for as long as it takes: the time limit is the user's,
-- with reset). Then the bytes (the high bits first, as emmc_data_out sends them), a CRC16 a line and the end
-- bit. Each CRC is checked by running it over its line's bits and the CRC that follows them. With more set at a
-- block's end bit the next block is awaited at once: the card may start it two clocks later.
--
-- The words go out as they fill, one clock's data_valid each: there is no way to hold them, the card's clock is
-- what holds the card (emmc_clock's run).
entity emmc_data_in is
    port(
        clock : in std_logic;

        -- emmc_host_pkg's records
        samples  : in emmc_samples_record;
        data_in  : in emmc_data_in_in_record := emmc_data_in_in_init;
        data_out : out emmc_data_in_out_record
    );
end entity emmc_data_in;

architecture rtl of emmc_data_in is

    type states is (idle, hunting, receiving, crc_bits, end_bit);
    signal state : states := idle;

    signal width        : emmc_bus_width := one_line;
    signal words_left   : natural range 0 to max_block_words := 0;
    signal shift        : std_logic_vector(15 downto 0) := (others => '0');   -- the bus's order
    signal symbols_left : natural range 0 to 15 := 0;
    signal crcs         : crc16_array := (others => crc16_init);
    signal crc_count    : natural range 0 to 15 := 0;

    signal out_r : emmc_data_in_out_record := emmc_data_in_out_init;

begin

    data_out <= out_r;

    process(clock)
        variable v      : std_logic_vector(15 downto 0);
        variable next_crcs : crc16_array;
        variable wrong  : boolean;
        variable mask   : std_logic_vector(7 downto 0);
    begin
        if rising_edge(clock) then
            out_r.data_valid <= false;
            out_r.done       <= false;
            mask := line_mask(width);

            CASE state is
                WHEN idle =>
                    if data_in.start then
                        width      <= data_in.width;
                        words_left <= data_in.words;
                        out_r.crc_error     <= false;
                        out_r.end_bit_error <= false;
                        state <= hunting;
                    end if;

                WHEN hunting =>
                    if samples.valid and samples.dat(0) = '0' then
                        crcs         <= (others => crc16_init);
                        symbols_left <= 16 / lines_of(width) - 1;
                        state        <= receiving;
                    end if;

                WHEN receiving =>
                    if samples.valid then
                        case width is
                            when eight_lines => v := shift(7 downto 0) & samples.dat;
                            when four_lines  => v := shift(11 downto 0) & samples.dat(3 downto 0);
                            when one_line    => v := shift(14 downto 0) & samples.dat(0);
                        end case;
                        shift <= v;
                        for i in 0 to 7 loop
                            crcs(i) <= crc16_next(crcs(i), samples.dat(i));
                        end loop;
                        if symbols_left /= 0 then
                            symbols_left <= symbols_left - 1;
                        else
                            out_r.data       <= v(7 downto 0) & v(15 downto 8);
                            out_r.data_valid <= true;
                            symbols_left     <= 16 / lines_of(width) - 1;
                            if words_left > 1 then
                                words_left <= words_left - 1;
                            else
                                crc_count <= 15;
                                state     <= crc_bits;
                            end if;
                        end if;
                    end if;

                WHEN crc_bits =>
                    if samples.valid then
                        wrong := false;
                        for i in 0 to 7 loop
                            next_crcs(i) := crc16_next(crcs(i), samples.dat(i));
                            if mask(i) = '1' and next_crcs(i) /= crc16_init then
                                wrong := true;
                            end if;
                        end loop;
                        crcs <= next_crcs;
                        if crc_count /= 0 then
                            crc_count <= crc_count - 1;
                        else
                            out_r.crc_error <= wrong;
                            state           <= end_bit;
                        end if;
                    end if;

                WHEN end_bit =>
                    if samples.valid then
                        out_r.end_bit_error <= (samples.dat and mask) /= mask;
                        out_r.done          <= true;
                        if data_in.more then
                            words_left <= data_in.words;
                            state      <= hunting;     -- the next start bit may be two clocks away
                        else
                            state <= idle;
                        end if;
                    end if;
            end CASE;

            if data_in.reset then
                state <= idle;
            end if;

            out_r.is_busy      <= (state /= idle and not data_in.reset) or data_in.start;
            out_r.is_receiving <= state = receiving or state = crc_bits or state = end_bit;
        end if;
    end process;

end architecture rtl;
