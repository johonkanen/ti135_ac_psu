LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;

library vunit_lib;
context vunit_lib.vunit_context;
    use work.psu_core_pkg.all;
    use work.axi_master_pkg.all;
    use work.apb_pkg.all;
    use work.scope_subsystem_pkg.all;

-- A start of the DHB with the whole of the PSU logic (psu_core) and link_sync on, as on the card: the board ADCs on their
-- models, the primary link at 130 V, the secondary at 5 V and brought up by the DHB's pulses at 6 V a ms. link_sync's
-- conversions and the output's sample timer's take the ADC's time while the DHB switches, and which of the positions had
-- what was left hung on the DHB's edges against the timer: as the precharge's pulses widen (its gate rises up to 2.8 us
-- earlier) the secondary's own reading stopped. On the card (2026-12-27) the precharge compared that reading, never saw
-- the link charged (124 V of 130), and the start was given up.
--
-- Checked: the precharge ends with the secondary within its margin (15 V) of the primary and the bridge runs; while it
-- runs the output relay's guard still gets new readings of the filter and of the terminal.
entity dhb_start_with_link_sync_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of dhb_start_with_link_sync_tb is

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

    signal secondary : real := 5.0;
    signal filter    : natural range 0 to 16383 := 8153;
    signal terminal  : natural range 0 to 16383 := 8138;
    signal sec_value, pri_value : natural range 0 to 16383 := 0;
    signal sec_sdo, pri_sdo : std_logic;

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

        write_register(1420, 16#010201#);               -- link_sync as the card has it
        write_register(700, 16#0701#);                  -- the secondary ADC's three positions, as psud sets them
        write_register(702, 600);                       -- its settling, 3 us, the card's too: one conversion between the syncs
        write_register(726, 1);                         -- the primary ADC's sample delay, the model's (the card's board: 5)
        write_register(781, 75000);                     -- the start as psud has it, but the pulses 500 ns from the start and
        write_register(782, 100);                       -- widened six times as fast
        write_register(784, 20);
        write_register(785, 253);
        write_register(786, 3200);                      -- 20 ms of running
        wait for 50 us;                                 -- the ADCs calibrated
        write_register(780, 1);
        for k in 1 to 120 loop
            wait for 200 us;
            read_register(780, value);
            exit when value mod 4 /= 1;
        end loop;
        info("the bridge's mode " & integer'image(value mod 4) & " with the secondary at " & integer'image(integer(secondary)) & " V");
        check_equal(value mod 4, 2, "the bridge running");
        check(secondary > 110.0, "the precharge not ended early");
        read_register(1427, value);
        check(value > 100, "link_sync's conversions made: " & integer'image(value));

        -- the relay's guard: both sides' readings follow
        for k in 1 to 2 loop
            filter   <= 8153 - 100 * k;
            terminal <= 8138 + 60 * k;
            wait for 3 ms;
            read_register(1352, value);
            info("the filter's average " & integer'image(value mod 65536) & ", the terminal's " & integer'image(value / 65536));
            check(abs(value mod 65536 - (65536 - 100 * k)) <= 1, "the filter's reading follows");
            check(abs(value / 65536 - 60 * k) <= 1, "the terminal's reading follows");
        end loop;
        read_register(780, value);
        check_equal(value mod 4, 2, "the bridge still running");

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
    pins_in <= (adc => (sec_sdo => sec_sdo, pri_sdo => pri_sdo, sdm_data => "000"), touch_dout => '0', cfg => (error => '0'),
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

    -- the secondary link up 6 V a ms while the DHB switches, as far as the primary
    link : process(clock)
        variable since_gate : natural := 10000;
    begin
        if rising_edge(clock) then
            since_gate := 0 when pins_out.dhb_primary.high = '1' else minimum(since_gate + 1, 10000);
            if since_gate < 1000 and secondary < 130.0 then
                secondary <= secondary + 6.0 * 8.0e-6;
            end if;
        end if;
    end process;

    sec_value <= integer(secondary * 16.85748) when pins_out.adc.sec.mux = "000" else
                 terminal when pins_out.adc.sec.mux = "001" else
                 filter   when pins_out.adc.sec.mux = "010" else 0;
    pri_value <= integer(130.0 * 16.85748) when pins_out.adc.pri.mux = "001" else 0;
    u_sec_adc : entity work.ads7056_model
    port map(pins_out.adc.sec.sclk, pins_out.adc.sec.cs_n, sec_sdo, sec_value, open, open);
    u_pri_adc : entity work.ads7056_model
    port map(pins_out.adc.pri.sclk, pins_out.adc.pri.cs_n, pri_sdo, pri_value, open, open);

    test_runner_watchdog(runner, 50 ms);

end vunit_simulation;
