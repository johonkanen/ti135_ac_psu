library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

-- tx_tso_segmenter into tx_checksum_inserter, as in the card's transmit path, with the input always valid (the DMA
-- at full rate) and the output taken like the MAC does (a pause after every frame): large TCP frames go in with the
-- segment size in the TCP checksum field, and every frame that comes out must be a whole segment with a correct
-- IPv4 header checksum and TCP checksum, the payload bytes in order.
entity tx_tso_chain_tb is
    generic(runner_cfg : string);
end entity tx_tso_chain_tb;

architecture sim of tx_tso_chain_tb is
    constant frame_count : natural := 60;
    type byte_array is array (natural range <>) of natural range 0 to 255;

    function hash(a, b : natural) return natural is
        variable x : unsigned(31 downto 0);
    begin
        x := resize(to_unsigned(a, 32) * to_unsigned(2654435, 32), 32) + to_unsigned((b mod 50000) * 40503 + 12345, 32);
        x := x xor shift_right(x, 13);
        x := resize(x * to_unsigned(1103515, 32), 32);
        x := x xor shift_right(x, 16);
        return to_integer(x(30 downto 0));
    end function;

    -- frame n: doff 5 or 8, segment size 1460 or 1448, payload 1500..40000; byte i of its payload is pay(n, i)
    function doff_of(n : natural) return natural is begin if n mod 2 = 0 then return 5; else return 8; end if; end function;
    function mss_of(n : natural) return natural is begin if n mod 2 = 0 then return 1460; else return 1448; end if; end function;
    function payload_of(n : natural) return natural is begin return 1500 + hash(n, 1) mod 38500; end function;
    function pay(n, i : natural) return natural is begin return hash(n * 7 + 3, i) mod 256; end function;
    function header_byte(n, i : natural) return natural is
        variable total : natural := 20 + 4 * doff_of(n) + payload_of(n);
    begin
        case i is
            when 12 => return 8;
            when 13 => return 0;
            when 14 => return 16#45#;
            when 16 => return total / 256;
            when 17 => return total mod 256;
            when 20 => return 16#40#;
            when 21 => return 0;
            when 23 => return 6;
            when 46 => return doff_of(n) * 16;
            when 47 => return 16#18#;
            when 50 => return mss_of(n) / 256;
            when 51 => return mss_of(n) mod 256;
            when others => return hash(n + 1000, i) mod 256;
        end case;
    end function;

    signal clock : std_logic := '0';
    signal reset : std_logic := '1';
    signal s_tvalid, s_tready, s_tlast : std_logic := '0';
    signal s_tdata : std_logic_vector(7 downto 0) := (others => '0');
    signal t_tvalid, t_tready, t_tlast : std_logic;
    signal t_tdata : std_logic_vector(7 downto 0);
    signal m_tvalid, m_tready, m_tlast : std_logic := '0';
    signal m_tdata : std_logic_vector(7 downto 0);
    signal checked : natural := 0;
begin
    clock <= not clock after 4 ns;

    segmenter : entity work.tx_tso_segmenter
    port map(clock, reset, s_tvalid, s_tready, s_tdata, '1', s_tlast, t_tvalid, t_tready, t_tdata, t_tlast, open);

    inserter : entity work.tx_checksum_inserter
    port map(clock => clock, reset => reset, s_tvalid => t_tvalid, s_tready => t_tready, s_tdata => t_tdata,
             s_tkeep => '1', s_tdest => "0000", s_tlast => t_tlast,
             m_tvalid => m_tvalid, m_tready => m_tready, m_tdata => m_tdata, m_tdest => open, m_tlast => m_tlast);

    main : process
    begin
        test_runner_setup(runner, runner_cfg);
        wait until checked = frame_count for 2000 ms;
        check_equal(checked, frame_count, "frames checked");
        test_runner_cleanup(runner);
    end process;

    driver : process
        variable length : natural;
    begin
        wait for 40 ns;
        wait until rising_edge(clock);
        reset <= '0';
        for n in 0 to frame_count - 1 loop
            length := 34 + 4 * doff_of(n) + payload_of(n);
            for i in 0 to length - 1 loop
                s_tvalid <= '1';
                if i < 34 + 4 * doff_of(n) then
                    s_tdata <= std_logic_vector(to_unsigned(header_byte(n, i), 8));
                else
                    s_tdata <= std_logic_vector(to_unsigned(pay(n, i - 34 - 4 * doff_of(n)), 8));
                end if;
                if i = length - 1 then s_tlast <= '1'; else s_tlast <= '0'; end if;
                wait until rising_edge(clock) and s_tready = '1';
            end loop;
            s_tvalid <= '0';
        end loop;
        wait;
    end process;

    -- the MAC: ready, with 24 clocks of pause after each frame (preamble, FCS, gap)
    mac : process
    begin
        m_tready <= '1';
        wait until rising_edge(clock) and m_tvalid = '1' and m_tlast = '1';
        m_tready <= '0';
        for i in 1 to 24 loop wait until rising_edge(clock); end loop;
    end process;

    checker : process
        variable f : byte_array(0 to 1599);
        variable length, hl, rem_bytes, seg, offset, sum, tcp_len : natural;
        procedure fold is begin while sum > 65535 loop sum := (sum mod 65536) + sum / 65536; end loop; end procedure;
    begin
        for n in 0 to frame_count - 1 loop
            hl := 34 + 4 * doff_of(n);
            rem_bytes := payload_of(n); offset := 0;
            while rem_bytes > 0 loop
                seg := minimum(mss_of(n), rem_bytes);
                length := 0;
                loop
                    wait until rising_edge(clock) and m_tvalid = '1' and m_tready = '1';
                    f(length) := to_integer(unsigned(m_tdata));
                    length := length + 1;
                    exit when m_tlast = '1';
                end loop;
                check_equal(length, hl + seg, "frame " & to_string(n) & " offset " & to_string(offset) & " length");
                check_equal(f(16) * 256 + f(17), hl - 14 + seg, "IP total length");
                for i in 0 to seg - 1 loop
                    if f(hl + i) /= pay(n, offset + i) then
                        check_equal(f(hl + i), pay(n, offset + i), "frame " & to_string(n) & " payload " & to_string(offset + i));
                    end if;
                end loop;
                sum := 0;
                for i in 0 to 9 loop sum := sum + f(14 + 2 * i) * 256 + f(15 + 2 * i); end loop;
                fold;
                check_equal(sum, 65535, "frame " & to_string(n) & " offset " & to_string(offset) & " IP header checksum");
                tcp_len := hl - 34 + seg;
                sum := 6 + tcp_len;
                for i in 26 to 33 loop
                    if i mod 2 = 0 then sum := sum + f(i) * 256; else sum := sum + f(i); end if;
                end loop;
                for i in 0 to tcp_len - 1 loop
                    if i mod 2 = 0 then sum := sum + f(34 + i) * 256; else sum := sum + f(34 + i); end if;
                end loop;
                fold;
                check_equal(sum, 65535, "frame " & to_string(n) & " offset " & to_string(offset) & " TCP checksum");
                rem_bytes := rem_bytes - seg; offset := offset + seg;
            end loop;
            checked <= n + 1;
        end loop;
        wait;
    end process;
end architecture sim;
