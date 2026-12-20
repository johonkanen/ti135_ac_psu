LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.emmc_host_pkg.all;
    use work.axi_master_pkg.all;
    use work.emmc_model_pkg.all;
    use work.emmc_model_memory_pkg.all;
    use work.emmc_axi_ram_pkg.all;
    use work.emmc_axi_ram_memory_pkg.all;

-- The whole host as the SoC has it (emmc_host_soc) driven through its registers as an sdhci driver drives one:
-- the registers on their AXI4-Lite port in a clock of their own (this testbench's), the eMMC's model behind the
-- model of the card's pins and PLL (emmc_card_pins_model: one input register pair a pin, on a receive clock from
-- the dynamic clock multiplexer, which behaves as the card's was measured to), the system's memory behind the AXI master port in a third clock
-- (emmc_axi_ram_model, its handshakes stalled at random).
--
-- A test is a script of steps, as in emmc_link_tb: register writes and reads, waits for interrupt status bits,
-- the memory's and the card's contents set and checked. The stimulus process does the step on each clock.
-- The buffer here is 256 words (two blocks), so that reads of more hold the card's clock.
entity emmc_host_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of emmc_host_tb is


    constant clock_period      : time    := 5.3 ns;          -- the registers' bus
    constant host_period       : time    := 5 ns;
    constant memory_period     : time    := 4.7 ns;
    constant simtime_in_clocks : integer := 20_000_000;      -- a script's limit

    signal simulator_clock     : std_logic := '0';
    signal host_clock, memory_clock : std_logic := '0';
    signal simulation_counter  : natural   := 0;
    -----------------------------------
    -- simulation specific signals ----

    subtype word is std_logic_vector(31 downto 0);

    -- registers
    constant r_block      : natural := 16#04#;
    constant r_argument   : natural := 16#08#;
    constant r_command    : natural := 16#0C#;
    constant r_response   : natural := 16#10#;
    constant r_buffer     : natural := 16#20#;
    constant r_present    : natural := 16#24#;
    constant r_control    : natural := 16#28#;
    constant r_clock      : natural := 16#2C#;
    constant r_int_status : natural := 16#30#;
    constant r_int_enable : natural := 16#34#;
    constant r_int_signal : natural := 16#38#;
    constant r_control_2  : natural := 16#3C#;
    constant r_adma_error : natural := 16#54#;
    constant r_adma_table : natural := 16#58#;
    constant r_vendor     : natural := 16#100#;

    constant int_command  : word := x"00000001";
    constant int_transfer : word := x"00000002";
    constant int_errors   : word := x"FFFF8000";

    ------------------------------------------------------------------------
    -- the scripts
    type step_kinds is (
        stop,
        wr,                  -- a: the register, argument: the data, b: the strobes
        rd,                  -- a: the register; argument: what it must read, in the bits of mask
        wait_int,            -- argument: status bits that must all come, mask: bits that must not; cleared after
        wait_present,        -- mask: present state bits that must all be 0
        cmd1_until_ready,    -- CMD1 until the answer's bit 31
        pause,               -- a: clocks
        poke,                -- a: the memory's address, argument: a word
        fill,                -- a: the memory's address, b: bytes, c: the salt of the test bytes, argument: the first's number
        check_memory,        -- a: the memory's address, b: the card's sector, c: bytes: the same; argument: from
                             --    which byte of the sector
        check_untouched,     -- a: the memory's address, b: bytes: as never written
        check_card,          -- a: the sector, b: blocks, c: the salt: the card holds the test bytes
        pio_read,            -- a: the sector, b: blocks: read by the buffer register, the card's bytes
        pio_write,           -- a: blocks, b: the salt: written by the buffer register
        control,             -- a: what the model does wrong, b: 1 on, 0 off
        slow_memory,         -- a: 1 the memory stalls 31 clocks in 32
        expect_model,        -- a: the model's count or state, b: its value
        expect_held,         -- a: 1 the card's clock has been held since the last such step, 0 not
        expect_interrupt,    -- a: the interrupt's line
        note_strobe,         -- the strobe's counts (vendor register 0x10C) kept
        expect_strobe,       -- a: of the probe's rising edges since note_strobe, 1 most found the strobe high, 0 few
        system_reset,        -- a: the system's reset line
        expect_owns_pins,    -- a: 1 the host has the card's pins
        expect_rx_clock,     -- a: 1 the receive clock runs (vendor register 0x10C's count moves), 0 it stands
        try_read,            -- a: a number: a read's end awaited, noted in tries(a) as right or not, the status cleared
        expect_tries,        -- argument: the tries that were right, a bit each
        check_bus);

    type step_record is record
        kind     : step_kinds;
        a, b, c  : integer;
        argument : word;
        mask     : word;
    end record;
    type step_array is array (natural range <>) of step_record;

    constant model_commands : natural := 0;
    constant model_illegal  : natural := 1;
    constant model_lines    : natural := 2;
    constant model_timing   : natural := 3;
    constant model_blocks_read    : natural := 4;
    constant model_blocks_written : natural := 5;

    constant control_no_response        : natural := 0;
    constant control_wrong_response_crc : natural := 1;
    constant control_wrong_data_crc     : natural := 2;
    constant control_no_crc_status      : natural := 3;
    constant control_refuse_blocks      : natural := 4;

    constant rca  : word := x"00010000";
    constant zero : word := x"00000000";
    constant ones : word := x"FFFFFFFF";

    function step(kind : step_kinds; a, b, c : integer := 0; argument : word := zero; mask : word := ones)
        return step_array is
    begin
        return (0 => (kind => kind, a => a, b => b, c => c, argument => argument, mask => mask));
    end function;

    function write(reg : natural; data : word; strobes : natural := 15) return step_array is
    begin
        return step(wr, reg, strobes, 0, data);
    end function;

    function read(reg : natural; expected : word; mask : word := ones) return step_array is
    begin
        return step(rd, reg, 0, 0, expected, mask);
    end function;

    function await(bits : word; forbidden : word := int_errors) return step_array is
    begin
        return step(wait_int, 0, 0, 0, bits, forbidden);
    end function;

    function to_word(n : natural) return word is
    begin
        return std_logic_vector(to_unsigned(n, 32));
    end function;

    -- the answers' kinds, as the command register's low byte: the length, the CRC and index checks, busy
    constant no_answer : natural := 16#00#;
    constant r1        : natural := 16#1A#;
    constant r1b       : natural := 16#1B#;
    constant r2        : natural := 16#09#;
    constant r3        : natural := 16#02#;
    constant with_data : natural := 16#20#;

    -- transfer mode bits
    constant mode_dma   : natural := 16#01#;
    constant mode_count : natural := 16#02#;
    constant mode_read  : natural := 16#10#;
    constant mode_multi : natural := 16#20#;

    -- a command as sdhci sends it: the argument, the transfer mode (16 bits), the command (16 bits)
    function send(index : natural; argument : word; kind : natural; mode : natural := 0) return step_array is
    begin
        return step(wait_present, 0, 0, 0, zero, x"00000001")
               & write(r_argument, argument)
               & write(r_command, to_word(mode), 3)
               & write(r_command, to_word((index * 256 + kind) * 65536), 12);
    end function;

    -- a command without data, answered without an error
    function command(index : natural; argument : word; kind : natural := r1) return step_array is
    begin
        if kind = no_answer then
            return send(index, argument, kind) & await(int_command);
        elsif kind = r1b then
            return send(index, argument, kind) & await(int_command) & await(int_transfer);
        end if;
        return send(index, argument, kind) & await(int_command);
    end function;

    -- the clock: off, the divider set, the internal clock on and stable, the card's clock on; the receive
    -- latency (4 at every rate with the phases start_up sets), with the card's pins taken (vendor bit 24)
    function set_clock(divider : natural; latency : natural := 4; vendor : natural := 16#1010000#) return step_array is
        constant value : natural := (divider mod 256) * 256 + (divider / 256) * 64 + 1;
    begin
        return write(r_clock, zero, 3)
               & write(r_vendor, to_word(vendor + latency))
               & write(r_clock, to_word(value), 3)
               & read(r_clock, x"00000002", x"00000002")
               & write(r_clock, to_word(value + 4), 3);
    end function;

    -- reset, the interrupts enabled, power, the clock at 25 MHz
    function start_up return step_array is
    begin
        return write(r_clock, x"01000000", 8) & read(r_clock, zero, x"07000000")
               & write(r_int_enable, ones) & write(r_int_signal, ones)
               & write(r_control, x"00000B00", 2)
               & write(r_clock, x"000E0000", 4)            -- the longest data timeout
               -- the PLL's phases: the clock pin 6 steps (a quarter period) behind the lines' registers; the
               -- lines taken on the receive clock's falling edge, 3 steps on
               & write(r_vendor + 4, x"0000060B")
               & set_clock(4);
    end function;

    function initialise return step_array is
    begin
        return command(0, zero, no_answer) & step(cmd1_until_ready)
               & command(2, zero, r2) & command(3, rca) & command(9, rca, r2) & command(7, rca);
    end function;

    function switch(index, value : natural) return step_array is
    begin
        return command(6, x"03" & std_logic_vector(to_unsigned(index, 8)) & std_logic_vector(to_unsigned(value, 8))
                          & x"00", r1b)
               & command(13, rca) & read(r_response, x"00000800", x"00001E00");
    end function;

    -- host control 1: the lines, and ADMA2 chosen
    function host_width(lines : positive) return step_array is
    begin
        case lines is
            when 8 => return write(r_control, x"00000030", 1);
            when 4 => return write(r_control, x"00000012", 1);
            when others => return write(r_control, x"00000010", 1);
        end case;
    end function;

    function set_width(lines : positive) return step_array is
    begin
        case lines is
            when 8 => return switch(183, 2) & host_width(8);
            when 4 => return switch(183, 1) & host_width(4);
            when others => return switch(183, 0) & host_width(1);
        end case;
    end function;

    function high_speed return step_array is
    begin
        return switch(185, 1) & set_clock(2);
    end function;

    function hs200 return step_array is
    begin
        return switch(185, 2) & write(r_control_2, x"000B0000", 12) & set_clock(0);
    end function;

    function into_hs200 return step_array is
    begin
        return start_up & initialise & set_width(8) & hs200;
    end function;

    -- HS400 as Linux gets there; hs400_point is where a driver's scan of the receive points (the_receive_points_
    -- of_hs400 below) finds the middle of those that read: the vendor register 0x104's low byte
    constant hs400_point : natural := 16#08#;
    constant hs400_points : word := x"000003C0";    -- a bit a point that reads at the latency set: 6, 7, 8 and 9,
                                                     -- one run in time (1.25 to 2.7 ns after the host clock's edge)

    function into_hs400_at(point : natural) return step_array is
    begin
        return into_hs200 & write(r_control_2, x"00080000", 12) & high_speed & switch(183, 6)
               & command(6, x"03B90300", r1b)
               & write(r_control_2, x"000D0000", 12) & set_clock(0)
               & write(r_vendor + 4, to_word(16#600# + point))
               & command(13, rca) & read(r_response, x"00000800", x"00001E00")
               & step(expect_model, model_timing, 3);
    end function;

    function into_hs400 return step_array is
    begin
        return into_hs400_at(hs400_point);
    end function;

    -- a descriptor of an ADMA2 table: data (with last, the table's end), a link, or nothing
    function descriptor(table, address, bytes : natural; last : boolean := false) return step_array is
        variable attributes : natural := 16#21#;
    begin
        if last then
            attributes := 16#23#;
        end if;
        return step(poke, table, 0, 0, to_word((bytes mod 65536) * 65536 + attributes))
               & step(poke, table + 4, 0, 0, to_word(address));
    end function;

    function link(table, target : natural) return step_array is
    begin
        return step(poke, table, 0, 0, x"00000031") & step(poke, table + 4, 0, 0, to_word(target));
    end function;

    function nothing(table : natural) return step_array is
    begin
        return step(poke, table, 0, 0, x"00000001") & step(poke, table + 4, 0, 0, zero);
    end function;

    -- the transfer's registers, as sdhci writes them before the command
    function prepare(blocks : natural; table : natural; block_bytes : natural := 512) return step_array is
    begin
        return write(r_adma_table, to_word(table)) & write(r_block, to_word(blocks * 65536 + block_bytes));
    end function;

    function read_command(sector, blocks : natural; mode : natural) return step_array is
    begin
        if blocks = 1 then
            return send(17, to_word(sector), r1 + with_data, mode + mode_read);
        end if;
        return command(23, to_word(blocks))
               & send(18, to_word(sector), r1 + with_data, mode + mode_read + mode_count + mode_multi);
    end function;

    function write_command(sector, blocks : natural; mode : natural) return step_array is
    begin
        if blocks = 1 then
            return send(24, to_word(sector), r1 + with_data, mode);
        end if;
        return command(23, to_word(blocks))
               & send(25, to_word(sector), r1 + with_data, mode + mode_count + mode_multi);
    end function;

    constant table_0 : natural := ram_base + 16#100#;
    constant table_1 : natural := ram_base + 16#3F8#;     -- its second descriptor in the next beat
    constant data_0  : natural := ram_base + 16#10000#;

    -- sectors read by ADMA2 into one stretch of the memory, and compared
    function dma_read(sector, blocks, address : natural) return step_array is
    begin
        return descriptor(table_0, address, blocks * 512, true)
               & prepare(blocks, table_0) & read_command(sector, blocks, mode_dma)
               & await(int_command) & await(int_transfer)
               & step(check_memory, address, sector, blocks * 512)
               & step(check_untouched, address - 64, 64) & step(check_untouched, address + blocks * 512, 64);
    end function;

    -- test bytes in the memory written by ADMA2 from one stretch to the sectors, and compared
    function dma_write(sector, blocks, address, salt : natural) return step_array is
    begin
        return step(fill, address, blocks * 512, salt)
               & descriptor(table_0, address, blocks * 512, true)
               & prepare(blocks, table_0) & write_command(sector, blocks, mode_dma)
               & await(int_command) & await(int_transfer)
               & step(check_card, sector, blocks, salt);
    end function;

    ----
    constant registers_script : step_array :=
        -- what a driver reads first
        read(16#FC#, x"00020000") & read(16#40#, x"042CC8B2") & read(16#44#, x"80000003")
        & read(16#108#, x"654D4D43") & read(r_vendor, x"00010003") & read(r_vendor + 4, x"00000600")
        & read(r_present, x"000F0000", x"000F0F07")              -- a card, nothing under way
        -- bytes written by their strobes
        & write(r_argument, x"11223344") & write(r_argument, x"AABBCCDD", 2#0110#) & read(r_argument, x"11BBCC44")
        & write(r_block, x"00030200") & read(r_block, x"00030200")
        -- the internal clock is stable when enabled
        & read(r_clock, zero, x"00000003") & write(r_clock, x"00000001", 1) & read(r_clock, x"00000003", x"00000003")
        -- a status bit comes only when enabled, a written 1 clears it, the interrupt follows the signal enable
        & write(r_clock, x"0000FA05", 3)                         -- the card's clock at 400 kHz
        & send(0, zero, no_answer) & step(pause, 40000) & read(r_int_status, zero)
        & write(r_int_enable, ones)
        & send(0, zero, no_answer) & step(pause, 40000) & read(r_int_status, x"00000001")
        & step(expect_interrupt, 0)
        & write(r_int_signal, x"00000001") & read(r_int_signal, x"00000001") & step(expect_interrupt, 1)
        & write(r_int_status, x"00000001") & read(r_int_status, zero) & step(expect_interrupt, 0)
        -- a command the card does not answer: the error, and the summary bit
        & write(r_int_signal, ones)
        & send(13, rca, r1) & await(x"00010000", zero) & read(r_int_status, zero)
        -- reset of all
        & write(r_clock, x"01000000", 8) & read(r_argument, zero) & read(r_int_enable, zero)
        & read(r_clock, zero)
        -- the system's reset: every register as after configuration, the pins given back
        & write(r_vendor, x"01010004") & write(r_argument, x"12345678") & write(r_int_signal, ones)
        & step(expect_owns_pins, 1)
        & step(system_reset, 1) & step(pause, 20) & step(system_reset, 0) & step(pause, 20)
        & step(expect_owns_pins, 0)
        & read(r_vendor, x"00010003") & read(r_argument, zero) & read(r_int_signal, zero);

    -- an initialisation and reads by ADMA2 in each mode, the tables in their forms
    constant dma_reads_script : step_array :=
        start_up & initialise & step(expect_model, model_commands, 8) & host_width(1)
        -- EXT_CSD on one line at 25 MHz
        & descriptor(table_0, data_0, 512, true) & prepare(1, table_0)
        & send(8, zero, r1 + with_data, mode_dma + mode_read) & await(int_command) & await(int_transfer)
        & read(r_present, x"000F0000", x"000F0F07")
        & dma_read(3, 1, data_0)
        & set_width(4) & dma_read(5, 3, data_0 + 16#1000#)
        & set_width(8) & high_speed & dma_read(9, 2, data_0 + 16#2004#)       -- not at a beat's start
        & hs200 & step(expect_model, model_timing, 2)
        -- more blocks than the buffer holds, across pages; the memory slow: the card's clock is held
        & step(expect_held, 0)
        & dma_read(20, 12, data_0 + 16#3F0C#) & step(expect_held, 0)
        & step(slow_memory, 1) & dma_read(40, 8, data_0 + 16#8008#) & step(expect_held, 1) & step(slow_memory, 0)
        -- a table of pieces: 4 bytes, a block less 4, nothing, a link to a table whose descriptors lie in two
        -- beats, a piece across a page, the rest
        & descriptor(table_0, data_0 + 16#A000#, 4) & descriptor(table_0 + 8, data_0 + 16#A100#, 508)
        & nothing(table_0 + 16) & link(table_0 + 24, table_1)
        & descriptor(table_1, data_0 + 16#AFF0#, 512) & descriptor(table_1 + 8, data_0 + 16#B400#, 1024, true)
        & prepare(4, table_0) & read_command(60, 4, mode_dma) & await(int_command) & await(int_transfer)
        & step(check_memory, data_0 + 16#A000#, 60, 4) & step(check_untouched, data_0 + 16#A004#, 252)
        & step(check_memory, data_0 + 16#A100#, 60, 508, to_word(4))
        & step(check_memory, data_0 + 16#AFF0#, 61, 512) & step(check_untouched, data_0 + 16#AFE0#, 16)
        & step(check_memory, data_0 + 16#B400#, 62, 1024)
        & read(r_adma_error, zero)
        -- the tuning block
        & descriptor(table_0, data_0, 128, true) & prepare(1, table_0, 128)
        & send(21, zero, r1 + with_data, mode_dma + mode_read) & await(int_command) & await(int_transfer)
        & step(check_bus);

    constant dma_writes_script : step_array :=
        start_up & initialise & host_width(1)
        & dma_write(2, 1, data_0, 1)
        & set_width(4) & dma_write(4, 2, data_0 + 16#1004#, 2)
        & set_width(8) & high_speed & dma_write(10, 3, data_0 + 16#2FF8#, 3)
        & hs200 & dma_write(16, 1, data_0, 4) & dma_write(20, 12, data_0 + 16#4008#, 5)
        & step(slow_memory, 1) & dma_write(40, 6, data_0, 6) & step(slow_memory, 0)
        -- from a table of pieces
        & step(fill, data_0 + 16#A000#, 4, 7) & step(fill, data_0 + 16#A100#, 508, 7, to_word(4))
        & step(fill, data_0 + 16#AFF0#, 512, 7, to_word(512))
        & descriptor(table_0, data_0 + 16#A000#, 4) & descriptor(table_0 + 8, data_0 + 16#A100#, 508)
        & link(table_0 + 16, table_1) & descriptor(table_1, data_0 + 16#AFF0#, 512, true)
        & prepare(2, table_0) & write_command(60, 2, mode_dma) & await(int_command) & await(int_transfer)
        & step(check_card, 60, 2, 7)
        & step(check_card, 2, 1, 1) & step(expect_model, model_blocks_written, 27)
        & dma_read(20, 12, data_0 + 16#10000#)
        & step(check_bus);

    -- by the buffer register: blocks read and written as buffer read ready and buffer write ready tell
    constant pio_script : step_array :=
        into_hs200
        & prepare(1, 0) & read_command(7, 1, 0) & await(int_command) & await(x"00000020")
        & step(pio_read, 7, 1) & await(int_transfer)
        & read(r_present, zero, x"00000C00")
        -- more blocks than the buffer holds, the software slow: the card's clock is held
        & step(expect_held, 0)
        & prepare(6, 0) & read_command(30, 6, 0) & await(int_command) & step(pause, 20000)
        & step(pio_read, 30, 6) & await(int_transfer) & step(expect_held, 1)
        & prepare(1, 0) & write_command(70, 1, 0) & await(int_command) & await(x"00000010")
        & step(pio_write, 1, 31) & await(int_transfer) & step(check_card, 70, 1, 31)
        & prepare(5, 0) & write_command(80, 5, 0) & await(int_command)
        & step(pio_write, 5, 32) & await(int_transfer) & step(check_card, 80, 5, 32)
        & write(r_int_status, x"00000030") & read(r_int_status, zero)
        & step(check_bus);

    constant errors_script : step_array :=
        into_hs200
        -- a command not answered, one answered with a wrong CRC
        & send(5, zero, r1) & await(x"00010000", x"FFFE0001")
        & step(control, control_wrong_response_crc, 1)
        & send(13, rca, r1) & await(x"00020000", x"FFFD0001")
        & step(control, control_wrong_response_crc, 0)
        & command(13, rca)
        -- a read block with a wrong CRC: the data CRC error, the transfer ended; the next read is right
        & step(control, control_wrong_data_crc, 1)
        & descriptor(table_0, data_0, 512, true) & prepare(1, table_0) & read_command(3, 1, mode_dma)
        & await(int_command) & await(x"00200000", x"FFDF0002")
        & step(control, control_wrong_data_crc, 0)
        & step(wait_present, 0, 0, 0, zero, x"00000003")
        & dma_read(3, 1, data_0 + 16#1000#)
        -- a written block the card refuses, and one it does not answer
        & step(control, control_refuse_blocks, 1)
        & step(fill, data_0, 512, 8) & descriptor(table_0, data_0, 512, true) & prepare(1, table_0)
        & write_command(4, 1, mode_dma) & await(int_command) & await(x"00200000", x"FFDF0002")
        & step(control, control_refuse_blocks, 0)
        & step(wait_present, 0, 0, 0, zero, x"00000003")
        & step(control, control_no_crc_status, 1)
        & prepare(1, table_0) & write_command(5, 1, mode_dma) & await(int_command) & await(x"00100000", x"FFEF0002")
        & step(control, control_no_crc_status, 0)
        & step(wait_present, 0, 0, 0, zero, x"00000003")
        & dma_write(6, 1, data_0, 9)
        -- a descriptor that is not valid: the ADMA error (before the command's answer is in), its state "at a
        -- descriptor"
        & step(poke, table_0, 0, 0, x"02000022") & step(poke, table_0 + 4, 0, 0, to_word(data_0))
        & prepare(1, table_0) & read_command(3, 1, mode_dma) & await(x"02000001", x"FDFF0002")
        & read(r_adma_error, x"00000001")
        & step(wait_present, 0, 0, 0, zero, x"00000003")
        & command(12, zero, r1b)                      -- the card is still sending: stopped, as a driver would
        -- a table shorter than the blocks: the ADMA error with the length mismatch
        & descriptor(table_0, data_0, 512, true) & prepare(2, table_0) & read_command(3, 2, mode_dma)
        & await(int_command) & await(x"02000000", x"FDFF0002") & read(r_adma_error, x"00000007")
        & step(wait_present, 0, 0, 0, zero, x"00000003")
        & command(12, zero, r1b)
        -- data that never comes: the data timeout
        & write(r_clock, x"00000000", 4)
        & descriptor(table_0, data_0, 512, true) & prepare(1, table_0)
        & send(13, rca, r1 + with_data, mode_dma + mode_read) & await(int_command)
        & await(x"00100000", x"FFEF0002") & step(wait_present, 0, 0, 0, zero, x"00000003")
        & write(r_clock, x"000E0000", 4)
        -- the software's reset of the data side in the middle of a read
        & descriptor(table_0, data_0, 8 * 512, true) & prepare(8, table_0) & step(slow_memory, 1)
        & read_command(40, 8, mode_dma) & await(int_command) & step(pause, 3000)
        & write(r_clock, x"04000000", 8) & step(slow_memory, 0)
        & step(wait_present, 0, 0, 0, zero, x"00000003") & command(12, zero, r1b)
        & write(r_int_status, ones)
        & dma_read(50, 4, data_0 + 16#2000#) & dma_write(54, 2, data_0, 10);

    function hs400_script(start : step_array) return step_array is
    begin
        return start
               & dma_read(70, 1, data_0) & dma_read(71, 12, data_0 + 16#1004#)
               & dma_write(80, 1, data_0, 21) & dma_write(81, 9, data_0 + 16#3008#, 22)
               & step(slow_memory, 1) & dma_read(81, 9, data_0 + 16#8000#) & step(expect_held, 1)
               & dma_write(100, 4, data_0, 23) & step(slow_memory, 0)
               & prepare(3, 0) & read_command(100, 3, 0) & await(int_command) & step(pio_read, 100, 3)
               & await(int_transfer)
               & prepare(2, 0) & write_command(110, 2, 0) & await(int_command) & step(pio_write, 2, 24)
               & await(int_transfer) & step(check_card, 110, 2, 24)
               & command(13, rca) & step(check_bus);
    end function;

    -- The receive latency found as a driver's tuning finds it: the tuning block read with the hold test at each
    -- latency; the largest that reads right is the true one (here 4; 3 reads right too, the card holding its bit
    -- while its clock stands). Without the hold test every latency reads right.
    function latency_script return step_array is
        constant each : step_array :=
            write(r_vendor, x"01011000") & descriptor(table_0, data_0, 128, true) & prepare(1, table_0, 128)
            & send(21, zero, r1 + with_data, mode_dma + mode_read) & step(try_read, 0)
            -- as a driver after a tuning block that failed: the lines reset, the card stopped
            & write(r_clock, x"06000000", 8) & step(wait_present, 0, 0, 0, zero, x"00000003") & step(pause, 2000)
            & send(12, zero, r1b) & step(try_read, 31) & write(r_clock, x"06000000", 8) & step(pause, 2000);
        variable s : step_array(0 to 16 * each'length - 1);
    begin
        for i in 0 to 7 loop
            -- with the hold test, then without
            s(i * each'length to (i + 1) * each'length - 1) := each;
            s(i * each'length).argument := to_word(16#1011000# + i);
            s(i * each'length + 9).a := i;
            s((8 + i) * each'length to (9 + i) * each'length - 1) := each;
            s((8 + i) * each'length).argument := to_word(16#1010000# + i);
            s((8 + i) * each'length + 9).a := 8 + i;
        end loop;
        return into_hs200 & s & step(expect_tries, 0, 0, 0, x"0000FF18", x"0000FFFF") & write(r_vendor, x"01010004")
               & dma_read(3, 2, data_0 + 16#1000#);
    end function;

    -- The strobe's edge found with the probe, the lines' receive clock left where it is: a block read at each
    -- of the probe's eight phases. The model's strobe rises 5.65 ns after the host clock's edge (the clock pin's
    -- 1.25 ns and the card's 4.4): the probe's rising edges are in its low half up to phase 3 (0.62 ns into the
    -- period) and in its high half from phase 4 (0.83 ns) on.
    function probe_script return step_array is
        constant each : step_array :=
            write(r_vendor + 16, zero, 1) & step(pause, 200) & step(note_strobe)
            & dma_read(70, 1, data_0) & step(expect_strobe, 0);
        variable s : step_array(0 to 8 * each'length - 1);
    begin
        for i in 0 to 7 loop
            s(i * each'length to (i + 1) * each'length - 1) := each;
            s(i * each'length).argument := to_word(i);
            s((i + 1) * each'length - 1).a := boolean'pos(i >= 4);
        end loop;
        return s;
    end function;

    -- HS400's receive points as a driver's scan finds them: a block read at each of the sixteen (the receive
    -- clock's phase 0 to 7, the registers' rising edge or falling), and at the point taken a read that holds
    -- the card's clock
    function points_script return step_array is
        constant each : step_array :=
            write(r_vendor + 4, zero) & step(pause, 200) & descriptor(table_0, data_0, 512, true) & prepare(1, table_0)
            & read_command(70, 1, mode_dma) & step(try_read, 0)
            & write(r_clock, x"06000000", 8) & step(wait_present, 0, 0, 0, zero, x"00000003") & step(pause, 2000);
        variable s : step_array(0 to 16 * each'length - 1);
    begin
        for i in 0 to 15 loop
            s(i * each'length to (i + 1) * each'length - 1) := each;
            s(i * each'length).argument := to_word(16#600# + i);
            for k in each'range loop
                if each(k).kind = try_read then
                    s(i * each'length + k).a := i;
                end if;
            end loop;
        end loop;
        return into_hs400 & s & step(expect_tries, 0, 0, 0, hs400_points, x"0000FFFF")
               & write(r_vendor + 4, to_word(16#600# + hs400_point)) & step(pause, 200)
               & probe_script
               & write(r_vendor + 4, to_word(16#600# + hs400_point)) & step(pause, 200)
               & dma_read(71, 3, data_0 + 16#1000#)
               & step(slow_memory, 1) & dma_read(81, 9, data_0 + 16#8000#) & step(expect_held, 1) & step(slow_memory, 0)
               & command(13, rca) & step(check_bus);
    end function;

    type tests is (registers, dma_reads, dma_writes, pio, errors, hs400_plain, hs400_points_test, latency);
    constant max_steps : positive := 900;
    type script_table is array (tests) of step_array(0 to max_steps - 1);

    function padded(s : step_array) return step_array is
        variable p : step_array(0 to max_steps - 1) := (others => step(stop)(0));
    begin
        assert s'length < max_steps report "a script of " & integer'image(s'length) & " steps" severity failure;
        p(0 to s'length - 1) := s;
        return p;
    end function;

    constant scripts : script_table := (
        registers      => padded(registers_script),
        dma_reads      => padded(dma_reads_script),
        dma_writes     => padded(dma_writes_script),
        pio            => padded(pio_script),
        errors         => padded(errors_script),
        hs400_plain    => padded(hs400_script(into_hs400)),
        hs400_points_test => padded(points_script),
        latency        => padded(latency_script));

    signal test     : tests := registers;
    signal running  : boolean := false;
    signal finished : boolean := false;
    signal pc       : natural := 0;
    signal part     : natural := 0;
    signal step_clocks : natural := 0;
    signal counted  : natural := 0;

    ------------------------------------------------------------------------
    -- the registers' bus: one access at a time; the script waits while one is under way
    signal bus_busy   : boolean := false;
    signal bus_data   : word := (others => '0');             -- what the last read gave
    signal awaddr, araddr : std_logic_vector(9 downto 0) := (others => '0');
    signal awvalid, wvalid, bready, arvalid, rready : std_logic := '0';
    signal awready, wready, bvalid, arready, rvalid, rlast : std_logic;
    signal wdata, rdata : word := (others => '0');
    signal wstrb      : std_logic_vector(3 downto 0) := "0000";
    signal bresp, rresp : std_logic_vector(1 downto 0);
    signal interrupt  : std_logic;
    signal reset      : std_logic := '0';
    signal owns_pins  : std_logic;

    -- the host and what is around it
    signal axi_out    : axi_master_out_record;
    signal axi_in     : axi_master_in_record;
    signal emmc_rstn, emmc_clk_HI, emmc_clk_LO : std_logic;
    signal emmc_cmd_OUT_HI, emmc_cmd_OUT_LO, emmc_cmd_OE, emmc_cmd_IN_HI, emmc_cmd_IN_LO : std_logic;
    signal emmc_dat_OUT_HI, emmc_dat_OUT_LO, emmc_dat_OE, emmc_dat_IN_HI, emmc_dat_IN_LO : std_logic_vector(7 downto 0);
    signal rx_clock : std_logic;
    signal emmc_ds_IN_HI, emmc_ds_IN_LO, probe_clock : std_logic;
    signal strobe_noted : word := (others => '0');
    signal pll_SHIFT  : std_logic_vector(2 downto 0);
    signal pll_SHIFT_SEL : std_logic_vector(4 downto 0);
    signal pll_SHIFT_ENA : std_logic;

    signal emmc_clk, emmc_cmd, emmc_ds : std_logic;
    signal emmc_dat : std_logic_vector(7 downto 0);
    signal model_control : emmc_model_control_record := emmc_model_control_init;
    signal status   : emmc_model_status_record;
    signal slow     : boolean := false;
    signal tries    : word := (others => '0');
    signal write_bursts, read_bursts : natural;

    -- the card's clock held by the host in a read
    signal was_held : boolean := false;
    signal clear_held : boolean := false;

    function test_byte(n, salt : natural) return natural is
    begin
        return (n * 73 + (n / 256) * 31 + salt * 57 + 29) mod 256;
    end function;

begin

------------------------------------------------------------------------
    simtime : process
    begin
        test_runner_setup(runner, runner_cfg);
        emmc_memory.clear;
        host_memory.clear;

        while test_suite loop
            if run("the_registers_read_and_write") then
                test <= registers;
            elsif run("reads_by_adma2_in_each_mode") then
                test <= dma_reads;
            elsif run("writes_by_adma2_in_each_mode") then
                test <= dma_writes;
            elsif run("reads_and_writes_by_the_buffer_register") then
                test <= pio;
            elsif run("errors_are_told_and_got_over") then
                test <= errors;
            elsif run("hs400") then
                test <= hs400_plain;
            elsif run("the_receive_points_of_hs400") then
                test <= hs400_points_test;
            elsif run("the_receive_latency_is_found_with_the_hold_test") then
                test <= latency;
            end if;
            running <= true;
            wait until finished for simtime_in_clocks*clock_period;
            check(finished, "the script ran to its end: it stands at step " & integer'image(pc) & ", "
                  & step_kinds'image(scripts(test)(pc).kind));
        end loop;

        test_runner_cleanup(runner); -- Simulation ends here
        wait;
    end process simtime;

    simulator_clock <= not simulator_clock after clock_period/2.0;
    host_clock      <= not host_clock after host_period/2.0;
    memory_clock    <= not memory_clock after memory_period/2.0;

------------------------------------------------------------------------

    stimulus : process(simulator_clock)
        variable s     : step_record;
        variable wrong : natural;
        variable v     : word;

        procedure next_step is
        begin
            pc          <= pc + 1;
            part        <= 0;
            step_clocks <= 0;
        end procedure;

        impure function at_step return string is
        begin
            return "step " & integer'image(pc) & ": ";
        end function;

        procedure bus_write(reg : natural; data : word; strobes : natural := 15) is
        begin
            awaddr   <= std_logic_vector(to_unsigned(reg, 10));
            awvalid  <= '1';
            wdata    <= data;
            wstrb    <= std_logic_vector(to_unsigned(strobes, 4));
            wvalid   <= '1';
            bready   <= '1';
            bus_busy <= true;
        end procedure;

        procedure bus_read(reg : natural) is
        begin
            araddr   <= std_logic_vector(to_unsigned(reg, 10));
            arvalid  <= '1';
            rready   <= '1';
            bus_busy <= true;
        end procedure;

        impure function card_word(sector, n : natural) return word is
            variable w : word;
        begin
            for b in 0 to 3 loop
                w(8*b+7 downto 8*b) := std_logic_vector(to_unsigned(emmc_memory.read(sector * 512 + 4 * n + b), 8));
            end loop;
            return w;
        end function;

        function test_word(n, salt : natural) return word is
            variable w : word;
        begin
            for b in 0 to 3 loop
                w(8*b+7 downto 8*b) := std_logic_vector(to_unsigned(test_byte(4 * n + b, salt), 8));
            end loop;
            return w;
        end function;
    begin
        if rising_edge(simulator_clock) then
            simulation_counter <= simulation_counter + 1;

            clear_held <= false;

            -- the bus's handshakes
            if awvalid = '1' and awready = '1' then
                awvalid <= '0';
            end if;
            if wvalid = '1' and wready = '1' then
                wvalid <= '0';
            end if;
            if bready = '1' and bvalid = '1' then
                bready   <= '0';
                bus_busy <= false;
            end if;
            if arvalid = '1' and arready = '1' then
                arvalid <= '0';
            end if;
            if rready = '1' and rvalid = '1' then
                rready   <= '0';
                bus_data <= rdata;
                bus_busy <= false;
            end if;

            if running and not finished and not bus_busy then
                s := scripts(test)(pc);
                step_clocks <= step_clocks + 1;

                CASE s.kind is
                    WHEN stop =>
                        finished <= true;

                    WHEN wr =>
                        bus_write(s.a, s.argument, s.b);
                        next_step;

                    WHEN rd =>
                        -- asked; the script stands until the answer is in
                        if part = 0 then
                            bus_read(s.a);
                            part <= 1;
                        elsif part = 1 then
                            part <= 2;
                        else
                            check_equal(bus_data and s.mask, s.argument and s.mask,
                                        at_step & "register " & to_hstring(to_unsigned(s.a, 12)));
                            next_step;
                        end if;

                    WHEN wait_int =>
                        if part = 0 then
                            bus_read(r_int_status);
                            part <= 1;
                        elsif part = 1 then
                            part <= 2;
                        else
                            v := bus_data;
                            if (v and s.mask) /= zero then
                                check_equal(v and s.mask, zero, at_step & "interrupt status bits that must not come, awaiting "
                                            & to_hstring(s.argument) & " (the status: " & to_hstring(v) & ")");
                                next_step;
                            elsif (v and s.argument) = s.argument then
                                check_equal(interrupt, '1', at_step & "the interrupt's line with the status");
                                bus_write(r_int_status, s.argument);
                                next_step;
                            elsif step_clocks > 4_000_000 then
                                check_equal(v and s.argument, s.argument, at_step & "interrupt status bits awaited");
                                next_step;
                            else
                                part <= 0;
                            end if;
                        end if;

                    WHEN wait_present =>
                        if part = 0 then
                            bus_read(r_present);
                            part <= 1;
                        elsif part = 1 then
                            part <= 2;
                        elsif (bus_data and s.mask) = zero then
                            next_step;
                        elsif step_clocks > 4_000_000 then
                            check_equal(bus_data and s.mask, zero, at_step & "present state bits to clear");
                            next_step;
                        else
                            part <= 0;
                        end if;

                    WHEN cmd1_until_ready =>
                        -- when the command's line is free: the argument, the command, the status, the answer;
                        -- again until the answer's bit 31
                        case part is
                            when 0 => bus_read(r_present);  part <= 1;
                            when 1 => part <= 2;
                            when 2 =>
                                if bus_data(0) = '0' then part <= 3; else part <= 0; end if;
                            when 3 => bus_write(r_argument, x"40FF8080");  part <= 4;
                            when 4 => bus_write(r_command, x"01020000", 12);  part <= 5;
                            when 5 => bus_read(r_int_status);  part <= 6;
                            when 6 => part <= 7;
                            when 7 =>
                                if bus_data(0) = '1' then
                                    check_equal(bus_data, int_command, at_step & "CMD1's status");
                                    bus_write(r_int_status, int_command);
                                    part <= 8;
                                else
                                    check(step_clocks < 4_000_000, at_step & "CMD1 answered");
                                    part <= 5;
                                end if;
                            when 8 => bus_read(r_response);  part <= 9;
                            when 9 => part <= 10;
                            when others =>
                                if bus_data(31) = '1' then
                                    check_equal(bus_data, model_ocr, at_step & "the OCR");
                                    next_step;
                                else
                                    part <= 0;
                                end if;
                        end case;

                    WHEN pause =>
                        if step_clocks >= s.a then
                            next_step;
                        end if;

                    WHEN poke =>
                        host_memory.write32(s.a, s.argument);
                        next_step;

                    WHEN fill =>
                        -- argument: the first test byte's number
                        for n in 0 to s.b - 1 loop
                            host_memory.write(s.a + n, test_byte(to_integer(unsigned(s.argument)) + n, s.c));
                        end loop;
                        next_step;

                    WHEN check_memory =>
                        -- argument: the first byte's place in the card's sector
                        wrong := 0;
                        for n in 0 to s.c - 1 loop
                            if host_memory.read(s.a + n)
                               /= emmc_memory.read(s.b * 512 + to_integer(unsigned(s.argument)) + n) then
                                wrong := wrong + 1;
                            end if;
                        end loop;
                        check_equal(wrong, 0, at_step & "wrong bytes in the memory at " & to_hstring(to_unsigned(s.a, 32)));
                        next_step;

                    WHEN check_untouched =>
                        wrong := 0;
                        for n in 0 to s.b - 1 loop
                            if host_memory.read(s.a + n) /= ram_fill then
                                wrong := wrong + 1;
                            end if;
                        end loop;
                        check_equal(wrong, 0, at_step & "bytes written beside the data at " & to_hstring(to_unsigned(s.a, 32)));
                        next_step;

                    WHEN check_card =>
                        wrong := 0;
                        for n in 0 to s.b * 512 - 1 loop
                            if emmc_memory.read(s.a * 512 + n) /= test_byte(n, s.c) then
                                wrong := wrong + 1;
                            end if;
                        end loop;
                        check_equal(wrong, 0, at_step & "wrong bytes in the card from sector " & integer'image(s.a));
                        next_step;

                    WHEN pio_read =>
                        -- a block when the present state tells of one, a word a read
                        case part is
                            when 0 => bus_read(r_present);  part <= 1;
                            when 1 => part <= 2;
                            when 2 =>
                                if bus_data(11) = '1' then
                                    part <= 3;
                                else
                                    check(step_clocks < 4_000_000, at_step & "a block to read from the buffer");
                                    part <= 0;
                                end if;
                            when 3 => bus_read(r_buffer);  part <= 4;
                            when 4 => part <= 5;
                            when others =>
                                check_equal(bus_data, card_word(s.a, counted),
                                            at_step & "word " & integer'image(counted) & " from the buffer");
                                counted <= counted + 1;
                                if counted + 1 = 128 * s.b then
                                    counted <= 0;
                                    next_step;
                                elsif (counted + 1) mod 128 = 0 then
                                    part <= 0;
                                else
                                    part <= 3;
                                end if;
                        end case;

                    WHEN pio_write =>
                        case part is
                            when 0 => bus_read(r_present);  part <= 1;
                            when 1 => part <= 2;
                            when 2 =>
                                if bus_data(10) = '1' then
                                    part <= 3;
                                else
                                    check(step_clocks < 4_000_000, at_step & "room for a block in the buffer");
                                    part <= 0;
                                end if;
                            when others =>
                                bus_write(r_buffer, test_word(counted, s.b));
                                counted <= counted + 1;
                                if counted + 1 = 128 * s.a then
                                    counted <= 0;
                                    next_step;
                                elsif (counted + 1) mod 128 = 0 then
                                    part <= 0;
                                end if;
                        end case;

                    WHEN control =>
                        case s.a is
                            when control_no_response        => model_control.no_response <= s.b = 1;
                            when control_wrong_response_crc => model_control.wrong_response_crc <= s.b = 1;
                            when control_wrong_data_crc     => model_control.wrong_data_crc <= s.b = 1;
                            when control_no_crc_status      => model_control.no_crc_status <= s.b = 1;
                            when others =>
                                model_control.force_crc_status <= s.b = 1;
                                model_control.crc_status       <= "101";
                        end case;
                        next_step;

                    WHEN slow_memory =>
                        slow <= s.a = 1;
                        next_step;

                    WHEN expect_model =>
                        case s.a is
                            when model_commands => check_equal(status.commands, s.b, at_step & "commands the card took");
                            when model_illegal  => check_equal(status.illegal_commands, s.b, at_step & "commands the card refused");
                            when model_lines    => check_equal(status.lines, s.b, at_step & "the card's lines");
                            when model_timing   => check_equal(status.timing, s.b, at_step & "the card's timing");
                            when model_blocks_read => check_equal(status.blocks_read, s.b, at_step & "blocks the card sent");
                            when others         => check_equal(status.blocks_written, s.b, at_step & "blocks the card took");
                        end case;
                        next_step;

                    WHEN expect_held =>
                        check_equal(was_held, s.a = 1, at_step & "the card's clock held in a read");
                        clear_held <= true;
                        next_step;

                    WHEN expect_interrupt =>
                        check_equal(interrupt = '1', s.a = 1, at_step & "the interrupt's line");
                        next_step;

                    WHEN note_strobe | expect_strobe =>
                        if part = 0 then
                            bus_read(r_vendor + 12);
                            part <= 1;
                        elsif part = 1 then
                            if s.kind = expect_strobe then
                                -- a block of 512 bytes is 274 of the strobe's periods
                                check_equal(to_integer(unsigned(bus_data(15 downto 0)) - unsigned(strobe_noted(15 downto 0))) > 137,
                                            s.a = 1, at_step & "the probe's rising edges that found the strobe high: "
                                            & integer'image(to_integer(unsigned(bus_data(15 downto 0)) - unsigned(strobe_noted(15 downto 0)))));
                                check_equal(to_integer(unsigned(bus_data(31 downto 16)) - unsigned(strobe_noted(31 downto 16))) > 137,
                                            s.a = 0, at_step & "the probe's falling edges that found the strobe high");
                            end if;
                            strobe_noted <= bus_data;
                            next_step;
                        end if;

                    WHEN system_reset =>
                        if s.a = 1 then reset <= '1'; else reset <= '0'; end if;
                        next_step;

                    WHEN expect_owns_pins =>
                        check_equal(owns_pins = '1', s.a = 1, at_step & "the host has the pins");
                        next_step;

                    WHEN expect_rx_clock =>
                        -- the count read, and again 3000 clocks later
                        if part = 0 then
                            bus_read(r_vendor + 12);
                            part <= 1;
                        elsif part = 1 then
                            tries <= bus_data;
                            part  <= 2;
                        elsif part = 2 then
                            if step_clocks > 3000 then
                                bus_read(r_vendor + 12);
                                part <= 3;
                            end if;
                        else
                            check_equal(bus_data(31 downto 16) /= tries(31 downto 16), s.a = 1,
                                        at_step & "the receive clock's count moves");
                            next_step;
                        end if;

                    WHEN try_read =>
                        -- transfer complete without an error, or any error (the command's too)
                        if part = 0 then
                            bus_read(r_int_status);
                            part <= 1;
                        elsif part = 1 then
                            if (bus_data and x"FFFF8002") /= zero then
                                tries(s.a) <= '1' when (bus_data and x"FFFF8000") = zero else '0';
                                bus_write(r_int_status, ones);
                                part <= 2;
                            elsif step_clocks > 3000 then
                                tries(s.a) <= '0';         -- nothing came: a driver's own time limit
                                part <= 2;
                            else
                                part <= 0;
                            end if;
                        else
                            next_step;
                        end if;

                    WHEN expect_tries =>
                        check_equal(tries and s.mask, s.argument and s.mask, at_step & "the tries that read right");
                        next_step;

                    WHEN check_bus =>
                        check_equal(status.timing_errors, 0, at_step & "the host's bits near the card's clock edges");
                        check_equal(status.command_crc_errors, 0, at_step & "commands with a wrong CRC at the card");
                        check_equal(status.data_crc_errors, 0, at_step & "blocks with a wrong CRC at the card");
                        next_step;
                end CASE;
            end if;

        end if; -- rising_edge
    end process stimulus;

------------------------------------------------------------------------
    u_soc : entity work.emmc_host_soc
    generic map(g_fifo_address_bits => 8)
    port map(clock => host_clock, reset => reset,
             s_axi_aclk => simulator_clock, s_axi_awaddr => awaddr, s_axi_awvalid => awvalid,
             s_axi_awready => awready, s_axi_wdata => wdata, s_axi_wstrb => wstrb, s_axi_wvalid => wvalid,
             s_axi_wready => wready, s_axi_bresp => bresp, s_axi_bvalid => bvalid, s_axi_bready => bready,
             s_axi_araddr => araddr, s_axi_arvalid => arvalid, s_axi_arready => arready, s_axi_rdata => rdata,
             s_axi_rresp => rresp, s_axi_rvalid => rvalid, s_axi_rlast => rlast, s_axi_rready => rready,
             interrupt => interrupt, owns_pins => owns_pins,
             m_axi_clk => memory_clock, m_axi_awvalid => axi_out.awvalid, m_axi_awready => axi_in.awready,
             m_axi_awaddr => axi_out.awaddr, m_axi_awlen => axi_out.awlen, m_axi_awsize => axi_out.awsize,
             m_axi_awburst => axi_out.awburst, m_axi_wvalid => axi_out.wvalid, m_axi_wready => axi_in.wready,
             m_axi_wdata => axi_out.wdata, m_axi_wstrb => axi_out.wstrb, m_axi_wlast => axi_out.wlast,
             m_axi_bvalid => axi_in.bvalid, m_axi_bready => axi_out.bready, m_axi_bresp => axi_in.bresp,
             m_axi_arvalid => axi_out.arvalid, m_axi_arready => axi_in.arready, m_axi_araddr => axi_out.araddr,
             m_axi_arlen => axi_out.arlen, m_axi_arsize => axi_out.arsize, m_axi_arburst => axi_out.arburst,
             m_axi_rvalid => axi_in.rvalid, m_axi_rready => axi_out.rready, m_axi_rdata => axi_in.rdata,
             m_axi_rresp => axi_in.rresp, m_axi_rlast => axi_in.rlast,
             emmc_rstn => emmc_rstn, emmc_clk_HI => emmc_clk_HI, emmc_clk_LO => emmc_clk_LO,
             emmc_cmd_OUT_HI => emmc_cmd_OUT_HI, emmc_cmd_OUT_LO => emmc_cmd_OUT_LO, emmc_cmd_OE => emmc_cmd_OE,
             emmc_cmd_IN_HI => emmc_cmd_IN_HI, emmc_cmd_IN_LO => emmc_cmd_IN_LO,
             emmc_dat_OUT_HI => emmc_dat_OUT_HI, emmc_dat_OUT_LO => emmc_dat_OUT_LO, emmc_dat_OE => emmc_dat_OE,
             emmc_dat_IN_HI => emmc_dat_IN_HI, emmc_dat_IN_LO => emmc_dat_IN_LO,
             rx_clock => rx_clock, probe_clock => probe_clock, emmc_ds_IN_HI => emmc_ds_IN_HI, emmc_ds_IN_LO => emmc_ds_IN_LO, pll_SHIFT => pll_SHIFT,
             pll_SHIFT_SEL => pll_SHIFT_SEL, pll_SHIFT_ENA => pll_SHIFT_ENA);

    u_pins : entity work.emmc_card_pins_model
    port map(clock => host_clock, emmc_clk_HI => emmc_clk_HI, emmc_clk_LO => emmc_clk_LO,
             emmc_cmd_OUT_HI => emmc_cmd_OUT_HI, emmc_cmd_OUT_LO => emmc_cmd_OUT_LO, emmc_cmd_OE => emmc_cmd_OE,
             emmc_cmd_IN_HI => emmc_cmd_IN_HI, emmc_cmd_IN_LO => emmc_cmd_IN_LO,
             emmc_dat_OUT_HI => emmc_dat_OUT_HI, emmc_dat_OUT_LO => emmc_dat_OUT_LO, emmc_dat_OE => emmc_dat_OE,
             emmc_dat_IN_HI => emmc_dat_IN_HI, emmc_dat_IN_LO => emmc_dat_IN_LO,
             rx_clock => rx_clock, probe_clock => probe_clock, emmc_ds_IN_HI => emmc_ds_IN_HI, emmc_ds_IN_LO => emmc_ds_IN_LO, pll_SHIFT => pll_SHIFT, pll_SHIFT_SEL => pll_SHIFT_SEL,
             pll_SHIFT_ENA => pll_SHIFT_ENA,
             emmc_clk => emmc_clk, emmc_cmd => emmc_cmd, emmc_dat => emmc_dat, emmc_ds => emmc_ds);

    -- the card's outputs are one path, with the strobe or without: what leaves with the strobe in HS400 is
    -- valid where HS200's bits are (3 ns and 2 ns of change after the clock's edge: from 4.4 ns less 0.4)
    -- A read's first block 100 clocks after its command, 47 after the answer's end: in HS400 without the enhanced
    -- strobe the host turns its receive clock to the strobe in between (some 20 clocks of the 47).
    u_emmc : entity work.emmc_model
    generic map(g_hs400_delay => 4.4 ns, g_nac => 100)
    port map(clk => emmc_clk, cmd => emmc_cmd, dat => emmc_dat, ds => emmc_ds, control => model_control,
             status => status);

    u_ram : entity work.emmc_axi_ram_model
    port map(clock => memory_clock, slow => slow, axi_out => axi_out, axi_in => axi_in,
             write_bursts => write_bursts, read_bursts => read_bursts);

    -- the card's clock held by the host while a read's blocks come (the host's own signals)
    hold_watch : process(host_clock, clear_held)
        variable reading : boolean;
    begin
        if clear_held then
            was_held <= false;
        elsif rising_edge(host_clock) then
            reading := <<signal u_soc.u_host.u_sdhci.transfer_active : boolean>>
                       and <<signal u_soc.u_host.u_sdhci.is_read : boolean>>;
            if reading and not <<signal u_soc.u_host.u_sdhci.card_runs : boolean>> then
                was_held <= true;
            end if;
        end if;
    end process;
------------------------------------------------------------------------
end vunit_simulation;
