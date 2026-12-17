library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- The eMMC host's parts (EMMC_HOST_PLAN.md): what they pass to each other and the CRCs of the bus.
--
-- One clock for all of them (200 MHz). The card's lines go through DDIO pins, each a pair of values a clock:
-- _hi for the clock's first half at the pin, _lo for the second. The parts keep in step with the card's clock
-- by emmc_clock's strobes, and take what the card sends as samples (emmc_sampler): one a rising edge of the
-- card's clock, whatever the clock's rate and however long the way out and back.
--
--     emmc_clock    the card's clock, by counting, stopped and started at whole periods
--     emmc_sampler  the lines as the card's clock edges saw them answered
--     emmc_command  a command and its answer
--     emmc_data_out a block to the card, its CRC status and the busy after it
--     emmc_data_in  a block from the card
--     emmc_strobe_in the lines as the card's data strobe clocked them in (HS400), as samples too
--     emmc_rx_sync  the pins' input registers brought to the host's clock
--     emmc_pll_shift the receive clock's and the clock pin's phases set in the PLL
--     emmc_fifo     the data buffer
--     emmc_adma     the buffer's words to and from the system's memory by ADMA2's descriptors
--     emmc_sdhci    SDHCI's registers and what they set going
--     emmc_host     all of them
package emmc_host_pkg is

    ------------------------------------------------------------------------
    -- the card's clock
    --
    -- half_period: clocks a half period, 0 for the clock's own rate (SDHCI's divider: base / (2 N)).
    -- At 200 MHz: 0 gives 200 MHz, 2 gives 50 MHz, 4 gives 25 MHz, 250 gives 400 kHz.
    constant max_half_period : positive := 1023;
    constant max_rx_latency  : positive := 15;

    type emmc_clock_in_record is record
        enable      : boolean;                              -- the card's clock on; changed with the clock stopped
        run         : boolean;                              -- false holds the clock low between periods
        half_period : natural range 0 to max_half_period;   -- changed with the clock off
    end record;

    constant emmc_clock_in_init : emmc_clock_in_record := (enable => false, run => true, half_period => 250);

    -- tx_shift: the bit on the lines has had (half_period > 0) or is getting (0) its rising edge: the next bit now.
    --           The lines then change half a period after that edge.
    -- rise:     with the clock pin's registers that begin a period.
    type emmc_clock_strobes_record is record
        tx_shift : boolean;
        rise     : boolean;
        is_idle  : boolean;   -- no period under way or coming
    end record;

    constant emmc_clock_strobes_init : emmc_clock_strobes_record :=
        (tx_shift => false, rise => false, is_idle => true);

    type emmc_clock_pins_record is record
        clk_hi : std_logic;
        clk_lo : std_logic;
    end record;

    ------------------------------------------------------------------------
    -- the lines in, as the pins' registers give them in this clock's domain
    type emmc_pins_in_record is record
        cmd : std_logic;
        dat : std_logic_vector(7 downto 0);
    end record;

    constant emmc_pins_in_init : emmc_pins_in_record := (cmd => '1', dat => (others => '1'));

    -- A sample: the lines as one rising edge of the card's clock left them. A line the host itself drove at that
    -- edge reads '1', so a start bit seen is the card's.
    -- dat_late (the strobed samples only): DAT as the falling edge before this sample's rising edge left it, the
    -- second half of the clock before. Two bytes a clock are then a sample's dat and the next sample's dat_late.
    type emmc_samples_record is record
        valid    : boolean;
        cmd      : std_logic;
        dat      : std_logic_vector(7 downto 0);
        dat_late : std_logic_vector(7 downto 0);
    end record;

    constant emmc_samples_init : emmc_samples_record :=
        (valid => false, cmd => '1', dat => (others => '1'), dat_late => (others => '1'));

    -- The lines in the pins' DDIO registers clocked by the card's data strobe (resynchronised: both change on the
    -- strobe's rising edge): dat_hi and cmd as that edge found them, dat_lo as the falling edge before it did.
    type emmc_strobe_pins_record is record
        cmd    : std_logic;
        dat_hi : std_logic_vector(7 downto 0);
        dat_lo : std_logic_vector(7 downto 0);
    end record;

    constant emmc_strobe_pins_init : emmc_strobe_pins_record :=
        (cmd => '1', dat_hi => (others => '1'), dat_lo => (others => '1'));

    -- The card's pins as they are: one DDIO input register pair a pin (resynchronised: _hi the rising edge's,
    -- _lo the falling edge's before it), all on one receive clock, which a clock multiplexer makes the tuned PLL
    -- output or the card's data strobe (emmc_settings_record's rx_by_strobe).
    type emmc_rx_pins_record is record
        cmd_hi : std_logic;
        cmd_lo : std_logic;
        dat_hi : std_logic_vector(7 downto 0);
        dat_lo : std_logic_vector(7 downto 0);
    end record;

    constant emmc_rx_pins_init : emmc_rx_pins_record :=
        (cmd_hi => '1', cmd_lo => '1', dat_hi => (others => '1'), dat_lo => (others => '1'));

    ------------------------------------------------------------------------
    -- a command
    type emmc_response_type is (no_response, short_response, long_response, short_response_busy);

    type emmc_command_in_record is record
        start       : boolean;                         -- a clock's pulse, taken when not is_busy
        index       : natural range 0 to 63;
        argument    : std_logic_vector(31 downto 0);
        response    : emmc_response_type;
        check_crc   : boolean;
        check_index : boolean;
        reset       : boolean;                         -- gives up what is under way
    end record;

    constant emmc_command_in_init : emmc_command_in_record :=
        (start => false, index => 0, argument => (others => '0'), response => no_response, check_crc => false,
         check_index => false, reset => false);

    -- done: a clock's pulse, when the answer is in (or the command sent, without one) or has failed; the errors
    -- with it. response: bits 39..8 of a short answer in 31..0, bits 127..8 of a long one in 119..0 (SDHCI's).
    -- busy_done: a clock's pulse when the card lets DAT0 go after an answer with busy.
    type emmc_command_out_record is record
        is_busy       : boolean;
        done          : boolean;
        timeout       : boolean;
        crc_error     : boolean;
        end_bit_error : boolean;
        index_error   : boolean;
        response      : std_logic_vector(119 downto 0);
        waits_busy    : boolean;                       -- the card holds DAT0 after the answer
        busy_done     : boolean;
    end record;

    constant emmc_command_out_init : emmc_command_out_record :=
        (is_busy => false, done => false, timeout => false, crc_error => false, end_bit_error => false,
         index_error => false, response => (others => '0'), waits_busy => false, busy_done => false);

    type emmc_cmd_pins_record is record
        cmd_hi : std_logic;
        cmd_lo : std_logic;
        cmd_oe : std_logic;
    end record;

    constant emmc_cmd_pins_init : emmc_cmd_pins_record := (cmd_hi => '1', cmd_lo => '1', cmd_oe => '0');

    -- an answer not begun in this many clocks of the card after the command is a timeout (the card's limit is 64;
    -- the way out and back is in the rest)
    constant response_timeout_clocks : positive := 100;
    -- clocks of the card from an answer's end to the next command (N_RC)
    constant command_gap_clocks : positive := 8;

    ------------------------------------------------------------------------
    -- data
    type emmc_bus_width is (one_line, four_lines, eight_lines);

    -- A block is a number of 16 bit words: the first byte on the bus in bits 7..0.
    constant max_block_words : positive := 1024;
    subtype block_words_range is natural range 1 to max_block_words;

    type emmc_data_out_in_record is record
        start      : boolean;                         -- a clock's pulse: a block of words, its first word waiting
        width      : emmc_bus_width;
        ddr        : boolean;                         -- two bytes a clock on 8 lines (HS400)
        words      : block_words_range;
        data       : std_logic_vector(15 downto 0);   -- the next word, when data_valid
        data_valid : boolean;
        reset      : boolean;
    end record;

    constant emmc_data_out_in_init : emmc_data_out_in_record :=
        (start => false, width => one_line, ddr => false, words => 256, data => (others => '0'),
         data_valid => false, reset => false);

    -- data_ready: the word on data is taken on this clock (with data_valid).
    -- done: a clock's pulse when the card has let DAT0 go after the block's CRC status; the errors with it.
    type emmc_data_out_out_record is record
        is_busy      : boolean;
        data_ready   : boolean;
        done         : boolean;
        status_error : boolean;                       -- the CRC status was not 010
        no_status    : boolean;                       -- nor came at all
        underrun     : boolean;                       -- a word was not there when its time came
        strobe_wanted : boolean;                      -- two bytes a clock: the block is going out or its CRC status
                                                      -- is awaited, which comes by the strobe
        card_is_busy : boolean;                       -- the block is in, the card holds DAT0
    end record;

    constant emmc_data_out_out_init : emmc_data_out_out_record :=
        (is_busy => false, data_ready => false, done => false, status_error => false, no_status => false,
         underrun => false, strobe_wanted => false, card_is_busy => false);

    type emmc_dat_pins_record is record
        dat_hi : std_logic_vector(7 downto 0);
        dat_lo : std_logic_vector(7 downto 0);
        dat_oe : std_logic_vector(7 downto 0);
    end record;

    constant emmc_dat_pins_init : emmc_dat_pins_record :=
        (dat_hi => (others => '1'), dat_lo => (others => '1'), dat_oe => (others => '0'));

    -- clocks of the card let by before a block's start bit: the card's due after the write command's answer
    -- (N_WR), counted here because the card's clock may have stood since
    constant write_gap_clocks : positive := 2;
    -- a CRC status not begun in this many clocks of the card after a block's end is none (the card's: 2)
    constant crc_status_timeout_clocks : positive := 40;
    -- with the CRC status read by the strobe: samples of the lines themselves let by before DAT0 is looked at
    -- for busy (the status's end bit is still on its way in them)
    constant busy_settle_samples : positive := 8;

    type emmc_data_in_in_record is record
        start : boolean;                              -- a clock's pulse: a block of words is awaited
        more  : boolean;                              -- as a block ends: another is awaited after it
        width : emmc_bus_width;
        ddr   : boolean;                              -- two bytes a clock on 8 lines, from strobed samples (HS400)
        words : block_words_range;
        reset : boolean;
    end record;

    constant emmc_data_in_in_init : emmc_data_in_in_record :=
        (start => false, more => false, width => one_line, ddr => false, words => 256, reset => false);

    -- data_valid: a clock's pulse a word, in the bus's order.
    -- done: a clock's pulse after the block's end bit; the errors with it.
    type emmc_data_in_out_record is record
        is_busy       : boolean;
        is_receiving  : boolean;                      -- the block's start bit has come
        data          : std_logic_vector(15 downto 0);
        data_valid    : boolean;
        done          : boolean;
        crc_error     : boolean;
        end_bit_error : boolean;
    end record;

    constant emmc_data_in_out_init : emmc_data_in_out_record :=
        (is_busy => false, is_receiving => false, data => (others => '0'), data_valid => false, done => false,
         crc_error => false, end_bit_error => false);

    ------------------------------------------------------------------------
    -- ADMA2: the data moved between the buffer and the system's memory as a descriptor table tells
    --
    -- start with the table's address and the direction; words then pass by valid and ready: to the memory
    -- word_in is taken on a clock with word_in_valid and word_in_ready, from the memory word_out is given on a
    -- clock with word_out_valid, which comes only with word_out_ready.
    type emmc_adma_in_record is record
        start          : boolean;                         -- a clock's pulse, when not is_busy
        to_memory      : boolean;                         -- a read of the card; false: a write
        table_address  : std_logic_vector(31 downto 0);
        stop           : boolean;                         -- gives up: the burst under way is ended first
        word_in        : std_logic_vector(31 downto 0);
        word_in_valid  : boolean;
        word_out_ready : boolean;
    end record;

    constant emmc_adma_in_init : emmc_adma_in_record :=
        (start => false, to_memory => false, table_address => (others => '0'), stop => false,
         word_in => (others => '0'), word_in_valid => false, word_out_ready => false);

    -- done: a clock's pulse when the table's last descriptor is through, or with failed when it cannot go on:
    -- a descriptor that is not valid or not served (an address or a length that is not a multiple of 4, a table
    -- not at a multiple of 8), or the memory's error. error_state is SDHCI's for the ADMA error register
    -- (1: at a descriptor, 3: in its data); table_address the descriptor it stands at.
    type emmc_adma_out_record is record
        is_busy        : boolean;
        done           : boolean;
        failed         : boolean;
        error_state    : std_logic_vector(1 downto 0);
        table_address  : std_logic_vector(31 downto 0);
        word_in_ready  : boolean;
        word_out       : std_logic_vector(31 downto 0);
        word_out_valid : boolean;
    end record;

    ------------------------------------------------------------------------
    -- the host's registers as the software's bus sees them: 32 bit words at byte addresses (the two lowest bits
    -- ignored), a write with a strobe a byte, a read answered on the next clock
    type emmc_bus_in_record is record
        write   : boolean;
        read    : boolean;
        address : unsigned(9 downto 0);
        wdata   : std_logic_vector(31 downto 0);
        wstrb   : std_logic_vector(3 downto 0);
    end record;

    constant emmc_bus_in_init : emmc_bus_in_record :=
        (write => false, read => false, address => (others => '0'), wdata => (others => '0'), wstrb => "0000");

    type emmc_bus_out_record is record
        rdata : std_logic_vector(31 downto 0);
    end record;

    -- what the software has set that is not the bus parts' own: for the samplers, the pins and the PLL
    type emmc_settings_record is record
        rx_latency    : natural range 0 to max_rx_latency;
        hs400         : boolean;                        -- two bytes a clock
        enhanced      : boolean;                        -- with hs400: the answers come by the strobe
        rx_by_strobe  : boolean;                        -- the pins' input registers on the strobe, not the tuned clock
        rst_n         : std_logic;                      -- the eMMC's RST_n pin
        owns_pins     : boolean;                        -- this host has the card's pins and the memory port, not
                                                        -- the other host beside it (false after reset)
        rx_phase      : std_logic_vector(2 downto 0);   -- the input registers' clock, in the PLL's phase steps
        clock_shift   : std_logic_vector(2 downto 0);   -- the clock pin's clock, in the PLL's phase steps
        phase_load    : boolean;                        -- a clock's pulse: the two phases have been written
        rx_falling    : boolean;                        -- the lines are taken as the receive clock's falling edge found them
        rx_capture_falling : boolean;                   -- and from the pins' registers on this clock's falling edge
    end record;

    -- the PLL's dynamic phase shift (Efinix's ports: the steps, the outputs they go to, the load)
    type emmc_pll_shift_record is record
        shift     : std_logic_vector(2 downto 0);
        shift_sel : std_logic_vector(4 downto 0);
        shift_ena : std_logic;
    end record;

    function lines_of(width : emmc_bus_width) return positive;
    -- the lines a width drives or reads, a '1' each
    function line_mask(width : emmc_bus_width) return std_logic_vector;

    ------------------------------------------------------------------------
    -- the bus's CRCs, a bit at a time: the register after one more bit
    subtype crc7_type is std_logic_vector(6 downto 0);     -- x^7 + x^3 + 1, commands and answers
    subtype crc16_type is std_logic_vector(15 downto 0);   -- x^16 + x^12 + x^5 + 1, a data line
    constant crc7_init  : crc7_type  := (others => '0');
    constant crc16_init : crc16_type := (others => '0');

    function crc7_next(crc : crc7_type; data : std_logic) return crc7_type;
    function crc16_next(crc : crc16_type; data : std_logic) return crc16_type;

    -- of a whole vector, its leftmost bit first (the testbenches and the model)
    function crc7_of(data : std_logic_vector) return crc7_type;
    function crc16_of(data : std_logic_vector) return crc16_type;

    type crc16_array is array (0 to 7) of crc16_type;

end package emmc_host_pkg;

package body emmc_host_pkg is

    function lines_of(width : emmc_bus_width) return positive is
    begin
        case width is
            when one_line    => return 1;
            when four_lines  => return 4;
            when eight_lines => return 8;
        end case;
    end function;

    function line_mask(width : emmc_bus_width) return std_logic_vector is
    begin
        case width is
            when one_line    => return "00000001";
            when four_lines  => return "00001111";
            when eight_lines => return "11111111";
        end case;
    end function;

    function crc7_next(crc : crc7_type; data : std_logic) return crc7_type is
        variable feedback : std_logic;
        variable result   : crc7_type;
    begin
        feedback  := crc(6) xor data;
        result    := crc(5 downto 0) & feedback;
        result(3) := crc(2) xor feedback;
        return result;
    end function;

    function crc16_next(crc : crc16_type; data : std_logic) return crc16_type is
        variable feedback : std_logic;
        variable result   : crc16_type;
    begin
        feedback   := crc(15) xor data;
        result     := crc(14 downto 0) & feedback;
        result(5)  := crc(4) xor feedback;
        result(12) := crc(11) xor feedback;
        return result;
    end function;

    function crc7_of(data : std_logic_vector) return crc7_type is
        variable crc : crc7_type := crc7_init;
    begin
        for i in data'range loop
            crc := crc7_next(crc, data(i));
        end loop;
        return crc;
    end function;

    function crc16_of(data : std_logic_vector) return crc16_type is
        variable crc : crc16_type := crc16_init;
    begin
        for i in data'range loop
            crc := crc16_next(crc, data(i));
        end loop;
        return crc;
    end function;

end package body emmc_host_pkg;
