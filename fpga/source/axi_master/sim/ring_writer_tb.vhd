library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

    use work.axi_master_pkg.all;
    use work.ring_writer_pkg.all;

-- ring_writer with a user at 125 MHz and a model of the memory port at 200 MHz that stalls every handshake at
-- random and checks the bursts (whole beats, inside the ring, never over a 256 byte boundary, wlast at the
-- last beat). The test compares the model's memory with what was written.
entity ring_writer_tb is
    generic(runner_cfg : string);
end entity ring_writer_tb;

architecture sim of ring_writer_tb is

    constant first_address : unsigned(31 downto 0) := x"20000000";
    constant last_address  : unsigned(31 downto 0) := x"2000ffff";
    constant slots         : natural := 4096;      -- the window's records

    signal clock, axi_clock : std_logic := '0';
    signal axi_reset : std_logic := '1';
    signal start_reset : std_logic := '1';
    signal soc_reset   : std_logic := '0';   -- the SoC's reset in the middle of a run
    signal ring_in   : ring_write_in_record := init_ring_write_in;
    signal ring_out  : ring_write_out_record;
    signal axi_out   : axi_master_out_record;
    signal axi_in    : axi_master_in_record := (awready => '0', wready => '0', bvalid => '0', bresp => "00",
                                                arready => '0', rvalid => '0', rdata => (others => '0'),
                                                rresp => "00", rlast => '0');

    type memory_array is array (0 to slots-1) of std_logic_vector(127 downto 0);
    signal memory : memory_array := (others => (others => '1'));
    signal bursts : natural := 0;
    signal stall_all : boolean := false;    -- the model takes nothing
    signal fail_bursts : boolean := false;  -- the model answers with errors
    -- the ring the model expects the bursts in
    signal ring_first : unsigned(31 downto 0) := first_address;
    signal ring_bytes : natural := 0;

    function value_of(n : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(n, 32)) & x"5aa5" & std_logic_vector(to_unsigned(n mod 65536, 16))
             & std_logic_vector(to_unsigned(n * 7 mod 65536, 16)) & x"0123456789ab";
    end function;

begin

    clock     <= not clock after 4 ns;
    axi_clock <= not axi_clock after 2.5 ns;
    start_reset <= '0' after 50 ns;
    axi_reset   <= start_reset or soc_reset;

    dut : entity work.ring_writer
    generic map(g_first_address => first_address, g_last_address => last_address, g_fifo_address_bits => 6)
    port map(clock, ring_in, ring_out, axi_clock, axi_reset, axi_out, axi_in);

    main : process
        variable seed : unsigned(31 downto 0) := x"1234abcd";
        impure function random return unsigned is
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
            return seed;
        end function;
        variable draw : unsigned(31 downto 0);

        procedure restart(base : unsigned(31 downto 0); records : natural) is
        begin
            ring_first <= base;
            ring_bytes <= 16 * records;
            wait until rising_edge(clock);
            restart_ring(ring_in, std_logic_vector(base), to_unsigned(records, 32));
            wait until rising_edge(clock);
            init_ring_write(ring_in);
            wait until rising_edge(clock);
            check(not ring_is_ready(ring_out), "not ready right after a restart");
            wait until rising_edge(clock) and ring_is_ready(ring_out);
            check_equal(get_written(ring_out), 0, "the count from zero");
        end procedure;

        -- records first .. first + count - 1, in runs with pauses. A record written while the FIFO is full is
        -- lost (as the scope counts it): it is written again
        procedure write_records(first, count : natural) is
            variable n : natural := first;
            variable writing : boolean := false;
        begin
            loop
                wait until rising_edge(clock);
                if writing and ring_is_full(ring_out) then
                    n := n - 1;
                end if;
                writing := false;
                init_ring_write(ring_in);
                exit when n = first + count;
                draw := random;
                if draw(3 downto 0) /= "0000" then
                    write_record(ring_in, value_of(n));
                    writing := true;
                    n := n + 1;
                elsif draw(7 downto 4) = "0000" then
                    for i in 1 to 40 loop
                        wait until rising_edge(clock);
                    end loop;
                end if;
            end loop;
        end procedure;

        procedure wait_written(count : natural) is
        begin
            for i in 1 to 200000 loop
                wait until rising_edge(clock);
                exit when get_written(ring_out) = count;
            end loop;
            check_equal(get_written(ring_out), count, "records in the memory");
        end procedure;

        variable slot : natural;
        variable seen : natural;
    begin
        test_runner_setup(runner, runner_cfg);
        wait until axi_reset = '0';
        wait for 100 ns;

        while test_suite loop
            if run("around_the_ring") then
                check(ring_out.refused, "no ring before the first restart");
                restart(first_address + 4096, 1000);
                check(not ring_out.refused, "the ring accepted");
                write_records(0, 2600);
                wait_written(2600);
                for n in 1600 to 2599 loop
                    slot := 256 + n mod 1000;
                    check_equal(memory(slot), value_of(n), "record " & integer'image(n));
                end loop;
                check_equal(memory(255), std_logic_vector'(x"ffffffffffffffffffffffffffffffff"), "nothing before the ring");
                check_equal(memory(1256), std_logic_vector'(x"ffffffffffffffffffffffffffffffff"), "nothing after it");
                check_equal(ring_out.errors, 0, "no errors");

            elsif run("a_lone_record") then
                restart(first_address, 512);
                write_records(7, 1);
                wait_written(1);
                check_equal(memory(0), value_of(7), "it is in the memory with nothing after it");

            elsif run("restart_with_records_waiting") then
                restart(first_address, 256);
                stall_all <= true;
                write_records(0, 40);
                -- a restart while the FIFO holds records the memory has not taken, and a second right after
                ring_first <= first_address + 8192;
                ring_bytes <= 16 * 300;
                wait until rising_edge(clock);
                restart_ring(ring_in, std_logic_vector(first_address + 4096), to_unsigned(100, 32));
                wait until rising_edge(clock);
                init_ring_write(ring_in);
                for i in 1 to 5 loop wait until rising_edge(clock); end loop;
                restart_ring(ring_in, std_logic_vector(first_address + 8192), to_unsigned(300, 32));
                wait until rising_edge(clock);
                init_ring_write(ring_in);
                wait for 1 us;
                ring_first <= first_address;       -- the burst under way may still land in the first ring
                ring_bytes <= 16 * 812;
                stall_all <= false;
                wait until rising_edge(clock) and ring_is_ready(ring_out);
                ring_first <= first_address + 8192;
                ring_bytes <= 16 * 300;
                check_equal(get_written(ring_out), 0, "the count from zero");
                write_records(1000, 200);
                wait_written(200);
                for n in 1000 to 1199 loop
                    check_equal(memory(512 + n - 1000), value_of(n), "record " & integer'image(n));
                end loop;
                check_equal(memory(256), std_logic_vector'(x"ffffffffffffffffffffffffffffffff"), "nothing in the ring passed over");

            elsif run("refused_places") then
                seen := bursts;
                restart(first_address - 4096, 100);
                check(ring_out.refused, "a ring before the window");
                write_records(0, 100);
                restart(last_address - 4095, 257);
                check(ring_out.refused, "a ring past the window's end");
                write_records(0, 100);
                restart(first_address + 256, 100);
                check(ring_out.refused, "a ring not at a page");
                write_records(0, 100);
                restart(first_address, 0);
                check(ring_out.refused, "a ring of nothing");
                write_records(0, 100);
                wait for 5 us;
                check_equal(bursts, seen, "nothing went to the port");
                check_equal(get_written(ring_out), 0, "nothing counted");
                restart(last_address - 4095, 256);
                check(not ring_out.refused, "the window's last page is a ring");
                write_records(0, 300);
                wait_written(300);
                check_equal(memory(slots - 256 + 43), value_of(256 + 43), "its records");

            elsif run("a_reset_drops_the_ring") then
                -- the SoC reset while records stream in: the ring is dropped, nothing goes to the port after the
                -- reset however many records come, until a restart gives the ring again
                restart(first_address, 1000);
                write_records(0, 200);
                wait_written(200);
                wait until rising_edge(axi_clock);
                soc_reset <= '1';
                wait for 200 ns;
                soc_reset <= '0';
                wait for 1 us;
                check(ring_out.refused, "refused after the reset");
                seen := bursts;
                write_records(200, 500);
                wait for 20 us;
                check_equal(bursts, seen, "nothing to the port after the reset");
                restart(first_address, 1000);
                check(not ring_out.refused, "a ring again after a restart");
                write_records(0, 300);
                wait_written(300);
                check_equal(memory(123), value_of(123), "the new ring's records");

            elsif run("error_responses_counted") then
                restart(first_address, 256);
                fail_bursts <= true;
                write_records(0, 10);
                wait_written(10);
                check(ring_out.errors > 0, "the memory's errors counted");
                fail_bursts <= false;
                restart(first_address, 256);
                check_equal(ring_out.errors, 0, "and cleared by a restart");
            end if;
        end loop;

        test_runner_cleanup(runner);
    end process;
    test_runner_watchdog(runner, 50 ms);

    -- the memory port's model
    slave : process(axi_clock)
        variable seed : unsigned(31 downto 0) := x"9e3779b9";
        impure function chance return boolean is
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
            return seed(4 downto 3) /= "00" and not stall_all;
        end function;
        variable have_address : boolean := false;
        variable address : unsigned(31 downto 0);
        variable beats, beat : natural;
        variable all_beats_in : boolean := false;
        variable previous : axi_master_out_record := init_axi_master_out;
        variable previous_in : axi_master_in_record;
        variable offset : integer;
    begin
        if rising_edge(axi_clock) then
            if previous.awvalid = '1' and previous_in.awready = '0' then
                assert axi_out.awvalid = '1' and axi_out.awaddr = previous.awaddr and axi_out.awlen = previous.awlen
                    report "awvalid dropped or changed" severity failure;
            end if;
            if previous.wvalid = '1' and previous_in.wready = '0' then
                assert axi_out.wvalid = '1' and axi_out.wdata = previous.wdata and axi_out.wlast = previous.wlast
                    report "wvalid dropped or changed" severity failure;
            end if;
            assert axi_out.arvalid = '0' report "the ring writer does not read" severity failure;

            if axi_out.awvalid = '1' and axi_in.awready = '1' then
                assert not have_address report "a second burst before the response" severity failure;
                address := unsigned(axi_out.awaddr);
                beats   := to_integer(unsigned(axi_out.awlen)) + 1;
                assert axi_out.awsize = "100" and axi_out.awburst = "01" and address(3 downto 0) = "0000"
                    report "the write address channel" severity failure;
                assert to_integer(address(7 downto 0)) + 16 * beats <= 256
                    report "a burst over a 256 byte boundary" severity failure;
                offset := to_integer(address) - to_integer(ring_first);
                assert offset >= 0 and offset + 16 * beats <= ring_bytes
                    report "a burst outside the ring: " & integer'image(offset) & " + " & integer'image(16*beats) severity failure;
                have_address := true;
                all_beats_in := false;
                beat := 0;
                bursts <= bursts + 1;
            end if;
            if axi_out.wvalid = '1' and axi_in.wready = '1' then
                assert have_address and not all_beats_in report "a beat without its address" severity failure;
                assert axi_out.wstrb = x"ffff" report "whole beats" severity failure;
                assert (axi_out.wlast = '1') = (beat = beats - 1) report "wlast" severity failure;
                if not fail_bursts then
                    memory(to_integer(address - first_address) / 16 + beat) <= axi_out.wdata;
                end if;
                beat := beat + 1;
                all_beats_in := beat = beats;
            end if;
            if axi_in.bvalid = '1' and axi_out.bready = '1' then
                axi_in.bvalid <= '0';
                have_address := false;
                all_beats_in := false;
            elsif have_address and all_beats_in and axi_in.bvalid = '0' and chance then
                axi_in.bresp  <= "10" when fail_bursts else "00";
                axi_in.bvalid <= '1';
            end if;

            previous    := axi_out;
            previous_in := axi_in;
            axi_in.awready <= '1' when chance and not have_address else '0';
            axi_in.wready  <= '1' when chance and have_address and not all_beats_in else '0';
        end if;
    end process;

end architecture sim;
