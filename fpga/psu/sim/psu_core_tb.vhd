LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;

library vunit_lib;
context vunit_lib.vunit_context;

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

    signal scope_tvalid, scope_tlast : std_logic;
    signal scope_tdata  : std_logic_vector(63 downto 0);
    signal scope_tkeep  : std_logic_vector(7 downto 0);
    signal gates : std_logic_vector(11 downto 0);
    signal gate_power_pwm : std_logic_vector(1 to 6);
    signal outputs_enable : std_logic;
    signal cfg_CBSEL : std_logic_vector(1 downto 0);
    signal cfg_ENA, cfg_CONFIG : std_logic;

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

        -- the scope (600): 8 generator sources and 26 probes, 8 channels
        read_register(608, value);
        check_equal(value / 2**24, 34, "scope sources");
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

        test_runner_cleanup(runner);
    end process;

    cdc : entity work.apb_cdc
    port map(
        s_clock => soc_clock, s_reset => '0',
        s_psel => s_psel, s_penable => s_penable, s_pwrite => s_pwrite, s_paddr => s_paddr,
        s_pwdata => s_pwdata, s_prdata => s_prdata, s_pready => s_pready, s_pslverror => s_pslverror,
        m_clock => clock,
        m_psel => m_psel, m_penable => m_penable, m_pwrite => m_pwrite, m_paddr => m_paddr,
        m_pwdata => m_pwdata, m_prdata => m_prdata, m_pready => m_pready, m_pslverror => m_pslverror
    );

    dut : entity work.psu_core
    port map(
        clock => clock, clock_200 => clock_200,
        psel => m_psel, penable => m_penable, pwrite => m_pwrite, paddr => m_paddr, pwdata => m_pwdata,
        prdata => m_prdata, pready => m_pready, pslverror => m_pslverror,
        scope_tvalid => scope_tvalid, scope_tready => '1', scope_tdata => scope_tdata,
        scope_tkeep => scope_tkeep, scope_tlast => scope_tlast, status_in => (others => '0'),
        adc_sclk => open, adc_cs_n => open, adc_sdo => '0', adc_mux => open,
        adc_pri_sclk => open, adc_pri_cs_n => open, adc_pri_sdo => '0', adc_pri_mux => open,
        dab_primary_hi => gates(0), dab_primary_low => gates(1),
        dab_secondary_hi => gates(2), dab_secondary_low => gates(3),
        output_inu_leg1_hi => gates(4), output_inu_leg1_low => gates(5),
        output_inu_leg2_hi => gates(6), output_inu_leg2_low => gates(7),
        grid_inu_leg1_hi => gates(8), grid_inu_leg1_low => gates(9),
        grid_inu_leg2_hi => gates(10), grid_inu_leg2_low => gates(11),
        primary_bypass_relay => open, secondary_bypass_relay => open,
        gate_power_pwm => gate_power_pwm,
        sdm_clock => open, grid_inu_sdm_data => '0', output_inu_sdm_data => '0', dab_sdm_data => '0',
        lcd_cs => open, lcd_reset => open, lcd_dc => open, lcd_sck => open, lcd_mosi => open, lcd_led => open,
        touch_cs => open, touch_clk => open, touch_din => open, touch_dout => '0',
        outputs_enable => outputs_enable,
        cfg_CBSEL => cfg_CBSEL, cfg_ENA => cfg_ENA, cfg_CONFIG => cfg_CONFIG, cfg_ERROR => '0'
    );

end vunit_simulation;
