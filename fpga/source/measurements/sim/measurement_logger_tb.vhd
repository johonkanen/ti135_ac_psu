library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.fixed_format_pkg.all;
    use work.measurement_scaler_pkg.all;
    use work.measurement_logger_pkg.all;
    use work.axi_master_pkg.all;

-- measurement_logger with a source like the scaler's (a channel's strobe at a time, runs of strobes on
-- consecutive clocks as when channels come together, and gaps) into axi_memory_model through the register bus as
-- the software uses it: every strobe logged in order with its channel, value and clock, the record numbers
-- counting from the restart, the ring's last lap in the memory after it has wrapped, the 64 bit counts, a refused
-- place and a restart.
entity measurement_logger_tb is
    generic(runner_cfg : string);
end entity measurement_logger_tb;

architecture sim of measurement_logger_tb is

    constant base          : natural := 1400;
    constant channels      : positive := 9;
    constant first_address : unsigned(31 downto 0) := x"1f000000";
    constant beats         : positive := 512;            -- two pages
    constant ring_records  : positive := 96;             -- not a power of two

    signal clock, axi_clock : std_logic := '0';
    signal axi_reset : std_logic := '1';
    signal bus_in, bus_out : fpga_interconnect_record := init_fpga_interconnect;
    signal bus_read_data : std_logic_vector(31 downto 0);
    signal bus_read_done : boolean := false;

    signal scaled : scaled_measurements_record(values(0 to channels-1)) :=
        (values => (others => fixed_zero), ready => false, channel => 0);
    signal axi_out : axi_master_out_record;
    signal axi_in  : axi_master_in_record;
    signal peek_beat : natural := 0;
    signal peek_data : std_logic_vector(127 downto 0);
    signal beats_written : natural;

    -- what the source sent since the last restart of the source: channel, value, time
    constant max_sent : positive := 4000;
    type natural_array is array (0 to max_sent-1) of natural;
    type time_array is array (0 to max_sent-1) of time;
    type value_array is array (0 to max_sent-1) of fixed_number;
    signal sent_channel : natural_array := (others => 0);
    signal sent_value   : value_array := (others => fixed_zero);
    signal sent_time    : time_array := (others => 0 ns);
    signal sent         : natural := 0;
    signal sending      : boolean := false;
    signal busy_source  : boolean := false;   -- runs of strobes on every clock
    signal reset_sent   : boolean := false;

begin

    clock     <= not clock after 4 ns;       -- 125 MHz
    axi_clock <= not axi_clock after 2.5 ns; -- 200 MHz
    axi_reset <= '0' after 50 ns;

    dut : entity work.measurement_logger
    generic map(g_base_address => base, g_channels => channels,
                g_first_address => first_address, g_last_address => first_address + 16*beats - 1)
    port map(clock, bus_in, bus_out, scaled, axi_clock, axi_reset, axi_out, axi_in);

    memory : entity work.axi_memory_model
    generic map(g_first_address => first_address, g_beats => beats)
    port map(axi_clock, axi_out, axi_in, peek_beat, peek_data, beats_written);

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

    -- the scaler's output: a value to its channel and the strobe; runs of up to nine strobes, then a gap
    source : process(clock)
        variable seed : unsigned(31 downto 0) := x"1234abcd";
        impure function random return unsigned is
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
            return seed;
        end function;
        variable draw    : unsigned(31 downto 0);
        variable channel : natural range 0 to channels-1 := 0;
        variable value   : fixed_number;
        variable run     : natural := 0;
        variable gap     : natural := 0;
    begin
        if rising_edge(clock) then
            scaled.ready <= false;
            if reset_sent then
                sent <= 0;
            elsif sending and sent < max_sent then
                if gap > 0 then
                    gap := gap - 1;
                else
                    draw    := random;
                    channel := (channel + 1 + to_integer(draw(3 downto 0)) mod 2) mod channels;
                    value   := signed(random);
                    scaled.values(channel) <= value;
                    scaled.channel <= channel;
                    scaled.ready   <= true;
                    sent_channel(sent) <= channel;
                    sent_value(sent)   <= value;
                    sent_time(sent)    <= now;
                    sent <= sent + 1;
                    if run > 0 then
                        run := run - 1;
                    elsif busy_source then
                        run := to_integer(draw(7 downto 4)) mod 9;
                        gap := to_integer(draw(13 downto 8)) mod 24;
                    else
                        gap := 20 + to_integer(draw(13 downto 8));
                    end if;
                end if;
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

        variable value, high : unsigned(31 downto 0);
        variable log_record  : std_logic_vector(127 downto 0);
        variable first_clocks : unsigned(63 downto 0);

        procedure restart(address : unsigned(31 downto 0); records : natural) is
        begin
            bus_write(base + log_ring_address, address);
            bus_write(base + log_ring_records, to_unsigned(records, 32));
            bus_write(base + log_command_status, to_unsigned(log_restart_command, 32));
            wait for 1 us;   -- the restart across to the memory port's side and back
            bus_read(base + log_command_status, value);
        end procedure;

        -- the source stopped, all it sent in the memory
        procedure stop_and_settle is
        begin
            sending <= false;
            wait for 2 us;
            bus_read(base + log_written_low, value);
            for i in 1 to 100 loop
                exit when value = sent;
                wait for 1 us;
                bus_read(base + log_written_low, value);
            end loop;
        end procedure;

        -- record n of the log as the memory has it, checked against what was sent
        procedure check_record(n : natural; ring_base : natural) is
        begin
            peek_beat <= ring_base + n mod ring_records;
            wait until rising_edge(axi_clock);
            wait until rising_edge(axi_clock);
            log_record := peek_data;
            check_equal(log_record_number(log_record), to_unsigned(n mod 2**24, 24), "record " & integer'image(n) & "'s number");
            check_equal(log_record_channel(log_record), sent_channel(n), "record " & integer'image(n) & "'s channel");
            check(log_record_value(log_record) = sent_value(n), "record " & integer'image(n) & "'s value");
            if n = 0 then
                first_clocks := log_record_clocks(log_record);
            else
                check_equal(to_integer(log_record_clocks(log_record) - first_clocks) * 8 ns, sent_time(n) - sent_time(0),
                            "record " & integer'image(n) & "'s clock");
            end if;
        end procedure;

    begin
        test_runner_setup(runner, runner_cfg);
        wait until axi_reset = '0';

        while test_suite loop
            if run("nothing_before_a_restart") then
                sending <= true;
                wait for 5 us;
                sending <= false;
                bus_read(base + log_command_status, value);
                check(value(1 downto 0) = "10", "no place yet: refused, not ready");
                check_equal(beats_written, 0, "nothing written");

            elsif run("every_value_in_order") then
                restart(first_address, ring_records);
                check(value(1 downto 0) = "01", "ready");
                reset_sent <= true;  wait until rising_edge(clock);  reset_sent <= false;
                sending <= true;
                wait until sent = 80;
                stop_and_settle;
                check_equal(value, 80, "80 records in the memory");
                bus_read(base + log_dropped, value);
                check_equal(value, 0, "none dropped");
                for n in 0 to 79 loop
                    check_record(n, 0);
                end loop;

            elsif run("runs_of_strobes_and_wrap_around") then
                busy_source <= true;
                restart(first_address + x"1000", ring_records);
                reset_sent <= true;  wait until rising_edge(clock);  reset_sent <= false;
                sending <= true;
                wait until sent = 1000;
                stop_and_settle;
                check_equal(value, 1000, "1000 records in the memory");
                bus_read(base + log_written_high, high);
                check_equal(high, 0, "the count's high word");
                bus_read(base + log_dropped, value);
                check_equal(value, 0, "none dropped");
                -- the first record's clock from the memory before it was written over: the last lap's against
                -- the first of the lap
                for n in 1000 - ring_records to 999 loop
                    peek_beat <= 256 + n mod ring_records;
                    wait until rising_edge(axi_clock);
                    wait until rising_edge(axi_clock);
                    log_record := peek_data;
                    check_equal(log_record_number(log_record), to_unsigned(n, 24), "record " & integer'image(n) & "'s number");
                    check_equal(log_record_channel(log_record), sent_channel(n), "record " & integer'image(n) & "'s channel");
                    check(log_record_value(log_record) = sent_value(n), "record " & integer'image(n) & "'s value");
                    if n = 1000 - ring_records then
                        first_clocks := log_record_clocks(log_record);
                    else
                        check_equal(to_integer(log_record_clocks(log_record) - first_clocks) * 8 ns,
                                    sent_time(n) - sent_time(1000 - ring_records), "record " & integer'image(n) & "'s clock");
                    end if;
                end loop;

            elsif run("refused_place_and_restart") then
                restart(first_address + x"0010", ring_records);
                check(value(1 downto 0) = "10", "a place not at a page refused");
                restart(first_address + x"2000", ring_records);
                check(value(1 downto 0) = "10", "a place past the window refused");
                sending <= true;
                wait for 5 us;
                sending <= false;
                check_equal(beats_written, 0, "nothing written");
                restart(first_address, ring_records);
                check(value(1 downto 0) = "01", "a good place again");
                reset_sent <= true;  wait until rising_edge(clock);  reset_sent <= false;
                sending <= true;
                wait until sent = 30;
                stop_and_settle;
                check_equal(value, 30, "30 records");
                for n in 0 to 29 loop
                    check_record(n, 0);
                end loop;
                -- a restart counts from 0 again
                restart(first_address, ring_records);
                bus_read(base + log_written_low, value);
                check_equal(value, 0, "the count from 0 at a restart");

            elsif run("the_clocks") then
                bus_read(base + log_clocks_low, value);
                bus_read(base + log_clocks_high, high);
                check_equal(high, 0, "the clocks' high word");
                wait for 80 ns;
                bus_read(base + log_clocks_low, high);
                check(high - value >= 10, "the clocks count");
            end if;
        end loop;

        test_runner_cleanup(runner);
    end process;
    test_runner_watchdog(runner, 10 ms);

end architecture sim;
