LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.emmc_host_pkg.all;
    use work.emmc_model_pkg.all;
    use work.emmc_model_memory_pkg.all;

-- The host's bus parts (clock, sampler, command, data out, data in) against the eMMC's model through the pins'
-- model (emmc_link): commands and answers, blocks read and written, in the modes the clocked path serves:
-- legacy at 400 kHz and 25 MHz, high speed at 50 MHz, HS200 at 200 MHz, on 1, 4 and 8 lines.
--
-- A test is a script: a row of steps (a command and what its answer must be, a rate, a block to read or write, a
-- check). The stimulus process does the script's step on each clock and goes to the next when the step is
-- through. The model counts the host's bits that change too near its clock's rising edges: none may.
entity emmc_link_tb is
  generic (runner_cfg : string;
           hs400_delay_ns  : real := 1.5;     -- the model's: the card's clock to its strobe and lines in HS400
           strobe_delay_ns : real := 1.25);   -- the pins': the strobe to the registers it clocks
end;

architecture vunit_simulation of emmc_link_tb is

    constant clock_period      : time    := 5 ns;
    constant simtime_in_clocks : integer := 20_000_000;     -- a script's limit

    signal simulator_clock     : std_logic := '0';
    signal simulation_counter  : natural   := 0;
    -----------------------------------
    -- simulation specific signals ----

    ------------------------------------------------------------------------
    -- the scripts
    type step_kinds is (
        stop,
        rate,                -- a: the half period, b: the receive latency
        cmd,                 -- a: the index; argument, response, checks, with_read, expect
        cmd1_until_ready,    -- CMD1 until the card is ready; a: the answers "not ready" there must be, -1 any
        expect_state,        -- a: the card's state in the last answer
        expect_bit,          -- a: the last answer's bit, b: its value
        expect_cid, expect_csd,
        await_busy,          -- the busy after the last answer has ended
        expect_min_clocks,   -- a: clocks of the card at least since the last command began
        expect_model,        -- a: the model's count or state (model_* below), b: its value
        check_bus,           -- nothing wrong at the card
        control,             -- a: what the model does wrong (control_* below), b: 1 on, 0 off
        hold,                -- a: 1 the card's clock held at random, 0 not
        phase,               -- a: the input registers' clock in steps of 625 ps
        pause,               -- a: clocks
        width,               -- a: the lines the host's data parts use
        mode,                -- a: 0 the clocked samples, 1 HS400 (blocks by the strobe, two bytes a clock),
                             --    2 HS400 with the enhanced strobe (the answers by the strobe too)
        begin_read,          -- a: blocks awaited, b: words a block; with the read command that follows
        await_read,          -- a: blocks ended
        await_read_or,       -- a: blocks ended, or b: clocks gone
        reset_read,
        check_read,          -- a: the sector, b: blocks: what was read is the memory, no errors
        check_ext_csd, check_ext_csd_hs400, check_tuning,
        expect_read_crc_errors,   -- a: how many
        expect_read_bad,     -- a CRC error or a block missing
        begin_write,         -- a: blocks, b: the salt of their test bytes
        write_blocks,        -- a: blocks, b: how each ends (write_* below)
        check_written,       -- a: the sector, b: blocks, c: the salt
        tuning_result,       -- a: the phase step whose read this was; noted, the read given up
        expect_window);      -- the phases that read right are five at least and one window

    type expects is (good, any, timeout, crc_error, no_crc_error, index_error, no_index_error);

    type step_record is record
        kind        : step_kinds;
        a, b, c     : integer;
        argument    : std_logic_vector(31 downto 0);
        response    : emmc_response_type;
        check_crc   : boolean;
        check_index : boolean;
        with_read   : boolean;
        expect      : expects;
    end record;
    type step_array is array (natural range <>) of step_record;

    constant model_commands : natural := 0;
    constant model_illegal  : natural := 1;
    constant model_lines    : natural := 2;
    constant model_timing   : natural := 3;
    constant model_blocks_read    : natural := 4;
    constant model_blocks_written : natural := 5;
    constant model_selected : natural := 6;

    constant control_no_response        : natural := 0;
    constant control_wrong_response_crc : natural := 1;
    constant control_wrong_data_crc     : natural := 2;
    constant control_no_crc_status      : natural := 3;
    constant control_refuse_blocks      : natural := 4;     -- CRC status 101

    constant write_good : natural := 0;
    constant write_status_error : natural := 1;
    constant write_no_status : natural := 2;

    constant rca  : std_logic_vector(31 downto 0) := x"00010000";
    constant zero : std_logic_vector(31 downto 0) := x"00000000";

    function step(kind : step_kinds; a, b, c : integer := 0) return step_array is
    begin
        return (0 => (kind => kind, a => a, b => b, c => c, argument => zero, response => no_response,
                      check_crc => false, check_index => false, with_read => false, expect => any));
    end function;

    function command(index : natural; argument : std_logic_vector(31 downto 0);
                     response : emmc_response_type := short_response; expect : expects := good;
                     with_read : boolean := false; check_crc : boolean := true;
                     check_index : boolean := true) return step_array is
    begin
        return (0 => (kind => cmd, a => index, b => 0, c => 0, argument => argument, response => response,
                      check_crc => check_crc, check_index => check_index, with_read => with_read,
                      expect => expect));
    end function;

    function sector_argument(n : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(n, 32));
    end function;

    -- from reset to the transfer state, in the standard's and Linux's order
    function initialise return step_array is
    begin
        return command(0, zero, no_response) & step(cmd1_until_ready, -1) & command(2, zero, long_response)
               & command(3, rca) & command(9, rca, long_response) & command(7, rca);
    end function;

    -- EXT_CSD's byte written, the busy after it awaited, the card back in the transfer state
    function switch(index, value : natural) return step_array is
    begin
        return command(6, x"03" & std_logic_vector(to_unsigned(index, 8)) & std_logic_vector(to_unsigned(value, 8))
                          & x"00", short_response_busy)
               & step(await_busy) & command(13, rca) & step(expect_state, 4);
    end function;

    function set_width(lines : positive) return step_array is
    begin
        case lines is
            when 8 => return switch(183, 2) & step(width, 8);
            when 4 => return switch(183, 1) & step(width, 4);
            when others => return switch(183, 0) & step(width, 1);
        end case;
    end function;

    function high_speed return step_array is
    begin
        return switch(185, 1) & step(rate, 2, 2);
    end function;

    function hs200 return step_array is
    begin
        return switch(185, 2) & step(rate, 0, 3);
    end function;

    -- at 25 MHz, initialised, on 8 lines in HS200
    function into_hs200 return step_array is
    begin
        return step(rate, 4, 3) & initialise & set_width(8) & hs200;
    end function;

    -- HS400 as Linux gets there: HS200 (where it tunes), back to high speed, two bytes a clock, HS400's timing,
    -- the clock to 200 MHz. The answers stay as in HS200.
    function into_hs400 return step_array is
    begin
        return into_hs200 & high_speed & switch(183, 6)
               & command(6, x"03B90300", short_response_busy) & step(await_busy)
               & step(rate, 0, 3) & step(mode, 1) & command(13, rca) & step(expect_state, 4)
               & step(expect_model, model_timing, 3);
    end function;

    -- with the enhanced strobe: from high speed straight to HS400, nothing tuned, the answers by the strobe
    function into_hs400_enhanced return step_array is
    begin
        return step(rate, 4, 3) & initialise & high_speed & switch(183, 16#86#)
               & command(6, x"03B90300", short_response_busy) & step(await_busy)
               & step(rate, 0, 3) & step(mode, 2) & command(13, rca) & step(expect_state, 4)
               & step(expect_model, model_timing, 3);
    end function;

    function read_command(sector, blocks : natural; expect : expects := good) return step_array is
    begin
        if blocks = 1 then
            return command(17, sector_argument(sector), short_response, expect, true);
        end if;
        return command(23, sector_argument(blocks), short_response, expect)
               & command(18, sector_argument(sector), short_response, expect, true);
    end function;

    function read_sectors(sector, blocks : natural) return step_array is
    begin
        return step(begin_read, blocks, 256) & read_command(sector, blocks) & step(await_read, blocks)
               & step(check_read, sector, blocks);
    end function;

    function write_command(sector, blocks : natural) return step_array is
    begin
        if blocks = 1 then
            return command(24, sector_argument(sector));
        end if;
        return command(23, sector_argument(blocks)) & command(25, sector_argument(sector));
    end function;

    function write_sectors(sector, blocks, salt : natural) return step_array is
    begin
        return step(begin_write, blocks, salt) & write_command(sector, blocks) & step(write_blocks, blocks, write_good)
               & step(check_written, sector, blocks, salt);
    end function;

    ----
    constant initialises_script : step_array :=
        step(rate, 250, 3)
        & command(0, zero, no_response, no_crc_error)
        -- CMD1's answer has no CRC and no index; the model answers "not ready" twice
        & step(cmd1_until_ready, 2)
        & command(2, zero, long_response) & step(expect_cid)
        & command(3, rca) & step(expect_state, 2)
        & command(9, rca, long_response) & step(expect_csd)
        & command(7, rca) & step(expect_state, 3)
        & command(13, rca) & step(expect_state, 4)
        & step(expect_model, model_selected, 1) & step(expect_model, model_commands, 9)
        & step(expect_model, model_illegal, 0) & step(check_bus);

    -- at each rate the card's clock is high and low for its half periods, whatever enable and run do: the
    -- widths are measured at the pin (wrong_pulses)
    function clock_script return step_array is
        variable s : step_array(0 to 4 * 6 - 1);
    begin
        for half in 0 to 5 loop
            s(4 * half to 4 * half + 3) := step(rate, half, 3) & step(hold, 1) & step(pause, 4000) & step(hold, 0);
        end loop;
        return s & step(expect_min_clocks, 1000);
    end function;

    constant missing_answer_script : step_array :=
        step(rate, 4, 3) & initialise
        & step(control, control_no_response, 1)
        & command(13, rca, short_response, timeout)
        & step(expect_min_clocks, 48 + 64)             -- the card's 64 clocks for an answer were waited
        & step(control, control_no_response, 0)
        -- a command the card does not know
        & command(5, zero, short_response, timeout)
        & step(expect_model, model_illegal, 1)
        & command(13, rca) & step(expect_bit, 22, 1)   -- the status tells of the illegal command
        & step(check_bus);

    constant wrong_answer_script : step_array :=
        step(rate, 4, 3) & initialise
        & step(control, control_wrong_response_crc, 1)
        & command(13, rca, short_response, crc_error)
        & command(13, rca, short_response, no_crc_error, false, false, true)   -- the CRC not to be checked
        & step(control, control_wrong_response_crc, 0)
        & command(13, rca)
        -- CMD1's answer carries 63 as its index
        & command(0, zero, no_response)
        & command(1, x"40FF8080", short_response, index_error, false, false, true)
        & command(1, x"40FF8080", short_response, no_index_error, false, false, false)
        & step(check_bus);

    constant busy_script : step_array :=
        step(rate, 4, 3) & initialise
        & command(6, x"03B70200", short_response_busy)      -- EXT_CSD 183: 8 lines
        & step(expect_model, model_lines, 1)                -- the switch does not count before its busy ends
        & step(await_busy)
        & step(expect_min_clocks, 48 + 80)                  -- the model's 80 clocks of busy
        & step(pause, 200)
        & step(expect_model, model_lines, 8)
        -- an answer with busy where the card is not busy any more when the answer ends
        & command(12, zero, short_response_busy) & step(await_busy)
        & step(check_bus);

    constant reads_script : step_array :=
        step(rate, 4, 3) & initialise
        -- EXT_CSD on one line
        & step(begin_read, 1, 256) & command(8, zero, short_response, good, true) & step(await_read, 1)
        & step(check_ext_csd)
        & read_sectors(3, 1)
        & set_width(4) & read_sectors(5, 1) & read_sectors(6, 3)
        & set_width(8) & read_sectors(9, 2)
        & high_speed & read_sectors(11, 1) & read_sectors(12, 4)
        & set_width(4) & read_sectors(20, 2)
        & set_width(8) & hs200 & step(expect_model, model_timing, 2)
        & read_sectors(30, 1) & read_sectors(31, 8)
        -- the tuning block
        & step(begin_read, 1, 64) & command(21, zero, short_response, good, true) & step(await_read, 1)
        & step(check_tuning)
        & step(expect_model, model_blocks_read, 25) & step(check_bus);

    constant writes_script : step_array :=
        step(rate, 4, 3) & initialise
        & write_sectors(2, 1, 1)
        & set_width(4) & write_sectors(4, 2, 2)
        & set_width(8) & write_sectors(8, 1, 3)
        & high_speed & write_sectors(10, 3, 4)
        & set_width(4) & write_sectors(14, 1, 5)
        & set_width(8) & hs200 & write_sectors(16, 1, 6) & write_sectors(17, 6, 7)
        & step(check_written, 2, 1, 1)                      -- the first block still
        & step(expect_model, model_blocks_written, 15)
        & read_sectors(17, 6)                               -- and back through the host
        & step(check_bus);

    constant data_errors_script : step_array :=
        into_hs200
        -- a read block with a wrong CRC
        & step(control, control_wrong_data_crc, 1)
        & step(begin_read, 1, 256) & read_command(3, 1) & step(await_read, 1) & step(expect_read_crc_errors, 1)
        & step(control, control_wrong_data_crc, 0)
        & read_sectors(3, 1)
        -- a written block the card refuses
        & step(control, control_refuse_blocks, 1)
        & step(begin_write, 1, 8) & write_command(4, 1) & step(write_blocks, 1, write_status_error)
        & step(control, control_refuse_blocks, 0)
        -- and one it does not answer at all
        & step(control, control_no_crc_status, 1)
        & step(begin_write, 1, 8) & write_command(5, 1) & step(write_blocks, 1, write_no_status)
        & step(control, control_no_crc_status, 0)
        & write_sectors(6, 1, 9);

    -- The card's clock stopped and started at random through reads and writes: nothing lost or doubled. A latency
    -- one clock short reads the same (the card holds its bit while the clock stands); any other loses or doubles
    -- bits at the holds, though it reads right without them: what a calibration of the latency can go by.
    function held_script return step_array is
        constant wrong : integer_vector(0 to 3) := (0, 1, 4, 5);
        constant each  : step_array :=
            step(rate, 0, 0) & read_sectors(60, 2)
            & step(hold, 1) & step(begin_read, 2, 256) & read_command(60, 2, any) & step(await_read_or, 2, 40000)
            & step(hold, 0) & step(pause, 4000) & step(expect_read_bad) & step(reset_read)
            -- the card may be left in the middle of its blocks
            & command(12, zero, short_response_busy, any) & step(pause, 4000);
        variable s : step_array(0 to wrong'length * each'length - 1);
    begin
        for i in wrong'range loop
            s(i * each'length to (i + 1) * each'length - 1) := each;
            s(i * each'length).b := wrong(i);
        end loop;
        return into_hs200
               & step(hold, 1) & read_sectors(40, 6) & write_sectors(50, 4, 11) & command(13, rca) & step(hold, 0)
               & step(rate, 0, 2) & step(hold, 1) & read_sectors(60, 4) & step(hold, 0)
               & step(check_bus)
               & s;
    end function;

    -- The input registers' clock moved through the period in the PLL's steps of 625 ps, the tuning block read at
    -- each: the phases that read it right are one window, as a tuning expects.
    function phases_script return step_array is
        constant each : step_array :=
            step(phase, 0) & step(pause, 20) & step(begin_read, 1, 64)
            & command(21, zero, short_response, any, true) & step(tuning_result, 0, 4000) & step(pause, 400);
        variable s : step_array(0 to 8 * each'length - 1);
    begin
        for i in 0 to 7 loop
            s(i * each'length to (i + 1) * each'length - 1) := each;
            s(i * each'length).a := i;
            s(i * each'length + 4).a := i;
        end loop;
        return into_hs200 & s & step(expect_window);
    end function;

    -- HS400: reads and writes, the errors, and the card's clock held (the strobe stands with it)
    function hs400_script(start : step_array) return step_array is
    begin
        return start
               & step(begin_read, 1, 256) & command(8, zero, short_response, good, true) & step(await_read, 1)
               & step(check_ext_csd_hs400)
               & read_sectors(70, 1) & read_sectors(71, 8)
               & write_sectors(80, 1, 21) & write_sectors(81, 5, 22)
               & read_sectors(80, 6)
               & command(13, rca) & step(expect_state, 4)
               -- a missing answer
               & step(control, control_no_response, 1) & command(13, rca, short_response, timeout)
               & step(control, control_no_response, 0)
               -- a read block with a wrong CRC (of its falling edge bits)
               & step(control, control_wrong_data_crc, 1)
               & step(begin_read, 1, 256) & read_command(70, 1) & step(await_read, 1) & step(expect_read_crc_errors, 1)
               & step(control, control_wrong_data_crc, 0)
               -- a written block refused, and one not answered
               & step(control, control_refuse_blocks, 1)
               & step(begin_write, 1, 8) & write_command(90, 1) & step(write_blocks, 1, write_status_error)
               & step(control, control_refuse_blocks, 0)
               & step(control, control_no_crc_status, 1)
               & step(begin_write, 1, 8) & write_command(91, 1) & step(write_blocks, 1, write_no_status)
               & step(control, control_no_crc_status, 0)
               -- the clock held
               & step(hold, 1) & read_sectors(100, 6) & write_sectors(110, 4, 23) & read_sectors(110, 4)
               & command(13, rca) & step(hold, 0)
               & step(check_bus);
    end function;

    type tests is (initialises, whole_periods, missing_answer, wrong_answer, busy, reads, writes, data_errors, held,
                   phases, hs400_plain, hs400_enhanced);
    constant max_steps : positive := 400;
    type script_table is array (tests) of step_array(0 to max_steps - 1);

    function padded(s : step_array) return step_array is
        variable p : step_array(0 to max_steps - 1) := (others => step(stop)(0));
    begin
        assert s'length < max_steps report "a script of " & integer'image(s'length) & " steps" severity failure;
        p(0 to s'length - 1) := s;
        return p;
    end function;

    constant scripts : script_table := (
        initialises    => padded(initialises_script),
        whole_periods  => padded(clock_script),
        missing_answer => padded(missing_answer_script),
        wrong_answer   => padded(wrong_answer_script),
        busy           => padded(busy_script),
        reads          => padded(reads_script),
        writes         => padded(writes_script),
        data_errors    => padded(data_errors_script),
        held           => padded(held_script),
        phases         => padded(phases_script),
        hs400_plain    => padded(hs400_script(into_hs400)),
        hs400_enhanced => padded(hs400_script(into_hs400_enhanced)));

    signal test     : tests := initialises;
    signal running  : boolean := false;
    signal finished : boolean := false;
    signal pc       : natural := 0;        -- the script's step
    signal part     : natural := 0;        -- of a step that takes several clocks
    signal step_clocks : natural := 0;
    signal counted  : natural := 0;

    ------------------------------------------------------------------------
    -- the parts under test
    signal clock_in    : emmc_clock_in_record := emmc_clock_in_init;
    signal rx_latency  : natural range 0 to max_rx_latency := 3;
    signal rx_phase    : time := 2 ns;
    signal hs400, enhanced : boolean := false;
    signal strobes     : emmc_clock_strobes_record;
    signal command_in  : emmc_command_in_record := emmc_command_in_init;
    signal command_out : emmc_command_out_record;
    signal write_in    : emmc_data_out_in_record := emmc_data_out_in_init;
    signal write_out   : emmc_data_out_out_record;
    signal read_in     : emmc_data_in_in_record := emmc_data_in_in_init;
    signal read_out    : emmc_data_in_out_record;
    signal model_control : emmc_model_control_record := emmc_model_control_init;
    signal status      : emmc_model_status_record;
    signal card_clock  : std_logic;

    signal enable      : boolean := false;
    signal half_period : natural range 0 to max_half_period := 250;
    signal card_runs   : boolean := true;
    signal hold_clock  : boolean := false;
    signal hold_count  : natural := 0;
    signal hold_seed   : natural := 12345;
    signal card_clocks : natural := 0;
    signal clock_mark  : natural := 0;      -- card_clocks as the last command began
    signal wrong_pulses : natural := 0;
    signal busy_seen   : boolean := false;

    -- the blocks out: test bytes by their place and a salt
    signal write_start : boolean := false;
    signal data_width  : emmc_bus_width := one_line;
    signal send_index, send_count, send_salt : natural := 0;
    signal send_reset  : boolean := false;

    -- the blocks in
    type word_array is array (0 to 8191) of std_logic_vector(15 downto 0);
    signal received       : word_array := (others => (others => '0'));
    signal received_count : natural := 0;
    signal receive_reset  : boolean := false;
    signal read_start, read_reset : boolean := false;
    signal read_blocks    : natural := 0;
    signal read_words     : block_words_range := 256;
    signal read_done_count, read_crc_errors, read_end_errors : natural := 0;

    signal passes : std_logic_vector(0 to 7) := (others => '0');   -- the phase steps that read the tuning block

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

        while test_suite loop
            if run("initialises_the_card_at_400_khz") then
                test <= initialises;
            elsif run("the_card_clock_has_whole_periods") then
                test <= whole_periods;
            elsif run("a_missing_answer_is_a_timeout") then
                test <= missing_answer;
            elsif run("a_wrong_answer_is_told") then
                test <= wrong_answer;
            elsif run("busy_after_an_answer_is_awaited") then
                test <= busy;
            elsif run("reads_in_each_mode_and_width") then
                test <= reads;
            elsif run("writes_in_each_mode_and_width") then
                test <= writes;
            elsif run("data_errors_are_told") then
                test <= data_errors;
            elsif run("the_card_clock_held_in_hs200") then
                test <= held;
            elsif run("hs200_reads_over_the_receive_phases") then
                test <= phases;
            elsif run("hs400_reads_and_writes_by_the_strobe") then
                test <= hs400_plain;
            elsif run("hs400_with_the_enhanced_strobe") then
                test <= hs400_enhanced;
            end if;
            running <= true;
            wait until finished for simtime_in_clocks*clock_period;
            check(finished, "the script ran to its end: it stands at step " & integer'image(pc) & ", "
                  & step_kinds'image(scripts(test)(pc).kind));
            check_equal(wrong_pulses, 0, "high or low times of the card's clock that are not its half period");
        end loop;

        test_runner_cleanup(runner); -- Simulation ends here
        wait;
    end process simtime;

    simulator_clock <= not simulator_clock after clock_period/2.0;

------------------------------------------------------------------------

    stimulus : process(simulator_clock)
        variable s     : step_record;
        variable wrong : natural;
        variable ok    : boolean;
        variable first, last, passing : natural;

        procedure next_step is
        begin
            pc          <= pc + 1;
            part        <= 0;
            step_clocks <= 0;
        end procedure;

        impure function received_byte(n : natural) return natural is
        begin
            if n mod 2 = 0 then
                return to_integer(unsigned(received(n / 2)(7 downto 0)));
            end if;
            return to_integer(unsigned(received(n / 2)(15 downto 8)));
        end function;

        impure function at_step return string is
        begin
            return "step " & integer'image(pc) & ": ";
        end function;

        -- the answer that has just come against what the step expects
        procedure check_answer(expect : expects; index : natural) is
            constant what : string := at_step & "CMD" & integer'image(index);
        begin
            case expect is
                when good =>
                    check(not command_out.timeout, what & ": answered");
                    check(not command_out.crc_error, what & ": the answer's CRC");
                    check(not command_out.end_bit_error, what & ": the answer's end bit");
                    check(not command_out.index_error, what & ": the answer's index");
                when timeout        => check(command_out.timeout, what & ": a timeout");
                when crc_error      => check(command_out.crc_error and not command_out.timeout, what & ": a wrong CRC told");
                when no_crc_error   => check(not command_out.crc_error and not command_out.timeout, what & ": no CRC error");
                when index_error    => check(command_out.index_error, what & ": a wrong index told");
                when no_index_error => check(not command_out.index_error, what & ": no index error");
                when any            => null;
            end case;
        end procedure;

        procedure send_command(index : natural; argument : std_logic_vector(31 downto 0);
                               response : emmc_response_type; check_crc, check_index, with_read : boolean) is
        begin
            command_in <= (start => true, index => index, argument => argument, response => response,
                           check_crc => check_crc, check_index => check_index, reset => false);
            read_start <= with_read;
            clock_mark <= card_clocks;
            busy_seen  <= false;
        end procedure;
    begin
        if rising_edge(simulator_clock) then
            simulation_counter <= simulation_counter + 1;

            command_in.start <= false;
            read_start       <= false;
            read_reset       <= false;
            receive_reset    <= false;
            write_start      <= false;
            send_reset       <= false;

            if command_out.busy_done then
                busy_seen <= true;
            end if;
            if strobes.rise then
                card_clocks <= card_clocks + 1;
            end if;

            -- the card's clock held: runs and holds of one to eight clocks
            if not hold_clock then
                card_runs <= true;
            elsif hold_count /= 0 then
                hold_count <= hold_count - 1;
            else
                card_runs  <= not card_runs;
                hold_seed  <= (hold_seed * 1021 + 12345) mod 2**20;
                hold_count <= (hold_seed / 16) mod 8;
            end if;

            -- the words to the card as they are taken
            if send_reset then
                send_index <= 0;
            elsif write_out.data_ready and send_index < send_count then
                send_index <= send_index + 1;
            end if;

            -- the words from the card, and the blocks' ends
            if receive_reset then
                received_count  <= 0;
                read_done_count <= 0;
                read_crc_errors <= 0;
                read_end_errors <= 0;
            else
                if read_out.data_valid then
                    received(received_count mod 8192) <= read_out.data;
                    received_count <= received_count + 1;
                end if;
                if read_out.done then
                    read_done_count <= read_done_count + 1;
                    if read_out.crc_error then
                        read_crc_errors <= read_crc_errors + 1;
                    end if;
                    if read_out.end_bit_error then
                        read_end_errors <= read_end_errors + 1;
                    end if;
                end if;
            end if;

            -- the script
            if running and not finished then
                s := scripts(test)(pc);
                step_clocks <= step_clocks + 1;

                CASE s.kind is
                    WHEN stop =>
                        finished <= true;

                    WHEN rate =>
                        -- the clock off, the rate changed when no period is under way, the clock on
                        if part = 0 then
                            enable <= false;
                            part   <= 1;
                        elsif part = 1 then
                            if strobes.is_idle and step_clocks > 2 then
                                half_period <= s.a;
                                rx_latency  <= s.b;
                                part        <= 2;
                            end if;
                        else
                            enable <= true;
                            next_step;
                        end if;

                    WHEN cmd =>
                        if part = 0 then
                            if not command_out.is_busy then
                                send_command(s.a, s.argument, s.response, s.check_crc, s.check_index, s.with_read);
                                part <= 1;
                            end if;
                        elsif command_out.done then
                            check_answer(s.expect, s.a);
                            next_step;
                        end if;

                    WHEN cmd1_until_ready =>
                        if part = 0 then
                            if not command_out.is_busy then
                                send_command(1, x"40FF8080", short_response, false, false, false);
                                part <= 1;
                            end if;
                        elsif command_out.done then
                            check_answer(good, 1);
                            if command_out.response(31) = '1' then
                                if s.a >= 0 then
                                    check_equal(counted, s.a, at_step & "CMD1s answered not ready");
                                end if;
                                check_equal(command_out.response(31 downto 0), model_ocr, at_step & "the OCR");
                                counted <= 0;
                                next_step;
                            else
                                check(counted < 10, at_step & "the card became ready");
                                counted <= counted + 1;
                                part    <= 0;
                            end if;
                        end if;

                    WHEN expect_state =>
                        check_equal(to_integer(unsigned(command_out.response(12 downto 9))), s.a,
                                    at_step & "the card's state in the answer");
                        next_step;

                    WHEN expect_bit =>
                        check_equal(command_out.response(s.a) = '1', s.b = 1,
                                    at_step & "the answer's bit " & integer'image(s.a));
                        next_step;

                    WHEN expect_cid =>
                        check_equal(command_out.response, model_cid, at_step & "the CID");
                        next_step;

                    WHEN expect_csd =>
                        check_equal(command_out.response, model_csd, at_step & "the CSD");
                        next_step;

                    WHEN await_busy =>
                        if busy_seen or command_out.busy_done then
                            next_step;
                        end if;

                    WHEN expect_min_clocks =>
                        check(card_clocks - clock_mark >= s.a, at_step & "clocks of the card since the command began: "
                              & integer'image(card_clocks - clock_mark) & ", to be " & integer'image(s.a) & " at least");
                        next_step;

                    WHEN expect_model =>
                        case s.a is
                            when model_commands => check_equal(status.commands, s.b, at_step & "commands the card took");
                            when model_illegal  => check_equal(status.illegal_commands, s.b, at_step & "commands the card refused");
                            when model_lines    => check_equal(status.lines, s.b, at_step & "the card's lines");
                            when model_timing   => check_equal(status.timing, s.b, at_step & "the card's timing");
                            when model_blocks_read    => check_equal(status.blocks_read, s.b, at_step & "blocks the card sent");
                            when model_blocks_written => check_equal(status.blocks_written, s.b, at_step & "blocks the card took");
                            when others         => check_equal(status.is_selected, s.b = 1, at_step & "the card selected");
                        end case;
                        next_step;

                    WHEN check_bus =>
                        check_equal(status.timing_errors, 0, at_step & "the host's bits near the card's clock edges");
                        check_equal(status.command_crc_errors, 0, at_step & "commands with a wrong CRC at the card");
                        check_equal(status.data_crc_errors, 0, at_step & "blocks with a wrong CRC at the card");
                        next_step;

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

                    WHEN hold =>
                        hold_clock <= s.a = 1;
                        next_step;

                    WHEN phase =>
                        rx_phase <= 0.3 ns + s.a * 0.625 ns;
                        next_step;

                    WHEN pause =>
                        if step_clocks >= s.a then
                            next_step;
                        end if;

                    WHEN width =>
                        case s.a is
                            when 8 => data_width <= eight_lines;
                            when 4 => data_width <= four_lines;
                            when others => data_width <= one_line;
                        end case;
                        next_step;

                    WHEN mode =>
                        hs400    <= s.a /= 0;
                        enhanced <= s.a = 2;
                        next_step;

                    WHEN begin_read =>
                        receive_reset <= true;
                        read_blocks   <= s.a;
                        read_words    <= s.b;
                        next_step;

                    WHEN await_read =>
                        if read_done_count = s.a then
                            next_step;
                        end if;

                    WHEN await_read_or =>
                        if read_done_count = s.a or step_clocks >= s.b then
                            next_step;
                        end if;

                    WHEN reset_read =>
                        read_reset <= true;
                        next_step;

                    WHEN check_read =>
                        check_equal(read_done_count, s.b, at_step & "blocks ended");
                        check_equal(received_count, s.b * 256, at_step & "words");
                        check_equal(read_crc_errors, 0, at_step & "CRC errors");
                        check_equal(read_end_errors, 0, at_step & "end bit errors");
                        wrong := 0;
                        for n in 0 to s.b * 512 - 1 loop
                            if received_byte(n) /= emmc_memory.read(s.a * 512 + n) then
                                wrong := wrong + 1;
                            end if;
                        end loop;
                        check_equal(wrong, 0, at_step & "wrong bytes read from sector " & integer'image(s.a));
                        next_step;

                    WHEN check_ext_csd | check_ext_csd_hs400 =>
                        check_equal(read_crc_errors, 0, at_step & "EXT_CSD: its CRC");
                        check_equal(received_count, 256, at_step & "EXT_CSD: words");
                        wrong := 0;
                        for n in 0 to 511 loop
                            -- in HS400 the bytes the switches wrote: the timing, and the bus width
                            if s.kind = check_ext_csd_hs400 and n = 185 then
                                check_equal(received_byte(n), 3, at_step & "EXT_CSD: HS_TIMING");
                            elsif s.kind = check_ext_csd_hs400 and n = 183 then
                                check_equal(received_byte(n) mod 16, 6, at_step & "EXT_CSD: the bus width");
                            elsif received_byte(n) /= ext_csd_reset(n) then
                                wrong := wrong + 1;
                            end if;
                        end loop;
                        check_equal(wrong, 0, at_step & "EXT_CSD: wrong bytes");
                        check_equal(received_byte(196), 16#57#, at_step & "EXT_CSD: the device type");
                        next_step;

                    WHEN check_tuning =>
                        check_equal(read_crc_errors, 0, at_step & "the tuning block's CRC");
                        check_equal(received_count, 64, at_step & "the tuning block's words");
                        wrong := 0;
                        for n in 0 to 127 loop
                            if received_byte(n) /= tuning_byte(8, n) then
                                wrong := wrong + 1;
                            end if;
                        end loop;
                        check_equal(wrong, 0, at_step & "the tuning block: wrong bytes");
                        next_step;

                    WHEN expect_read_crc_errors =>
                        check_equal(read_crc_errors, s.a, at_step & "read blocks with a wrong CRC told");
                        next_step;

                    WHEN expect_read_bad =>
                        check(read_crc_errors > 0 or read_done_count < read_blocks,
                              at_step & "a held read with a latency of " & integer'image(rx_latency) & " is not right");
                        next_step;

                    WHEN begin_write =>
                        send_reset <= true;
                        send_count <= s.a * 256;
                        send_salt  <= s.b;
                        counted    <= 0;
                        next_step;

                    WHEN write_blocks =>
                        if part = 0 then
                            write_start <= true;
                            part        <= 1;
                        elsif write_out.done then
                            case s.b is
                                when write_good =>
                                    check(not write_out.status_error, at_step & "the CRC status");
                                    check(not write_out.no_status, at_step & "a CRC status came");
                                when write_status_error =>
                                    check(write_out.status_error and not write_out.no_status,
                                          at_step & "a CRC status of 101 told, as a status that came");
                                when others =>
                                    check(write_out.no_status, at_step & "a missing CRC status told");
                            end case;
                            check(not write_out.underrun, at_step & "the words were there");
                            if counted + 1 = s.a then
                                counted <= 0;
                                next_step;
                            else
                                counted <= counted + 1;
                                part    <= 0;
                            end if;
                        end if;

                    WHEN check_written =>
                        wrong := 0;
                        for n in 0 to s.b * 512 - 1 loop
                            if emmc_memory.read(s.a * 512 + n) /= test_byte(n, s.c) then
                                wrong := wrong + 1;
                            end if;
                        end loop;
                        check_equal(wrong, 0, at_step & "wrong bytes in the card's memory from sector " & integer'image(s.a));
                        next_step;

                    WHEN tuning_result =>
                        -- the command's answer came with the step before; the block within b clocks, or not
                        if part = 0 then
                            ok := not (command_out.timeout or command_out.crc_error or command_out.end_bit_error);
                            if ok then passes(s.a) <= '1'; else passes(s.a) <= '0'; end if;
                            part <= 1;
                        elsif read_done_count = 1 or step_clocks >= s.b then
                            if read_done_count /= 1 or read_crc_errors /= 0 then
                                passes(s.a) <= '0';
                            end if;
                            read_reset <= true;        -- a block that never came is given up
                            next_step;
                        end if;

                    WHEN expect_window =>
                        passing := 0;
                        first   := 8;
                        last    := 0;
                        for i in passes'range loop
                            if passes(i) = '1' then
                                passing := passing + 1;
                                if i < first then first := i; end if;
                                last := i;
                            end if;
                        end loop;
                        info("the phase steps that read the tuning block: " & to_string(passes));
                        check(passing >= 5, at_step & "phases that read the tuning block: " & integer'image(passing));
                        check_equal(last - first + 1, passing, at_step & "the passing phases are one window");
                        next_step;
                end CASE;
            end if;

        end if; -- rising_edge
    end process stimulus;

    clock_in <= (enable => enable, run => card_runs, half_period => half_period);

    write_in <= (start => write_start, width => data_width, ddr => hs400, words => 256,
                 data => std_logic_vector(to_unsigned(test_byte(2 * send_index + 1, send_salt), 8))
                         & std_logic_vector(to_unsigned(test_byte(2 * send_index, send_salt), 8)),
                 data_valid => send_index < send_count, reset => false);

    -- more is held until the last block of a read is under way
    read_in <= (start => read_start, more => read_done_count + 1 < read_blocks, width => data_width,
                ddr => hs400, words => read_words, reset => read_reset);

    -- the card's clock at its pin: high for the half period exactly, low for it at least
    pulses : process(card_clock)
        variable rose, fell : time := 0 ns;
        variable half : time;
    begin
        if half_period = 0 then half := clock_period / 2; else half := half_period * clock_period; end if;
        if rising_edge(card_clock) then
            rose := now;
            if fell > 0 ns and now - fell < half then
                wrong_pulses <= wrong_pulses + 1;
            end if;
        elsif falling_edge(card_clock) then
            fell := now;
            if now - rose /= half then
                wrong_pulses <= wrong_pulses + 1;
            end if;
        end if;
    end process;
------------------------------------------------------------------------
    u_link : entity work.emmc_link
    generic map(g_hs400_delay => hs400_delay_ns * 1 ns, g_strobe_delay => strobe_delay_ns * 1 ns)
    port map(clock => simulator_clock, clock_in => clock_in, rx_latency => rx_latency, rx_phase => rx_phase,
             hs400 => hs400, enhanced => enhanced,
             strobes => strobes, command_in => command_in, command_out => command_out, write_in => write_in,
             write_out => write_out, read_in => read_in, read_out => read_out, model_control => model_control,
             model_status => status, card_clock => card_clock);

------------------------------------------------------------------------
end vunit_simulation;
