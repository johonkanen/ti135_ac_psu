library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- A command to the card and its answer.
--
-- The command's 48 bits: start 0, 1 (the host's), the index, the argument, CRC7, end 1. They go out on
-- emmc_clock's tx_shift, the start bit too, the line changing as the card's clock falls; the line is driven from
-- the start bit to a clock after the end bit's rising edge, then left to its pull-up and the card. The card's
-- clock has to run: a command waits for it.
--
-- The answer is read from samples (emmc_sampler's, or with the enhanced strobe emmc_strobe_in's): its start bit
-- awaited for response_timeout_clocks of the card's clock, then 48 or 136 bits in all. CRC7 covers a short answer from its start bit and a long one's 120 bits after the first
-- eight; both are checked by running the CRC over them and the CRC that follows (the register then ends at 0).
-- An answer with busy: after it DAT0 is awaited high, and busy_done tells.
--
-- is_busy stays for command_gap_clocks of the card's clock after the answer, the gap the card is owed before
-- the next command.
entity emmc_command is
    port(
        clock : in std_logic;

        -- emmc_host_pkg's records
        strobes     : in emmc_clock_strobes_record;
        samples     : in emmc_samples_record;          -- the answer's bits
        level_samples : in emmc_samples_record;        -- DAT0 for busy: emmc_sampler's, whatever brings the answer
        command_in  : in emmc_command_in_record := emmc_command_in_init;
        command_out : out emmc_command_out_record;
        pins        : out emmc_cmd_pins_record
    );
end entity emmc_command;

architecture rtl of emmc_command is

    type states is (idle, starting, sending, releasing, waiting, receiving, gap);
    signal state : states := idle;

    signal shift     : std_logic_vector(38 downto 0) := (others => '1');   -- the command after its start bit
    signal sent      : natural range 0 to 48 := 0;
    signal crc       : crc7_type := crc7_init;
    signal tx_bit    : std_logic := '1';    -- the pin's second half
    signal tx_before : std_logic := '1';    -- and its first: the bit a clock ago
    signal oe        : std_logic := '0';

    signal response_kind : emmc_response_type := no_response;
    signal check_crc, check_index : boolean := false;
    signal index     : natural range 0 to 63 := 0;

    signal waited    : natural range 0 to response_timeout_clocks := 0;
    signal received  : natural range 0 to 136 := 0;
    signal rx        : std_logic_vector(127 downto 0) := (others => '0');
    signal gap_count : natural range 0 to command_gap_clocks := 0;

    signal out_r : emmc_command_out_record := emmc_command_out_init;

begin

    command_out <= out_r;
    pins        <= (cmd_hi => tx_before, cmd_lo => tx_bit, cmd_oe => oe);

    process(clock)
        variable total : natural range 0 to 136;
        variable bits  : std_logic_vector(127 downto 0);
        variable crc_v : crc7_type;

        procedure finish is
        begin
            out_r.done <= true;
            gap_count  <= 0;
            state      <= gap;
        end procedure;
    begin
        if rising_edge(clock) then
            out_r.done      <= false;
            out_r.busy_done <= false;
            tx_before       <= tx_bit;

            -- the busy after an answer: DAT0 high again in a sample
            if out_r.waits_busy and level_samples.valid and level_samples.dat(0) = '1' then
                out_r.waits_busy <= false;
                out_r.busy_done <= true;
            end if;

            CASE state is
                WHEN idle =>
                    if command_in.start then
                        shift <= '1' & std_logic_vector(to_unsigned(command_in.index, 6)) & command_in.argument;
                        response_kind <= command_in.response;
                        check_crc     <= command_in.check_crc;
                        check_index   <= command_in.check_index;
                        index         <= command_in.index;
                        out_r.timeout       <= false;
                        out_r.crc_error     <= false;
                        out_r.end_bit_error <= false;
                        out_r.index_error   <= false;
                        state <= starting;
                    end if;

                WHEN starting =>
                    -- the start bit goes on the line as every bit after it: as the card's clock falls
                    if strobes.tx_shift then
                        tx_bit <= '0';
                        crc    <= crc7_init;                 -- which the start bit leaves as it is
                        sent   <= 1;
                        oe     <= '1';
                        state  <= sending;
                    end if;

                WHEN sending =>
                    if strobes.tx_shift then
                        if sent < 40 then
                            tx_bit <= shift(38);
                            crc    <= crc7_next(crc, shift(38));
                            shift  <= shift(37 downto 0) & '1';
                        elsif sent < 47 then
                            tx_bit <= crc(6);
                            crc    <= crc(5 downto 0) & '0';
                        else
                            tx_bit <= '1';                   -- the end bit, and the line's idle level after it
                        end if;
                        if sent < 48 then
                            sent <= sent + 1;
                        else
                            state <= releasing;              -- the end bit's edge is out or on its way: a clock more
                        end if;
                    end if;

                WHEN releasing =>
                    oe <= '0';
                    if response_kind = no_response then
                        finish;
                    else
                        waited <= 0;
                        state  <= waiting;
                    end if;

                WHEN waiting =>
                    if samples.valid and samples.cmd = '0' then
                        received <= 1;
                        crc      <= crc7_init;
                        rx       <= (others => '0');
                        state    <= receiving;
                    elsif strobes.rise then
                        if waited < response_timeout_clocks - 1 then
                            waited <= waited + 1;
                        else
                            out_r.timeout <= true;
                            finish;
                        end if;
                    end if;

                WHEN receiving =>
                    if response_kind = long_response then total := 136; else total := 48; end if;
                    if samples.valid then
                        bits := rx(126 downto 0) & samples.cmd;
                        rx   <= bits;
                        -- the CRC from the start of what it covers to its own last bit
                        if response_kind = long_response and received = 8 then
                            crc_v := crc7_init;
                        else
                            crc_v := crc;
                        end if;
                        if received < total - 1 then
                            crc_v := crc7_next(crc_v, samples.cmd);
                        end if;
                        crc <= crc_v;

                        if received < total - 1 then
                            received <= received + 1;
                        else
                            out_r.end_bit_error <= samples.cmd /= '1';
                            out_r.crc_error     <= check_crc and crc /= crc7_init;
                            if response_kind = long_response then
                                out_r.response    <= bits(127 downto 8);
                                out_r.index_error <= false;
                            else
                                out_r.response    <= (119 downto 32 => '0') & bits(39 downto 8);
                                out_r.index_error <= check_index and
                                                     to_integer(unsigned(bits(45 downto 40))) /= index;
                            end if;
                            out_r.waits_busy <= response_kind = short_response_busy;
                            finish;
                        end if;
                    end if;

                WHEN gap =>
                    if strobes.tx_shift then
                        if gap_count < command_gap_clocks - 1 then
                            gap_count <= gap_count + 1;
                        else
                            state <= idle;
                        end if;
                    end if;
            end CASE;

            if command_in.reset then
                state      <= idle;
                oe         <= '0';
                tx_bit     <= '1';
                out_r.waits_busy <= false;
            end if;

            out_r.is_busy    <= state /= idle or command_in.start;
        end if;
    end process;

end architecture rtl;
