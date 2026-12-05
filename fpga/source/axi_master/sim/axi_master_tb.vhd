library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

    use work.axi_master_pkg.all;

-- A user at 125 MHz through memory_access_cdc and axi_master (200 MHz) into a model of the memory port: 128 bit
-- beats, bursts of up to 256, the address and data channels accepted in either order, every ready and valid
-- stalled at random. The model checks what the master sends (aligned full width beats, a word's strobes or a
-- whole beat's, bursts inside the window and a 4 kB page, wlast on a burst's last beat, valids held until taken),
-- the test what comes back, words and blocks mixed.
entity axi_master_tb is
    generic(runner_cfg : string);
end entity axi_master_tb;

architecture sim of axi_master_tb is

    constant first_address : unsigned(31 downto 0) := x"1f000000";
    constant last_address  : unsigned(31 downto 0) := x"1f0017ff";   -- a page and a half: a block may end past
                                                                     -- the window without crossing a page
    constant error_address : unsigned(31 downto 0) := x"1f001400";   -- the model answers these 16 bytes with an error
    constant beats         : natural := 384;
    constant error_beat    : natural := to_integer(error_address - first_address) / 16;

    signal user_clock, memory_clock : std_logic := '0';
    signal reset : std_logic := '1';

    signal user_request    : memory_request_record := init_memory_request;
    signal user_response   : memory_response_record;
    signal memory_request  : memory_request_record;
    signal memory_response : memory_response_record;
    signal axi_out : axi_master_out_record;
    signal axi_in  : axi_master_in_record := (awready => '0', wready => '0', bvalid => '0', bresp => "00",
                                              arready => '0', rvalid => '0', rdata => (others => '0'),
                                              rresp => "00", rlast => '0');

    type memory_array is array (0 to beats-1) of std_logic_vector(127 downto 0);
    signal memory : memory_array := (others => (others => '0'));
    signal transactions : natural := 0;   -- AXI transactions the model has seen

begin

    user_clock   <= not user_clock after 4 ns;
    memory_clock <= not memory_clock after 2.5 ns;
    reset <= '0' after 50 ns;

    cdc : entity work.memory_access_cdc
    port map(user_clock, user_request, user_response, memory_clock, memory_request, memory_response);

    dut : entity work.axi_master
    generic map(g_first_address => first_address, g_last_address => last_address)
    port map(memory_clock, reset, memory_request, memory_response, axi_out, axi_in);

    main : process
        variable failed : boolean;
        variable word   : std_logic_vector(31 downto 0);
        type model_array is array (0 to 4*beats-1) of std_logic_vector(31 downto 0);
        variable model  : model_array := (others => (others => '0'));
        type block_array is array (0 to max_block_beats-1) of std_logic_vector(127 downto 0);
        variable block_out, block_in : block_array;
        variable moved  : natural;    -- a block's beats asked for or passed on
        variable seed   : unsigned(31 downto 0) := x"2545f491";

        impure function random return unsigned is
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
            return seed;
        end function;

        procedure write_word(address : unsigned(31 downto 0); data : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(user_clock) and not memory_is_busy(user_response);
            request_write(user_request, address, data);
            wait until rising_edge(user_clock);
            init_memory_access(user_request);
            wait until rising_edge(user_clock) and (write_is_done(user_response) or read_is_ready(user_response)
                                                    or block_is_done(user_response));
            check(write_is_done(user_response), "a write answered as a write");
            failed := access_failed(user_response);
        end procedure;

        procedure read_word(address : unsigned(31 downto 0)) is
        begin
            wait until rising_edge(user_clock) and not memory_is_busy(user_response);
            request_read(user_request, address);
            wait until rising_edge(user_clock);
            init_memory_access(user_request);
            wait until rising_edge(user_clock) and (write_is_done(user_response) or read_is_ready(user_response)
                                                    or block_is_done(user_response));
            check(read_is_ready(user_response), "a read answered as a read");
            failed := access_failed(user_response);
            word   := get_read_data(user_response);
        end procedure;

        -- block_out's first count beats written from address: each want answered on the clock it is seen
        procedure write_block(address : unsigned(31 downto 0); count : natural) is
        begin
            wait until rising_edge(user_clock) and not memory_is_busy(user_response);
            request_block_write(user_request, address, count);
            moved := 0;
            loop
                wait until rising_edge(user_clock);
                init_memory_access(user_request);
                check(not (write_is_done(user_response) or read_is_ready(user_response)
                           or block_data_is_ready(user_response)), "only a block write's answers");
                if block_data_is_wanted(user_response) then
                    check(moved < count, "no more wants than beats");
                    write_block_data(user_request, block_out(moved mod max_block_beats));
                    moved := moved + 1;
                end if;
                exit when block_is_done(user_response);
            end loop;
            check_equal(moved, count, "every beat asked for");
            failed := access_failed(user_response);
        end procedure;

        -- count beats from address into block_in, each taken on the clock it comes
        procedure read_block(address : unsigned(31 downto 0); count : natural) is
        begin
            wait until rising_edge(user_clock) and not memory_is_busy(user_response);
            request_block_read(user_request, address, count);
            moved := 0;
            loop
                wait until rising_edge(user_clock);
                init_memory_access(user_request);
                check(not (write_is_done(user_response) or read_is_ready(user_response)
                           or block_data_is_wanted(user_response)), "only a block read's answers");
                if block_data_is_ready(user_response) then
                    check(moved < count, "no more beats than asked for");
                    block_in(moved mod max_block_beats) := get_block_data(user_response);
                    moved := moved + 1;
                end if;
                exit when block_is_done(user_response);
            end loop;
            failed := access_failed(user_response);
        end procedure;

        -- block_out from the random numbers, and into the model at its place
        procedure fill_block(address : unsigned(31 downto 0); count : natural; remember : boolean) is
            variable first : natural;
        begin
            first := to_integer(address(31 downto 4) - first_address(31 downto 4));
            for b in 0 to count-1 loop
                for w in 0 to 3 loop
                    block_out(b)(32*w+31 downto 32*w) := std_logic_vector(random);
                    if remember then
                        model(4*(first + b) + w) := block_out(b)(32*w+31 downto 32*w);
                    end if;
                end loop;
            end loop;
        end procedure;

        procedure check_block(address : unsigned(31 downto 0); count : natural) is
            variable first : natural;
        begin
            check_equal(moved, count, "every beat read");
            first := to_integer(address(31 downto 4) - first_address(31 downto 4));
            for b in 0 to count-1 loop
                for w in 0 to 3 loop
                    check_equal(block_in(b)(32*w+31 downto 32*w), model(4*(first + b) + w),
                                "beat " & integer'image(first + b) & " word " & integer'image(w));
                end loop;
            end loop;
        end procedure;

        variable index : natural;
        variable seen  : natural;
        variable draw  : unsigned(31 downto 0);
        variable count, room : natural;
        variable address : unsigned(31 downto 0);
        variable started : time;
        variable blocks, block_beats : natural := 0;
    begin
        test_runner_setup(runner, runner_cfg);
        wait until reset = '0';

        while test_suite loop
            if run("words_of_a_beat") then
                -- the four words of one beat, and that a write leaves its neighbours alone
                for w in 0 to 3 loop
                    write_word(first_address + 32 + 4*w, std_logic_vector(to_unsigned(16#11110000# + w, 32)));
                    check(not failed, "written");
                end loop;
                write_word(first_address + 32 + 4, x"deadbeef");
                for w in 0 to 3 loop
                    read_word(first_address + 32 + 4*w);
                    check(not failed, "read");
                    if w = 1 then
                        check_equal(word, std_logic_vector'(x"deadbeef"), "the word written again");
                    else
                        check_equal(word, std_logic_vector(to_unsigned(16#11110000# + w, 32)), "a neighbour");
                    end if;
                end loop;
                -- the address's two lowest bits are ignored
                read_word(first_address + 32 + 4 + 3);
                check_equal(word, std_logic_vector'(x"deadbeef"), "an unaligned address reads its word");

            elsif run("random_accesses") then
                for i in 1 to 600 loop
                    draw  := random;
                    index := to_integer(draw(12 downto 2)) mod (4*beats);
                    next when index / 4 = error_beat;
                    if draw(20) = '1' then
                        draw := random;
                        word := std_logic_vector(draw);
                        write_word(first_address + 4*index, word);
                        check(not failed, "written");
                        model(index) := word;
                    else
                        read_word(first_address + 4*index);
                        check(not failed, "read");
                        check_equal(word, model(index), "word " & integer'image(index));
                    end if;
                end loop;

            elsif run("outside_the_window") then
                seen := transactions;
                write_word(first_address - 4, x"12345678");
                check(failed, "a write below the window fails");
                write_word(last_address + 1, x"12345678");
                check(failed, "a write above the window fails");
                read_word(x"00001000");
                check(failed, "a read outside the window fails");
                check_equal(transactions, seen, "and nothing went to the port");
                write_word(last_address - 3, x"0badcafe");
                check(not failed, "the window's last word");
                read_word(last_address - 3);
                check(not failed, "read");
                check_equal(word, std_logic_vector'(x"0badcafe"), "the last word");

            elsif run("error_response") then
                write_word(error_address, x"55555555");
                check(failed, "the memory's error on a write");
                read_word(error_address + 8);
                check(failed, "the memory's error on a read");
                write_word(first_address, x"a5a5a5a5");
                check(not failed, "and the next access is good again");
                read_word(first_address);
                check(not failed, "read");
                check_equal(word, std_logic_vector'(x"a5a5a5a5"), "its word");

            elsif run("blocks_at_a_page_s_ends") then
                -- a whole page, a block ending at the page's end, a lone beat there, each one burst
                seen := transactions;
                fill_block(first_address, 256, true);
                started := now;
                write_block(first_address, 256);
                info("256 beats written in " & time'image(now - started));
                check(not failed, "a whole page written");
                check_equal(transactions, seen + 1, "in one burst");
                started := now;
                read_block(first_address, 256);
                info("256 beats read in " & time'image(now - started));
                check(not failed, "read");
                check_block(first_address, 256);
                check_equal(transactions, seen + 2, "in one burst");

                address := first_address + x"f00";
                fill_block(address, 16, true);
                write_block(address, 16);
                check(not failed, "16 beats to the page's end");
                address := first_address + x"ff0";
                fill_block(address, 1, true);
                write_block(address, 1);
                check(not failed, "the page's last beat");
                read_block(first_address + x"f00", 16);
                check(not failed, "read");
                check_block(first_address + x"f00", 16);
                read_block(first_address + x"ff8", 1);   -- the four lowest bits ignored
                check_block(first_address + x"ff0", 1);
                read_word(first_address + x"ffc");
                check_equal(word, model(4*255 + 3), "the page's last word as a word");
                check_equal(transactions, seen + 7, "a burst each");

            elsif run("blocks_refused") then
                fill_block(first_address + x"f80", 8, true);
                write_block(first_address + x"f80", 8);
                check(not failed, "written");
                seen := transactions;
                fill_block(first_address + x"f80", 16, false);
                write_block(first_address + x"f80", 16);
                check(failed, "a write across a page refused");
                read_block(first_address + x"f80", 9);
                check(failed, "a read across a page refused");
                check_equal(moved, 0, "and passes on no beats");
                write_block(first_address + x"1700", 32);
                check(failed, "a write past the window's end refused");
                read_block(first_address + x"1700", 17);
                check(failed, "a read past the window's end refused");
                write_block(first_address - x"100", 16);
                check(failed, "a write below the window refused");
                read_block(x"00000000", 1);
                check(failed, "a read below the window refused");
                write_block(first_address, 0);
                check(failed, "a write of no beats refused");
                read_block(first_address, 0);
                check(failed, "a read of no beats refused");
                check_equal(transactions, seen, "and nothing went to the port");
                read_block(first_address + x"f80", 8);
                check(not failed, "and the next one is good again");
                check_block(first_address + x"f80", 8);
                read_block(first_address + x"1700", 16);
                check(not failed, "the window's last beats");
                fill_block(first_address + x"1500", 48, true);
                write_block(first_address + x"1500", 48);
                check(not failed, "to the window's end");
                read_block(first_address + x"1500", 48);
                check_block(first_address + x"1500", 48);

            elsif run("block_error_response") then
                fill_block(error_address - 64, 8, false);
                write_block(error_address - 64, 8);
                check(failed, "the memory's error in a block write");
                read_block(error_address - 32, 4);
                check(failed, "the memory's error in a block read");
                check_equal(moved, 4, "every beat passed on still");
                fill_block(first_address, 4, true);
                write_block(first_address, 4);
                check(not failed, "and the next block is good again");
                read_block(first_address, 4);
                check(not failed, "read");
                check_block(first_address, 4);

            elsif run("blocks_and_words_mixed") then
                for i in 1 to 400 loop
                    draw  := random;
                    index := to_integer(draw(12 downto 4)) mod beats;               -- the first beat
                    room  := minimum(256 - index mod 256, beats - index);          -- to the page's or window's end
                    count := 1 + to_integer(draw(29 downto 22)) mod room;
                    if draw(31 downto 30) = "11" then
                        count := room;
                    end if;
                    address := first_address + 16*index;
                    next when index <= error_beat and error_beat < index + count;
                    if draw(21) = '0' then
                        blocks := blocks + 1;
                        block_beats := block_beats + count;
                    end if;
                    CASE to_integer(draw(21 downto 20)) is
                        WHEN 0 =>
                            fill_block(address, count, true);
                            write_block(address, count);
                            check(not failed, "block written");
                        WHEN 1 =>
                            read_block(address, count);
                            check(not failed, "block read");
                            check_block(address, count);
                        WHEN 2 =>
                            word := std_logic_vector(random);
                            write_word(address + 4*to_integer(draw(1 downto 0)), word);
                            check(not failed, "word written");
                            model(4*index + to_integer(draw(1 downto 0))) := word;
                        WHEN others =>
                            read_word(address + 4*to_integer(draw(1 downto 0)));
                            check(not failed, "word read");
                            check_equal(word, model(4*index + to_integer(draw(1 downto 0))), "word");
                    end CASE;
                end loop;
                info(integer'image(blocks) & " blocks of " & integer'image(block_beats) & " beats in all");
            end if;
        end loop;

        test_runner_cleanup(runner);
    end process;
    test_runner_watchdog(runner, 20 ms);

    -- the memory port's model: one write and one read at a time, a write's beats taken before its address too
    slave : process(memory_clock)
        variable seed : unsigned(31 downto 0) := x"9e3779b9";
        impure function chance return boolean is
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
            return seed(4 downto 3) /= "00";
        end function;
        type beat_array is array (0 to 255) of std_logic_vector(127 downto 0);
        type strobe_array is array (0 to 255) of std_logic_vector(15 downto 0);
        variable data    : beat_array;
        variable strobes : strobe_array;
        variable have_address, have_read, last_in : boolean := false;
        variable write_address, read_address : unsigned(31 downto 0);
        variable write_beats, read_beats, beats_in, read_beat : natural := 0;
        variable beat    : natural;
        variable error   : boolean;
        variable held    : std_logic_vector(127 downto 0);
        variable previous : axi_master_out_record := init_axi_master_out;
        variable previous_in : axi_master_in_record;
        variable strobed : natural;

        procedure check_burst(address : unsigned(31 downto 0); len : std_logic_vector(7 downto 0);
                              size : std_logic_vector(2 downto 0); burst : std_logic_vector(1 downto 0)) is
            variable count : natural;
        begin
            count := to_integer(unsigned(len)) + 1;
            assert address(3 downto 0) = "0000" and size = "100" and burst = "01"
                report "an aligned incrementing burst of full beats" severity failure;
            assert address >= first_address and address + 16*count - 1 <= last_address
                report "a burst outside the window" severity failure;
            assert to_integer(address(11 downto 0)) + 16*count <= 4096
                report "a burst across a 4 kB page" severity failure;
        end procedure;
    begin
        if rising_edge(memory_clock) then
            -- a valid not taken stays, with what it carries
            if previous.awvalid = '1' and previous_in.awready = '0' then
                assert axi_out.awvalid = '1' and axi_out.awaddr = previous.awaddr and axi_out.awlen = previous.awlen
                    report "awvalid dropped or changed" severity failure;
            end if;
            if previous.wvalid = '1' and previous_in.wready = '0' then
                assert axi_out.wvalid = '1' and axi_out.wdata = previous.wdata and axi_out.wstrb = previous.wstrb
                    and axi_out.wlast = previous.wlast report "wvalid dropped or changed" severity failure;
            end if;
            if previous.arvalid = '1' and previous_in.arready = '0' then
                assert axi_out.arvalid = '1' and axi_out.araddr = previous.araddr and axi_out.arlen = previous.arlen
                    report "arvalid dropped or changed" severity failure;
            end if;

            if axi_out.awvalid = '1' and axi_in.awready = '1' then
                assert not have_address report "a second write address before the response" severity failure;
                check_burst(unsigned(axi_out.awaddr), axi_out.awlen, axi_out.awsize, axi_out.awburst);
                write_address := unsigned(axi_out.awaddr);
                write_beats   := to_integer(unsigned(axi_out.awlen)) + 1;
                have_address  := true;
                transactions  <= transactions + 1;
            end if;
            if axi_out.wvalid = '1' and axi_in.wready = '1' then
                assert not last_in report "a write beat after wlast before the response" severity failure;
                strobed := 0;
                for b in 0 to 15 loop
                    if axi_out.wstrb(b) = '1' then strobed := strobed + 1; end if;
                end loop;
                assert strobed = 4 or strobed = 16 report "the strobes of a word or of a beat" severity failure;
                data(beats_in) := axi_out.wdata;  strobes(beats_in) := axi_out.wstrb;
                beats_in := beats_in + 1;
                last_in  := axi_out.wlast = '1';
            end if;
            if axi_in.bvalid = '1' and axi_out.bready = '1' then
                axi_in.bvalid <= '0';
                have_address := false;  last_in := false;  beats_in := 0;
            elsif have_address and last_in and axi_in.bvalid = '0' and chance then
                assert beats_in = write_beats report "wlast on the burst's last beat" severity failure;
                error := false;
                for i in 0 to write_beats-1 loop
                    beat := to_integer(write_address - first_address) / 16 + i;
                    if beat = error_beat then
                        error := true;
                    else
                        held := memory(beat);
                        for b in 0 to 15 loop
                            if strobes(i)(b) = '1' then held(8*b+7 downto 8*b) := data(i)(8*b+7 downto 8*b); end if;
                        end loop;
                        memory(beat) <= held;
                    end if;
                end loop;
                axi_in.bresp  <= "10" when error else "00";
                axi_in.bvalid <= '1';
            end if;

            if axi_out.arvalid = '1' and axi_in.arready = '1' then
                assert not have_read report "a second read address before the data" severity failure;
                check_burst(unsigned(axi_out.araddr), axi_out.arlen, axi_out.arsize, axi_out.arburst);
                read_address := unsigned(axi_out.araddr);
                read_beats   := to_integer(unsigned(axi_out.arlen)) + 1;
                read_beat    := 0;
                have_read    := true;
                transactions <= transactions + 1;
            end if;
            if axi_in.rvalid = '1' and axi_out.rready = '1' then
                axi_in.rvalid <= '0';
                read_beat := read_beat + 1;
                have_read := read_beat < read_beats;
            end if;
            if have_read and (axi_in.rvalid = '0' or axi_out.rready = '1') and read_beat < read_beats and chance then
                beat := to_integer(read_address - first_address) / 16 + read_beat;
                axi_in.rdata  <= memory(beat);
                axi_in.rresp  <= "10" when beat = error_beat else "00";
                axi_in.rlast  <= '1' when read_beat = read_beats - 1 else '0';
                axi_in.rvalid <= '1';
            end if;

            previous    := axi_out;
            previous_in := axi_in;
            axi_in.awready <= '1' when chance and not have_address else '0';
            axi_in.wready  <= '1' when chance and not last_in else '0';
            axi_in.arready <= '1' when chance and not have_read else '0';
        end if;
    end process;

end architecture sim;
