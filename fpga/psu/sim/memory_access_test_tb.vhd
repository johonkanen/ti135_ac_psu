library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.axi_master_pkg.all;

-- memory_access_test from the register bus as psud or a script on the card uses it, through memory_access_cdc
-- and axi_master into axi_memory_model: a word written and read, a block of the counting pattern written and
-- checked by a block read, a check that finds every word changed, a whole page, and the blocks the master
-- refuses.
entity memory_access_test_tb is
    generic(runner_cfg : string);
end entity memory_access_test_tb;

architecture sim of memory_access_test_tb is

    constant base          : natural := 1380;
    constant first_address : unsigned(31 downto 0) := x"1f000000";
    constant beats         : positive := 512;                      -- two pages
    constant last_address  : unsigned(31 downto 0) := first_address + 16*beats - 1;

    signal clock, memory_clock : std_logic := '0';
    signal reset : std_logic := '1';
    signal bus_in, bus_out : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_read_data : std_logic_vector(31 downto 0);
    signal bus_read_done : boolean := false;

    signal user_request, memory_request   : memory_request_record;
    signal user_response, memory_response : memory_response_record;
    signal axi_out : axi_master_out_record;
    signal axi_in  : axi_master_in_record;
    signal peek_beat : natural := 0;
    signal peek_data : std_logic_vector(127 downto 0);
    signal beats_written : natural;

begin

    clock        <= not clock after 4 ns;          -- 125 MHz, the PSU logic's
    memory_clock <= not memory_clock after 2.5 ns; -- 200 MHz, the memory port's
    reset <= '0' after 50 ns;

    dut : entity work.memory_access_test
    generic map(g_base_address => base)
    port map(clock, bus_in, bus_out, user_request, user_response);

    cdc : entity work.memory_access_cdc
    port map(clock, user_request, user_response, memory_clock, memory_request, memory_response);

    master : entity work.axi_master
    generic map(g_first_address => first_address, g_last_address => last_address)
    port map(memory_clock, reset, memory_request, memory_response, axi_out, axi_in);

    memory : entity work.axi_memory_model
    generic map(g_first_address => first_address, g_beats => beats)
    port map(memory_clock, axi_out, axi_in, peek_beat, peek_data, beats_written);

    capture_bus_reads : process(clock)
    begin
        if rising_edge(clock) then
            bus_read_done <= false;
            if write_to_address_is_requested(bus_out, 0) then
                bus_read_data <= get_slv_data(bus_out);
                bus_read_done <= true;
            end if;
        end if;
    end process;

    main : process
        procedure bus_write(address : natural; data : unsigned(31 downto 0)) is
        begin
            wait until rising_edge(clock);
            write_data_to_address(bus_in, address, std_logic_vector(data));
            wait until rising_edge(clock);
            init_bus(bus_in);
        end procedure;

        procedure bus_read(address : natural; data : out unsigned(31 downto 0)) is
        begin
            wait until rising_edge(clock);
            request_data_from_address(bus_in, address);
            wait until rising_edge(clock);
            init_bus(bus_in);
            wait until rising_edge(clock) and bus_read_done for 1 us;
            check(bus_read_done, "no response from " & integer'image(address));
            data := unsigned(bus_read_data);
        end procedure;

        variable status : unsigned(31 downto 0);
        variable value  : unsigned(31 downto 0);

        -- a block (1: write, 2: read and check) and its end: the status after it
        procedure run_block(address : unsigned(31 downto 0); count : natural; pattern : unsigned(31 downto 0);
                            command : natural) is
            variable finished : unsigned(15 downto 0);
        begin
            bus_read(base + 7, status);
            finished := status(31 downto 16);
            bus_write(base + 4, address);
            bus_write(base + 5, to_unsigned(count, 32));
            bus_write(base + 6, pattern);
            bus_write(base + 7, to_unsigned(command, 32));
            for i in 1 to 1000 loop
                bus_read(base + 7, status);
                exit when status(0) = '0' and status(31 downto 16) /= finished;
            end loop;
            check(status(0) = '0' and status(31 downto 16) = finished + 1, "the block finished");
        end procedure;

        procedure check_memory(beat : natural; pattern : unsigned(31 downto 0)) is
        begin
            peek_beat <= beat;
            wait until rising_edge(memory_clock);
            for w in 0 to 3 loop
                check_equal(unsigned(peek_data(32*w+31 downto 32*w)), pattern + w,
                            "beat " & integer'image(beat) & " word " & integer'image(w));
            end loop;
        end procedure;

        variable before : natural;
    begin
        test_runner_setup(runner, runner_cfg);
        wait until reset = '0';

        while test_suite loop
            if run("a_word") then
                bus_write(base + 0, first_address + 36);
                bus_write(base + 1, x"12345678");
                bus_write(base + 2, x"00000001");
                wait for 1 us;
                bus_write(base + 2, x"00000002");
                wait for 1 us;
                bus_read(base + 3, value);
                check_equal(value, unsigned'(x"12345678"), "the word read back");
                bus_read(base + 2, status);
                check(status(1 downto 0) = "00" and status(31 downto 16) = 2, "two accesses, neither failed");

            elsif run("a_block_written_and_checked") then
                run_block(first_address + x"100", 64, x"a0000000", 1);
                check(status(1) = '0', "written");
                bus_read(base + 9, value);
                info("64 beats written in " & integer'image(to_integer(value)) & " clocks");
                for b in 0 to 63 loop
                    check_memory(16 + b, x"a0000000" + 4*b);
                end loop;
                run_block(first_address + x"100", 64, x"a0000000", 2);
                check(status(2 downto 1) = "00", "read, the pattern found");
                bus_read(base + 8, value);
                check_equal(value, 0, "no word differs");
                bus_read(base + 9, value);
                info("64 beats read in " & integer'image(to_integer(value)) & " clocks");
                -- checked against another pattern every word differs
                run_block(first_address + x"100", 64, x"a0000001", 2);
                check(status(2 downto 1) = "10", "read, words differ");
                bus_read(base + 8, value);
                check_equal(value, 4*64, "every word differs");

            elsif run("a_whole_page") then
                run_block(first_address + x"1000", 256, x"00010000", 1);
                check(status(1) = '0', "written");
                check_equal(beats_written, 256, "256 beats");
                check_memory(256, x"00010000");
                check_memory(511, x"00010000" + 4*255);
                run_block(first_address + x"1000", 256, x"00010000", 2);
                check(status(2 downto 1) = "00", "read, the pattern found");

            elsif run("blocks_refused") then
                before := beats_written;
                run_block(first_address + x"f80", 16, x"00000000", 1);
                check(status(1) = '1', "a write across a page fails");
                run_block(first_address + x"f80", 16, x"00000000", 2);
                check(status(1) = '1', "a read across a page fails");
                run_block(first_address + x"2000", 1, x"00000000", 1);
                check(status(1) = '1', "a write past the window fails");
                run_block(first_address, 257, x"00000000", 1);
                check(status(1) = '1', "more beats than a block fail");
                run_block(first_address, 0, x"00000000", 2);
                check(status(1) = '1', "no beats fail");
                check_equal(beats_written, before, "nothing written");
                run_block(first_address + x"f80", 8, x"0000c000", 1);
                check(status(1) = '0', "and the next block is good");
                check_memory(255, x"0000c000" + 4*7);
            end if;
        end loop;

        test_runner_cleanup(runner);
    end process;
    test_runner_watchdog(runner, 5 ms);

end architecture sim;
