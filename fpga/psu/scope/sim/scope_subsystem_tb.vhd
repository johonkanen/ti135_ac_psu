library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

    use work.fpga_interconnect_pkg.all;
    use work.scope_subsystem_pkg.all;
    use work.scope_pkg.all;
    use work.axi_master_pkg.all;

-- scope_subsystem behind apb_bus_bridge, the way the CPU drives it, with a model of the memory port that takes
-- its bursts with stalls: register access, an undecoded address, and deep captures of the test generator's
-- counter whose records must be in the ring complete, in order, in the channel order of the memory layout and
-- with nothing after them; a continuous capture around a short ring; a ring outside the window.
entity scope_subsystem_tb is
    generic(runner_cfg : string);
end entity;

architecture sim of scope_subsystem_tb is
    constant clock_period : time := 8 ns;
    signal clock : std_logic := '0';
    signal done  : boolean := false;

    signal psel, penable, pwrite, pready, pslverror : std_logic := '0';
    signal paddr  : std_logic_vector(15 downto 0) := (others => '0');
    signal pwdata, prdata : std_logic_vector(31 downto 0) := (others => '0');
    signal sources : scope_probes_record;

    -- the memory port: 200 MHz, 4096 records of memory at the window's start
    constant first_address : unsigned(31 downto 0) := x"20000000";
    constant last_address  : unsigned(31 downto 0) := x"3fffffff";
    constant model_beats   : natural := 4096;
    signal axi_clock : std_logic := '0';
    signal axi_out   : axi_master_out_record;
    signal axi_in    : axi_master_in_record;
    signal peek_beat : natural := 0;
    signal peek_data : std_logic_vector(127 downto 0);
    signal beats_written : natural;

    signal bus_to_scope, bus_from_scope : fpga_interconnect_record := init_fpga_interconnect;

    constant scope : natural := 600;
    constant ring  : natural := 1390;
begin

    clock <= not clock after clock_period/2 when not done;

    bridge : entity work.apb_bus_bridge
    port map(clock, psel, penable, pwrite, paddr, pwdata, prdata, pready, pslverror,
             bus_out => bus_to_scope, bus_in => bus_from_scope);

    axi_clock <= not axi_clock after 2.5 ns when not done;

    dut : entity work.scope_subsystem
    generic map(g_first_address => first_address, g_last_address => last_address)
    port map(clock, bus_to_scope, bus_from_scope, sources, axi_clock, '0', axi_out, axi_in);

    memory : entity work.axi_memory_model
    generic map(g_first_address => first_address, g_beats => model_beats)
    port map(axi_clock, axi_out, axi_in, peek_beat, peek_data, beats_written);

    sources <= (status => x"a5a5",
                adc => (sec_latest => x"0000", sec_positions => (others => x"0042"), pri_latest => x"0000",
                        pri_positions => (others => x"0043"), sdm_results => (others => x"ff44"), sdm_stream => (others => x"ff48"),
                        sdm_means => (others => x"ff40"), sdm_sampled => (others => x"ff3c"),
                        sdm_raw_bits => x"0000", sdm_midpoint => x"0044", sec_sync => x"0046",
                        sdm_mids => (others => x"0047"), pri_sync => x"0049", sec_link_sync => x"004a"),
                observer_probes => (others => x"0011"), control_probes => (others => x"0022"),
                dhb_probe => x"0001", output_probe => x"0001", input_probe => x"0001");

    main : process
        constant pre        : natural := 20;
        constant length     : natural := 200;
        procedure apb(write : boolean; register_address : natural; value : std_logic_vector(31 downto 0);
                      result : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clock);
            psel   <= '1';
            pwrite <= '1' when write else '0';
            paddr  <= std_logic_vector(to_unsigned(4*register_address, 16));
            pwdata <= value;
            wait until rising_edge(clock);
            penable <= '1';
            loop
                wait until rising_edge(clock);
                exit when pready = '1';
            end loop;
            result  := prdata;
            psel    <= '0';
            penable <= '0';
        end procedure;

        procedure write_register(register_address : natural; value : natural) is
            variable unused : std_logic_vector(31 downto 0);
        begin
            apb(true, register_address, std_logic_vector(to_unsigned(value, 32)), unused);
        end procedure;

        procedure read_register(register_address : natural; result : out unsigned(31 downto 0)) is
            variable data : std_logic_vector(31 downto 0);
        begin
            apb(false, register_address, (others => '0'), data);
            result := unsigned(data);
        end procedure;

        procedure peek(slot : natural; data : out std_logic_vector(127 downto 0)) is
        begin
            peek_beat <= slot;
            wait for 1 ps;
            data := peek_data;
        end procedure;

        -- deep capture of the counter on channel 0 and the status probe on channel 1,
        -- trigger disabled so it is taken after the pre-trigger samples
        procedure deep_capture(divider : natural) is
            variable value : unsigned(31 downto 0);
            variable start : natural;
            variable before : natural;
            variable beat  : std_logic_vector(127 downto 0);
            variable first : unsigned(15 downto 0);
        begin
            info("deep capture, a sample every " & integer'image(divider + 1) & " clocks");
            before := beats_written;
            write_register(ring + 0, to_integer(first_address));
            write_register(ring + 1, 2**25);
            write_register(scope + 1, divider);
            write_register(scope + 6, 16#0302_0A07#);
            write_register(scope + 2, 0);
            write_register(scope + 4, pre);
            write_register(scope + 5, length);
            write_register(scope + 10, 1);
            write_register(scope + 0, 1);
            for i in 1 to 20000 loop
                read_register(scope + 0, value);
                exit when value(2 downto 0) = "100";
            end loop;
            check_equal(to_integer(value(2 downto 0)), 4, "the capture is done");
            read_register(scope + 11, value);
            check_equal(to_integer(value), 0, "no records lost");
            read_register(ring + 2, value);
            check_equal(to_integer(value), 1, "the ring ready, accepted, no errors");

            read_register(scope + 12, value);
            start := to_integer(value);
            -- every record is in the memory when the capture is done, and nothing else
            check_equal(beats_written - before, start + length, "the records in the memory, no padding");
            read_register(ring + 3, value);
            check_equal(to_integer(value), start + length, "the ring's count");
            peek(start, beat);
            first := unsigned(beat(15 downto 0));
            for k in 0 to length-1 loop
                peek(start + k, beat);
                check_equal(unsigned(beat(15 downto 0)), first + k, "channel 0, the counter, in order");
                check_equal(beat(31 downto 16), std_logic_vector'(x"a5a5"), "channel 1, the status probe");
            end loop;
        end procedure;

        -- continuous deep capture around a ring of 1000 records: records keep coming past any length, register 22
        -- follows them, stop ends it, the ring holds the last 1000
        procedure continuous_capture is
            variable value, written : unsigned(31 downto 0);
            variable last : unsigned(15 downto 0);
            variable before, then_written, total : natural;
            variable beat : std_logic_vector(127 downto 0);
        begin
            info("continuous deep capture");
            before := beats_written;
            write_register(ring + 0, to_integer(first_address) + 4096);
            write_register(ring + 1, 1000);
            write_register(scope + 1, 3);
            write_register(scope + 6, 16#0302_0A07#);
            write_register(scope + 2, 0);
            write_register(scope + 4, 0);
            write_register(scope + 5, 50);      -- a length the capture goes past
            write_register(scope + 10, 3);
            write_register(scope + 0, 1);
            for i in 1 to 20000 loop
                read_register(scope + 22, written);
                exit when written >= 2500;
            end loop;
            check(written >= 2500, "register 22 counts the records past the length and the ring");
            read_register(scope + 0, value);
            check_equal(to_integer(value(2 downto 0)), 3, "still capturing");
            read_register(scope + 11, value);
            check_equal(to_integer(value), 0, "no records lost");
            write_register(scope + 0, 4);       -- stop
            read_register(scope + 0, value);
            check_equal(to_integer(value(2 downto 0)), 0, "stopped");
            wait for 2 us;
            then_written := beats_written;
            wait for 2 us;
            check_equal(beats_written, then_written, "no records after the stop");
            read_register(scope + 22, written);
            total := to_integer(written);
            check_equal(beats_written - before, total, "register 22: every record in the memory");
            -- the ring's last 1000 records, the newest at (total - 1) mod 1000 of the ring at slot 256
            peek(256 + (total - 1) mod 1000, beat);
            last := unsigned(beat(15 downto 0));
            for k in 1 to 999 loop
                peek(256 + (total - 1 - k) mod 1000, beat);
                check_equal(unsigned(beat(15 downto 0)), last - k, "the counter in order around the ring");
            end loop;
            peek(255, beat);
            check_equal(beat, std_logic_vector'(x"ffffffffffffffffffffffffffffffff"), "nothing before the ring");
            peek(1256, beat);
            check_equal(beat, std_logic_vector'(x"ffffffffffffffffffffffffffffffff"), "nothing after it");
        end procedure;

        -- a ring the window does not allow: refused, nothing written, the capture does not finish
        procedure refused_ring is
            variable value : unsigned(31 downto 0);
            variable before : natural;
        begin
            info("a ring outside the window");
            before := beats_written;
            write_register(ring + 0, 16#00100000#);
            write_register(ring + 1, 1000);
            write_register(scope + 1, 3);
            write_register(scope + 4, pre);
            write_register(scope + 5, length);
            write_register(scope + 10, 1);
            write_register(scope + 0, 1);
            wait for 20 us;
            read_register(ring + 2, value);
            check_equal(to_integer(value(1 downto 0)), 3, "ready and refused");
            read_register(scope + 0, value);
            check(value(2 downto 0) /= "100", "the capture is not done");
            check_equal(beats_written, before, "nothing written");
            write_register(scope + 0, 4);
        end procedure;

        variable value      : unsigned(31 downto 0);
    begin
        test_runner_setup(runner, runner_cfg);

        -- information: 4096 deep, 8 channels, 8 + 33 sources
        read_register(scope + 8, value);
        check_equal(to_integer(value(15 downto 0)), 4096, "depth");
        check_equal(to_integer(value(23 downto 16)), 8, "channels");
        check_equal(to_integer(value(31 downto 24)), 43, "sources");

        write_register(scope + 1, 3);
        read_register(scope + 1, value);
        check_equal(to_integer(value), 3, "divider reads back");
        read_register(1000, value);
        check_equal(to_integer(value), 0, "an undecoded address reads 0");

        deep_capture(3);
        deep_capture(40);
        continuous_capture;
        deep_capture(3);                        -- and a normal one after it
        refused_ring;
        deep_capture(3);

        done <= true;
        test_runner_cleanup(runner);
    end process;

end architecture sim;
