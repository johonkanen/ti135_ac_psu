library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;
    use work.eth_stream_pkg.all;

-- The card's Ethernet: eth_tx_path into eth_mac_soc (hVHDL_gigabit_ethernet's MAC in the SoC's wrapper), its RGMII
-- transmit looped to its receive through DDIO models, set up over AXI4-Lite by the Linux driver's writes (probe,
-- open). Frames go in as from the DMA, with gaps, small ones and TCP frames of up to 40 kB for the segmenter; every
-- segment must come out of the receive stream whole and in order, with the MAC's counters agreeing: a frame cut
-- short (0x8c) would be a gap within a frame, which this MAC does not allow and the transmit path must not make.
entity eth_mac_soc_tb is
    generic(runner_cfg : string);
end entity eth_mac_soc_tb;

architecture sim of eth_mac_soc_tb is

    constant frame_count : natural := 80;
    constant mss : natural := 1448;

    signal clock, axi_clock, rx_clock : std_logic := '0';
    signal axi_reset : std_logic := '1';
    signal pll_locked : std_logic := '0';

    signal awaddr, araddr, wdata, rdata : std_logic_vector(31 downto 0) := (others => '0');
    signal awvalid, awready, wvalid, wready, bvalid, arvalid, arready, rvalid : std_logic := '0';
    signal bresp, rresp : std_logic_vector(1 downto 0);

    signal path_status : std_logic_vector(127 downto 0);
    signal phy_rst, ext_rst, dma_rx_rst, tx_path_reset : std_logic;
    signal tx_resets : natural := 0;
    signal txd_hi, txd_lo, rxd_hi, rxd_lo : std_logic_vector(3 downto 0);
    signal ctl_hi, ctl_lo, rctl_hi, rctl_lo, txc_hi, txc_lo : std_logic;
    signal tx_pins, rx_hi, rx_lo : std_logic_vector(4 downto 0) := (others => '0');
    signal rx_pins : std_logic_vector(4 downto 0) := (others => '0');
    signal mdc, mdo, mdo_en, mdio : std_logic;

    signal dma, mac : eth_stream_record := eth_stream_idle;
    signal dma_ready, mac_ready : std_logic;
    signal m_valid, m_last : std_logic;
    signal m_ready : std_logic := '1';
    signal m_data : std_logic_vector(7 downto 0);

    signal run_source, abort_source, slow_sink : boolean := false;
    signal frame_in, frame_out, frames_received : natural := 0;
    signal first_frame : natural := 0;
    signal sent_clocks, sent_bytes : natural := 0;

    function hash(a, b : natural) return natural is
        variable x : unsigned(31 downto 0);
    begin
        x := resize(to_unsigned(a mod 65536, 32) * to_unsigned(2654435, 32), 32) + to_unsigned((b mod 50000) * 40503 + 12345, 32);
        x := x xor shift_right(x, 13);
        x := resize(x * to_unsigned(1103515, 32), 32);
        x := x xor shift_right(x, 16);
        return to_integer(x(30 downto 0));
    end function;

    -- every fourth frame TCP for the segmenter, the others of a local EtherType, 60 .. 1514 bytes
    function is_tcp(n : natural) return boolean is begin return n mod 4 = 3; end function;
    function payload_of(n : natural) return natural is
    begin
        if is_tcp(n) then return 1500 + hash(n, 1) mod 38500; end if;
        case n mod 16 is
            when 0 => return 46;
            when 1 => return 1500;
            when others => return 46 + hash(n, 1) mod 1455;
        end case;
    end function;
    function header_of(n : natural) return natural is
    begin
        if is_tcp(n) then return 66; end if;
        return 14;
    end function;
    function pay(n, i : natural) return natural is begin return hash(n * 7 + 3, i) mod 256; end function;
    function frame_byte(n, i : natural) return natural is
        constant total : natural := 52 + payload_of(n);
    begin
        if i >= header_of(n) then return pay(n, i - header_of(n)); end if;
        if i < 6 then return 2 * i + 2; end if;                        -- the MAC's own address
        if i < 12 then return 100 + i; end if;
        if not is_tcp(n) then
            if i = 12 then return 16#88#; else return 16#B5#; end if;
        end if;
        case i is
            when 12 => return 8;
            when 13 => return 0;
            when 14 => return 16#45#;
            when 16 => return total / 256;
            when 17 => return total mod 256;
            when 20 => return 16#40#;
            when 21 => return 0;
            when 23 => return 6;
            when 46 => return 16#80#;
            when 47 => return 16#18#;
            when 50 => return mss / 256;
            when 51 => return mss mod 256;
            when others => return hash(n + 1000, i) mod 256;
        end case;
    end function;

begin

    clock     <= not clock after 4 ns;
    axi_clock <= not axi_clock after 2.503 ns;
    rx_clock  <= transport clock after 4 ns;       -- the PHY's: 2 ns of loop and a quarter period
    -- the transmit stream's reset belongs to the MAC's clock: it changes with its edge only (issues.md 13)
    process(tx_path_reset)
    begin
        if tx_path_reset'event and now > 0 ns then
            check(clock = '1' and clock'last_event = 0 ns, "the transmit stream's reset in the MAC's clock");
            tx_resets <= tx_resets + 1;
        end if;
    end process;

    u_path : entity work.eth_tx_path
    generic map(g_gap_clocks => 0)
    port map(clock => clock, reset => tx_path_reset, dma => dma, dma_tready => dma_ready, mac => mac,
             mac_tready => mac_ready, status => path_status);

    dut : entity work.eth_mac_soc
    generic map(g_clocks_per_half_mdc => 4)
    port map(
        io_peripheralClk => axi_clock, io_peripheralReset => axi_reset, io_tseClk => clock, pll_locked => pll_locked,
        phy_sw_rst => phy_rst, mac_ext_rst => ext_rst, dma_rx_rst => dma_rx_rst, tx_stream_reset => tx_path_reset,
        rgmii_txd_HI => txd_hi, rgmii_txd_LO => txd_lo, rgmii_tx_ctl_HI => ctl_hi, rgmii_tx_ctl_LO => ctl_lo,
        rgmii_txc_HI => txc_hi, rgmii_txc_LO => txc_lo,
        rgmii_rxd_HI => rxd_hi, rgmii_rxd_LO => rxd_lo, rgmii_rx_ctl_HI => rctl_hi, rgmii_rx_ctl_LO => rctl_lo,
        rgmii_rxc => rx_clock, phy_mdi => mdio, phy_mdo => mdo, phy_mdo_en => mdo_en, phy_mdc => mdc,
        s_axi_awaddr => awaddr, s_axi_awvalid => awvalid, s_axi_awready => awready, s_axi_wdata => wdata,
        s_axi_wvalid => wvalid, s_axi_wready => wready, s_axi_bresp => bresp, s_axi_bvalid => bvalid,
        s_axi_bready => '1', s_axi_araddr => araddr, s_axi_arvalid => arvalid, s_axi_arready => arready,
        s_axi_rresp => rresp, s_axi_rdata => rdata, s_axi_rlast => open, s_axi_rvalid => rvalid, s_axi_rready => '1',
        s_eth_tx_tvalid => mac.tvalid, s_eth_tx_tready => mac_ready, s_eth_tx_tdata => mac.tdata,
        s_eth_tx_tlast => mac.tlast, eth_tx_status => path_status, m_eth_rx_tvalid => m_valid, m_eth_rx_tready => m_ready, m_eth_rx_tdata => m_data,
        m_eth_rx_tlast => m_last);

    mdio <= mdo when mdo_en = '1' else 'H';
    u_phy : entity work.mdio_phy_model
    generic map(g_phy_address => 1, g_output_delay => 20 ns)
    port map(mdc => mdc, mdio => mdio, link => true);

    -- the pins' DDIO registers, both ways
    process(clock)
        variable low : std_logic_vector(4 downto 0) := (others => '0');
    begin
        if rising_edge(clock) then
            tx_pins <= ctl_hi & txd_hi;
            low     := ctl_lo & txd_lo;
        end if;
        if falling_edge(clock) then tx_pins <= low; end if;
    end process;
    rx_pins <= transport tx_pins after 2 ns;
    process(rx_clock)
    begin
        if rising_edge(rx_clock) then
            rx_hi  <= rx_pins;
            (rctl_hi, rxd_hi) <= rx_hi;
            (rctl_lo, rxd_lo) <= rx_lo;
        end if;
        if falling_edge(rx_clock) then rx_lo <= rx_pins; end if;
    end process;

    -- the DMA: frames with a gap now and then
    source : process(clock)
        variable n, i, pause : natural := 0;
        variable sending : boolean := false;
        procedure offer is
        begin
            dma.tvalid <= '1';
            dma.tdata  <= std_logic_vector(to_unsigned(frame_byte(n, i), 8));
            dma.tlast  <= '1' when i = header_of(n) + payload_of(n) - 1 else '0';
        end procedure;
    begin
        if rising_edge(clock) then
            if tx_path_reset = '1' or abort_source then
                dma.tvalid <= '0'; dma.tlast <= '0'; sending := false; i := 0; n := first_frame; frame_in <= first_frame;
            else
                if dma.tvalid = '1' and dma_ready = '1' then
                    dma.tvalid <= '0'; dma.tlast <= '0';
                    if i = header_of(n) + payload_of(n) - 1 then
                        i := 0; n := n + 1; frame_in <= n; sending := false;
                    else
                        i := i + 1;
                    end if;
                    if hash(n, i + 7) mod 400 = 0 then pause := hash(n, i) mod 300; end if;
                end if;
                if pause > 0 then
                    pause := pause - 1;
                elsif (dma.tvalid = '0' or dma_ready = '1') and run_source and n < first_frame + frame_count then
                    offer;
                end if;
            end if;
        end if;
    end process;

    -- no gap within a frame on its way to the MAC
    process(clock)
        variable in_frame : boolean := false;
    begin
        if rising_edge(clock) then
            if tx_path_reset = '1' then
                in_frame := false;
            elsif mac_ready = '1' then
                assert not in_frame or mac.tvalid = '1' report "a gap within a frame to the MAC" severity failure;
                if mac.tvalid = '1' then in_frame := mac.tlast = '0'; end if;
            end if;
        end if;
    end process;

    -- how busy the line is: clocks with the enable, over the clocks since the first
    process(clock)
        variable started : boolean := false;
    begin
        if rising_edge(clock) then
            if ctl_hi = '1' then started := true; sent_bytes <= sent_bytes + 1; end if;
            if started then sent_clocks <= sent_clocks + 1; end if;
        end if;
    end process;

    -- the receive DMA: now and then not ready for 16 us, two thousand bytes on the line
    process(rx_clock)
        variable t : natural := 0;
    begin
        if rising_edge(rx_clock) then
            t := t + 1;
            if slow_sink and (t / 2048) mod 8 = 3 then m_ready <= '0'; else m_ready <= '1'; end if;
        end if;
    end process;

    checker : process(rx_clock)
        variable n, offset, i, segment, expected : natural := 0;
        variable started : boolean := false;
    begin
        if rising_edge(rx_clock) then
            if dma_rx_rst = '1' then
                n := first_frame; offset := 0; i := 0; frame_out <= first_frame; frames_received <= 0;
            elsif m_valid = '1' and m_ready = '1' then
                if is_tcp(n) then segment := minimum(mss, payload_of(n) - offset); else segment := payload_of(n); end if;
                -- the headers' lengths, sequence numbers and checksums are the segmenter's and the inserter's own tests'
                if i >= header_of(n) or i < 14 then
                    expected := frame_byte(n, i + offset * boolean'pos(i >= header_of(n)));
                    if to_integer(unsigned(m_data)) /= expected then
                        check_equal(to_integer(unsigned(m_data)), expected,
                                    "frame " & to_string(n) & " offset " & to_string(offset) & " byte " & to_string(i));
                    end if;
                end if;
                if m_last = '1' then
                    check_equal(i + 1, header_of(n) + segment, "length of frame " & to_string(n) & " offset " & to_string(offset));
                    frames_received <= frames_received + 1;
                    i := 0;
                    offset := offset + segment;
                    if offset >= payload_of(n) then n := n + 1; offset := 0; frame_out <= n; end if;
                else
                    i := i + 1;
                end if;
            end if;
        end if;
    end process;

    main : process
        variable value : std_logic_vector(31 downto 0);

        procedure write(address : natural; data : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(axi_clock);
            awaddr <= x"e910" & std_logic_vector(to_unsigned(address, 16)); wdata <= data;
            awvalid <= '1'; wvalid <= '1';
            wait until rising_edge(axi_clock) and awready = '1' and wready = '1';
            awvalid <= '0'; wvalid <= '0';
            wait until rising_edge(axi_clock) and bvalid = '1' for 2 us;
            check_equal(bvalid, '1', "a write's answer"); check_equal(bresp, std_logic_vector'("00"), "OKAY");
        end procedure;
        procedure read(address : natural) is
        begin
            wait until rising_edge(axi_clock);
            araddr <= x"e910" & std_logic_vector(to_unsigned(address, 16)); arvalid <= '1';
            wait until rising_edge(axi_clock) and arready = '1';
            arvalid <= '0';
            wait until rising_edge(axi_clock) and rvalid = '1' for 2 us;
            check_equal(rvalid, '1', "a read's answer"); check_equal(rresp, std_logic_vector'("00"), "OKAY");
            value := rdata;
        end procedure;
        procedure check_reads(address : natural; expected : std_logic_vector(31 downto 0); what : string) is
        begin
            read(address); check_equal(value, expected, what);
        end procedure;

        procedure reset_mac is                          -- __tsemac_device_reset, its 10 ms shortened
        begin
            write(16#204#, x"00000000");
            write(16#200#, x"00000001"); wait for 200 ns;
            write(16#200#, x"00000000"); wait for 200 ns;
            write(16#214#, x"00000000"); write(16#210#, x"00000000");
        end procedure;
        procedure open_interface is                     -- tsemac_open and tsemac_mac_link_up
        begin
            reset_mac;
            write(16#00c#, x"08060402"); write(16#010#, x"00000c0a");
            write(16#144#, x"ffffffff"); write(16#148#, x"0000ffff");
            write(16#208#, x"00000001"); write(16#20c#, x"00000001");
            wait for 200 ns;
            write(16#20c#, x"00000000"); write(16#208#, x"00000000");
            read(16#008#); write(16#008#, value or x"00000043");
            read(16#008#); write(16#008#, (value and x"fff8ffff") or x"00040000");
            check_reads(16#008#, x"00040043", "command config");
        end procedure;
        procedure wait_frames(count : natural) is
        begin
            wait until frame_out = count for 20 ms;
            check_equal(frame_out, count, "frames through");
            wait for 5 us;
        end procedure;
    begin
        test_runner_setup(runner, runner_cfg);
        wait for 100 ns;
        pll_locked <= '1'; axi_reset <= '0';
        wait for 100 ns;

        while test_suite loop
            if run("frames_and_segments_loop_back_whole") then
                open_interface;
                slow_sink <= true;
                run_source <= true;
                wait_frames(frame_count);
                check_reads(16#068#, std_logic_vector(to_unsigned(frames_received, 32)), "frames sent");
                check_reads(16#06c#, std_logic_vector(to_unsigned(frames_received, 32)), "frames received");
                check_reads(16#070#, x"00000000", "CRC errors");
                check_reads(16#088#, x"00000000", "receive errors");
                check_reads(16#08c#, x"00000000", "frames cut short");
                info(to_string(frames_received) & " frames, the line busy " & to_string(100 * sent_bytes / sent_clocks) & " %");
                check(frames_received > 300, "enough frames");
                -- the path at rest: the frames taken at its three places, nothing in it
                read(16#220#);
                check_equal(value(7 downto 0), std_logic_vector(to_unsigned(frame_count, 8)), "taken from the DMA");
                check_equal(value(15 downto 8), std_logic_vector(to_unsigned(frames_received mod 256, 8)), "from the segmenter");
                check_equal(value(23 downto 16), std_logic_vector(to_unsigned(frames_received mod 256, 8)), "by the MAC");
                check_equal(value(30 downto 24), std_logic_vector'("0001010"), "valid, ready and the reset");
                read(16#228#);
                check_equal(value(15 downto 0), value(31 downto 16), "the checksum stage empty");
                read(16#22c#);
                check_equal(value(31 downto 24), std_logic_vector'("10000000"), "and ready");
                read(16#230#);
                check_equal(value(2 downto 0), std_logic_vector'("000"), "no reset, the line idle");

            elsif run("the_interface_taken_down_and_up_within_frames") then
                for round in 0 to 11 loop
                    first_frame <= round * 5;
                    open_interface;
                    run_source <= true;
                    -- the first frames after each open all come, though the last round ended anywhere
                    wait until frame_out = round * 5 + 4 for 5 ms;
                    check_equal(frame_out, round * 5 + 4, "frames through in round " & to_string(round));
                    wait for (round * 1171) * 1 ns;
                    run_source <= false; abort_source <= true;
                    write(16#20c#, x"00000001");
                    abort_source <= false;
                end loop;
                check_reads(16#08c#, x"00000000", "frames cut short");
                check(tx_resets >= 2*12, "the resets seen");

            elsif run("registers_and_the_phy") then
                check_reads(16#000#, x"48564D31", "the MAC's name");
                -- where Efinix's MAC answers with a bus error, and beyond every register
                check_reads(16#004#, x"00000000", "no register");
                check_reads(16#014#, x"00000000", "no register");
                check_reads(16#218#, x"00000000", "no register");
                check_reads(16#620#, x"00000000", "no register");
                check_reads(16#8068#, x"00000000", "no register");
                write(16#620#, x"ffffffff");
                check_reads(16#208#, x"00000000", "not written by it");
                write(16#204#, x"00000001"); check_equal(phy_rst, '1', "PHY reset");
                write(16#204#, x"00000000"); check_equal(phy_rst, '0', "PHY released");
                write(16#100#, x"00000028");
                write(16#108#, x"00000102"); write(16#104#, x"00000001");
                loop read(16#114#); exit when value(1) = '0'; end loop;
                check_reads(16#110#, x"0000d565", "the PHY's identifier");
            end if;
        end loop;
        test_runner_cleanup(runner);
    end process;
    test_runner_watchdog(runner, 40 ms);
end architecture sim;
