library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

    use work.axi_master_pkg.all;

-- A user at 125 MHz through memory_access_cdc and axi_master (200 MHz) into a model of the memory port: 128 bit
-- beats, the address and data channels accepted in either order, every ready and valid stalled at random. The
-- model checks what the master sends (single full width beats at aligned addresses, the strobes of one word,
-- valids held until taken), the test what comes back.
entity axi_master_tb is
    generic(runner_cfg : string);
end entity axi_master_tb;

architecture sim of axi_master_tb is

    constant first_address : unsigned(31 downto 0) := x"1f000000";
    constant last_address  : unsigned(31 downto 0) := x"1f000fff";
    constant error_address : unsigned(31 downto 0) := x"1f000800";   -- the model answers these 16 bytes with an error
    constant beats         : natural := 256;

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
            wait until rising_edge(user_clock) and (write_is_done(user_response) or read_is_ready(user_response));
            check(write_is_done(user_response), "a write answered as a write");
            failed := access_failed(user_response);
        end procedure;

        procedure read_word(address : unsigned(31 downto 0)) is
        begin
            wait until rising_edge(user_clock) and not memory_is_busy(user_response);
            request_read(user_request, address);
            wait until rising_edge(user_clock);
            init_memory_access(user_request);
            wait until rising_edge(user_clock) and (write_is_done(user_response) or read_is_ready(user_response));
            check(read_is_ready(user_response), "a read answered as a read");
            failed := access_failed(user_response);
            word   := get_read_data(user_response);
        end procedure;

        variable index : natural;
        variable seen  : natural;
        variable draw  : unsigned(31 downto 0);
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
                    index := to_integer(draw(11 downto 2)) mod (4*beats);
                    next when index / 4 = to_integer(error_address - first_address) / 16;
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
            end if;
        end loop;

        test_runner_cleanup(runner);
    end process;
    test_runner_watchdog(runner, 20 ms);

    -- the memory port's model
    slave : process(memory_clock)
        variable seed : unsigned(31 downto 0) := x"9e3779b9";
        impure function chance return boolean is
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
            return seed(4 downto 3) /= "00";
        end function;
        variable have_address, have_data, have_read : boolean := false;
        variable write_address, read_address : unsigned(31 downto 0);
        variable data  : std_logic_vector(127 downto 0);
        variable strobes : std_logic_vector(15 downto 0);
        variable beat  : natural;
        variable held  : std_logic_vector(127 downto 0);
        variable previous : axi_master_out_record := init_axi_master_out;
        variable previous_in : axi_master_in_record;
        variable strobed : natural;
    begin
        if rising_edge(memory_clock) then
            -- a valid not taken stays, with what it carries
            if previous.awvalid = '1' and previous_in.awready = '0' then
                assert axi_out.awvalid = '1' and axi_out.awaddr = previous.awaddr report "awvalid dropped or changed" severity failure;
            end if;
            if previous.wvalid = '1' and previous_in.wready = '0' then
                assert axi_out.wvalid = '1' and axi_out.wdata = previous.wdata and axi_out.wstrb = previous.wstrb
                    report "wvalid dropped or changed" severity failure;
            end if;
            if previous.arvalid = '1' and previous_in.arready = '0' then
                assert axi_out.arvalid = '1' and axi_out.araddr = previous.araddr report "arvalid dropped or changed" severity failure;
            end if;

            if axi_out.awvalid = '1' and axi_in.awready = '1' then
                assert not have_address report "a second write address before the response" severity failure;
                assert axi_out.awaddr(3 downto 0) = "0000" and axi_out.awlen = x"00" and axi_out.awsize = "100"
                    and axi_out.awburst = "01" report "the write address channel" severity failure;
                write_address := unsigned(axi_out.awaddr);
                have_address  := true;
                transactions  <= transactions + 1;
            end if;
            if axi_out.wvalid = '1' and axi_in.wready = '1' then
                assert not have_data report "a second write beat before the response" severity failure;
                assert axi_out.wlast = '1' report "wlast" severity failure;
                strobed := 0;
                for b in 0 to 15 loop
                    if axi_out.wstrb(b) = '1' then strobed := strobed + 1; end if;
                end loop;
                assert strobed = 4 report "the strobes of one word" severity failure;
                data := axi_out.wdata;  strobes := axi_out.wstrb;
                have_data := true;
            end if;
            if axi_in.bvalid = '1' and axi_out.bready = '1' then
                axi_in.bvalid <= '0';
                have_address := false;  have_data := false;
            elsif have_address and have_data and axi_in.bvalid = '0' and chance then
                assert write_address >= first_address and write_address <= last_address report "a write outside the window" severity failure;
                beat := to_integer(write_address - first_address) / 16;
                if write_address(31 downto 4) = error_address(31 downto 4) then
                    axi_in.bresp <= "10";
                else
                    axi_in.bresp <= "00";
                    held := memory(beat);
                    for b in 0 to 15 loop
                        if strobes(b) = '1' then held(8*b+7 downto 8*b) := data(8*b+7 downto 8*b); end if;
                    end loop;
                    memory(beat) <= held;
                end if;
                axi_in.bvalid <= '1';
            end if;

            if axi_out.arvalid = '1' and axi_in.arready = '1' then
                assert not have_read report "a second read address before the data" severity failure;
                assert axi_out.araddr(3 downto 0) = "0000" and axi_out.arlen = x"00" and axi_out.arsize = "100"
                    and axi_out.arburst = "01" report "the read address channel" severity failure;
                read_address := unsigned(axi_out.araddr);
                have_read    := true;
                transactions <= transactions + 1;
            end if;
            if axi_in.rvalid = '1' and axi_out.rready = '1' then
                axi_in.rvalid <= '0';
                have_read := false;
            elsif have_read and axi_in.rvalid = '0' and chance then
                assert read_address >= first_address and read_address <= last_address report "a read outside the window" severity failure;
                axi_in.rdata  <= memory(to_integer(read_address - first_address) / 16);
                axi_in.rresp  <= "10" when read_address(31 downto 4) = error_address(31 downto 4) else "00";
                axi_in.rlast  <= '1';
                axi_in.rvalid <= '1';
            end if;

            previous    := axi_out;
            previous_in := axi_in;
            axi_in.awready <= '1' when chance and not have_address else '0';
            axi_in.wready  <= '1' when chance and not have_data else '0';
            axi_in.arready <= '1' when chance and not have_read else '0';
        end if;
    end process;

end architecture sim;
