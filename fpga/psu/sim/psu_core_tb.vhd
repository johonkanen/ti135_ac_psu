LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;

library vunit_lib;
context vunit_lib.vunit_context;
    use work.psu_core_pkg.all;
    use work.axi_master_pkg.all;
    use work.apb_pkg.all;
    use work.scope_subsystem_pkg.all;

-- The PSU logic as the daemon reaches it on the card: APB accesses at 200 MHz (the SoC's APB slave 0) through
-- apb_cdc into psu_core at 125 MHz, register r at byte 4 r. Writes and reads back registers of several blocks,
-- reads the scope's information register and the version register, and checks that the gate drives stay low.
entity psu_core_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of psu_core_tb is

    signal soc_clock : std_logic := '0';
    signal clock     : std_logic := '0';
    signal clock_200 : std_logic := '0';

    signal s_psel, s_penable, s_pwrite, s_pready, s_pslverror : std_logic := '0';
    signal s_paddr  : std_logic_vector(15 downto 0) := (others => '0');
    signal s_pwdata, s_prdata : std_logic_vector(31 downto 0) := (others => '0');
    signal m_psel, m_penable, m_pwrite, m_pready, m_pslverror : std_logic;
    signal m_paddr  : std_logic_vector(15 downto 0);
    signal m_pwdata, m_prdata : std_logic_vector(31 downto 0);

    signal gates : std_logic_vector(11 downto 0);
    signal gate_power_pwm : std_logic_vector(1 to 6);
    signal outputs_enable : std_logic;
    signal cfg_CBSEL : std_logic_vector(1 downto 0);
    signal cfg_ENA, cfg_CONFIG : std_logic;

    signal s_in     : apb_in_record;
    signal s_out    : apb_out_record;
    signal apb_in   : psu_apb_in_record;
    signal apb_out  : psu_apb_out_record;
    signal pins_in  : psu_pins_in_record;
    signal pins_out : psu_pins_out_record;

begin

    soc_clock <= not soc_clock after 2.5 ns;   -- 200 MHz, the SoC's peripheral clock
    clock     <= not clock after 4 ns;         -- 125 MHz
    clock_200 <= not clock_200 after 2.5 ns;

    main : process
        procedure apb(write : boolean; register_number : natural; data : std_logic_vector(31 downto 0);
                      result : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(soc_clock);
            s_psel   <= '1';
            s_penable <= '0';
            s_pwrite <= '1' when write else '0';
            s_paddr  <= std_logic_vector(to_unsigned(4 * register_number, 16));
            s_pwdata <= data;
            wait until rising_edge(soc_clock);
            s_penable <= '1';
            loop
                wait until rising_edge(soc_clock);
                exit when s_pready = '1';
            end loop;
            result := s_prdata;
            s_psel <= '0';
            s_penable <= '0';
        end procedure;

        procedure write_register(r : natural; data : natural) is
            variable unused : std_logic_vector(31 downto 0);
        begin
            apb(true, r, std_logic_vector(to_unsigned(data, 32)), unused);
        end procedure;

        procedure read_register(r : natural; result : out natural) is
            variable data : std_logic_vector(31 downto 0);
        begin
            apb(false, r, (others => '0'), data);
            result := to_integer(unsigned(data(30 downto 0)));
        end procedure;

        variable value : natural;
    begin
        test_runner_setup(runner, runner_cfg);
        wait for 200 ns;

        -- the scope (600): 8 generator sources and 33 probes, 8 channels
        read_register(608, value);
        check_equal(value / 2**24, 43, "scope sources");
        check_equal((value / 2**16) mod 256, 8, "scope channels");

        -- the version register (1335): the build's hash, here the testbench's build_info_pkg
        read_register(1335, value);
        check_equal(value mod 2**28, 16#1234567#, "version");

        -- the remote update (800): "RU", the application role of the testbench's build_info_pkg, its fallback timer
        -- running with 180 s
        read_register(800, value);
        check_equal(value, 16#5255_0001#, "remote update role");
        read_register(803, value);
        check_equal(value mod 2, 1, "fallback timer runs");
        check_equal(value / 2**16, 180, "fallback seconds");
        check_equal(cfg_CONFIG, '0', "no reconfiguration");

        -- registers of several blocks written and read back through the crossing
        write_register(1101, 16#0001_2345#);            -- DHB control's kp
        read_register(1101, value);
        check_equal(value, 16#0001_2345#, "DHB kp");
        write_register(1200 + 1, 7);                     -- waveform passes
        read_register(1200 + 1, value);
        check_equal(value, 7, "waveform passes");
        write_register(1121, 16#0078_0000#);             -- protection's overvoltage
        read_register(1121, value);
        check_equal(value, 16#0078_0000#, "overvoltage");

        -- nothing switches: every gate drive low, the gate supplies off
        check_equal(gates, std_logic_vector'(x"000"), "gate drives");
        check_equal(gate_power_pwm, std_logic_vector'("000000"), "gate supplies");
        check_equal(outputs_enable, '0', "the translators not yet enabled");

        -- the sequencer's hold of the output bridge's low sides, forced: those two gates at the pins and no other
        << signal dut.u_output_low_hold.hold : boolean >> <= force true;
        wait for 1 us;
        check_equal(gates, std_logic_vector'(x"0A0"), "both low sides of the output bridge on");
        << signal dut.u_output_low_hold.hold : boolean >> <= force false;
        wait for 1 us;
        check_equal(gates, std_logic_vector'(x"000"), "and off");

        test_runner_cleanup(runner);
    end process;

    cdc : entity work.apb_cdc
    port map(
        s_clock => soc_clock, s_reset => '0', s_in => s_in, s_out => s_out,
        m_clock => clock, m_out => apb_in, m_in => apb_out
    );
    s_in <= (psel => s_psel, penable => s_penable, pwrite => s_pwrite, paddr => s_paddr, pwdata => s_pwdata);
    s_prdata <= s_out.prdata;  s_pready <= s_out.pready;  s_pslverror <= s_out.pslverror;

    dut : entity work.psu_core
    port map(
        clock => clock, clock_200 => clock_200, apb_in => apb_in, apb_out => apb_out,
        pins_in => pins_in, pins_out => pins_out, axi_clock => clock_200, axi_reset => '0', scope_axi_out => open,
        scope_axi_in => (awready => '1', wready => '1', bvalid => '1', bresp => "00", arready => '0', rvalid => '0',
                         rdata => (others => '0'), rresp => "00", rlast => '0'),
        log_axi_out => open,
        log_axi_in => (awready => '1', wready => '1', bvalid => '1', bresp => "00", arready => '0', rvalid => '0',
                       rdata => (others => '0'), rresp => "00", rlast => '0'),
        status_in => (others => '0'), memory_request => open, memory_response => init_memory_response);
    pins_in <= (adc => (sec_sdo => '0', pri_sdo => '0', sdm_data => "000"), touch_dout => '0', cfg => (error => '0'),
                console_rx => '1', soc_reset => '0');
    gates(0) <= pins_out.dhb_primary.high;    gates(1) <= pins_out.dhb_primary.low;
    gates(2) <= pins_out.dhb_secondary.high;  gates(3) <= pins_out.dhb_secondary.low;
    gates(4) <= pins_out.output_leg1.high;    gates(5) <= pins_out.output_leg1.low;
    gates(6) <= pins_out.output_leg2.high;    gates(7) <= pins_out.output_leg2.low;
    gates(8) <= pins_out.input_leg1.high;     gates(9) <= pins_out.input_leg1.low;
    gates(10) <= pins_out.input_leg2.high;    gates(11) <= pins_out.input_leg2.low;
    gate_power_pwm <= pins_out.gate_power_pwm;
    outputs_enable <= pins_out.outputs_enable;
    cfg_CBSEL <= pins_out.cfg.cbsel;  cfg_ENA <= pins_out.cfg.ena;  cfg_CONFIG <= pins_out.cfg.config;

end vunit_simulation;
