library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;
    use work.eth_stream_pkg.all;

-- tx_tso_segmenter with ARP frames and TCP frames within the MTU (both must pass unchanged) and TCP frames of
-- 1.5 to 8.5 kB to be segmented, with segment sizes 1460, 536 and 1448 (the last with TCP options), one of them an
-- exact multiple of its segment size. Input gaps, bytes with tkeep low (also carrying the tlast) and output
-- backpressure are random. Frame n is a function of n: the checker rebuilds it and the segments it must become.
entity tx_tso_segmenter_tb is
    generic(runner_cfg : string);
end entity tx_tso_segmenter_tb;

architecture sim of tx_tso_segmenter_tb is
    constant frame_count : natural := 150;

    type byte_array is array (natural range <>) of natural range 0 to 255;
    subtype frame_bytes is byte_array(0 to 8999);
    type frame_type is record
        data    : frame_bytes;
        length  : natural;
        tso     : boolean;
        hdr_len : natural;
        mss     : natural;
        payload : natural;
    end record;

    function hash(a, b : natural) return natural is
        variable x : unsigned(31 downto 0);
    begin
        x := resize(to_unsigned(a, 32) * to_unsigned(2654435, 32), 32) + to_unsigned(b * 40503 + 12345, 32);
        x := x xor shift_right(x, 13);
        x := resize(x * to_unsigned(1103515, 32), 32);
        x := x xor shift_right(x, 16);
        return to_integer(x(30 downto 0));
    end function;

    function make_frame(n : natural) return frame_type is
        variable f : frame_type;
        variable kind, doff, total : natural;
    begin
        kind := n mod 5;
        for i in f.data'range loop
            f.data(i) := hash(n, i) mod 256;
        end loop;
        f.tso := false; f.hdr_len := 0; f.mss := 0; f.payload := 0;
        if kind = 0 then                        -- ARP
            f.length := 42;
            f.data(12) := 8; f.data(13) := 6;
            return f;
        end if;
        doff := 5;
        if kind = 4 then doff := 8; end if;
        f.hdr_len := 34 + 4 * doff;
        if kind = 1 then
            f.payload := hash(n, 9001) mod (1500 - 20 - 4 * doff + 1);     -- within the MTU
        else
            f.tso := true;
            f.payload := 1500 + hash(n, 9002) mod 7000;
            if kind = 2 then f.mss := 1460; elsif kind = 3 then f.mss := 536; else f.mss := 1448; end if;
            if n = 7 then f.payload := 2 * 1460; end if;
        end if;
        total := 20 + 4 * doff + f.payload;
        f.length := 14 + total;
        f.data(12) := 8; f.data(13) := 0;
        f.data(14) := 16#45#;
        f.data(16) := total / 256; f.data(17) := total mod 256;
        f.data(20) := 16#40#; f.data(21) := 0;
        f.data(23) := 6;
        f.data(46) := doff * 16;
        f.data(47) := 16#10# + 16#08# * (hash(n, 9003) mod 2) + (hash(n, 9004) mod 2) + 16#80# * (hash(n, 9005) mod 2);
        if f.tso then
            f.data(50) := f.mss / 256; f.data(51) := f.mss mod 256;
        end if;
        return f;
    end function;

    signal clock : std_logic := '0';
    signal reset : std_logic := '1';
    signal s_tvalid, s_tready, s_tkeep, s_tlast : std_logic := '0';
    signal s_tdata : std_logic_vector(7 downto 0) := (others => '0');
    signal m_tvalid, m_tready, m_tlast : std_logic := '0';
    signal m_tdata : std_logic_vector(7 downto 0);
    signal checked : natural := 0;
    signal s_stream, m_stream : eth_stream_record := eth_stream_idle;

begin
    clock <= not clock after 4 ns;

    dut : entity work.tx_tso_segmenter
    port map(clock => clock, reset => reset, s => s_stream, s_tready => s_tready, m => m_stream,
             m_tready => m_tready, counters => open);
    s_stream <= (tvalid => s_tvalid, tdata => s_tdata, tkeep => (0 => s_tkeep), tdest => "0000", tlast => s_tlast);
    m_tvalid <= m_stream.tvalid;  m_tdata <= m_stream.tdata;  m_tlast <= m_stream.tlast;

    main : process
    begin
        test_runner_setup(runner, runner_cfg);
        wait until checked = frame_count for 400 ms;
        check_equal(checked, frame_count, "frames checked");
        test_runner_cleanup(runner);
    end process;

    driver : process
        variable f : frame_type;
        variable r, k : natural := 0;
        procedure beat(data : natural; keep, last : std_logic) is
        begin
            s_tvalid <= '1'; s_tdata <= std_logic_vector(to_unsigned(data, 8)); s_tkeep <= keep; s_tlast <= last;
            wait until rising_edge(clock) and s_tready = '1';
            s_tvalid <= '0';
        end procedure;
    begin
        wait for 40 ns;
        wait until rising_edge(clock);
        reset <= '0';
        for n in 0 to frame_count - 1 loop
            f := make_frame(n);
            for i in 0 to f.length - 1 loop
                k := (k + 1) mod 50000; r := hash(n + 77, k);
                if r mod 23 = 0 then
                    for g in 0 to r / 64 mod 5 loop wait until rising_edge(clock); end loop;
                end if;
                if r mod 41 = 0 then
                    beat(r / 128 mod 256, '0', '0');            -- a byte not kept
                end if;
                if i = f.length - 1 and n mod 3 = 1 then
                    beat(f.data(i), '1', '0');
                    beat(0, '0', '1');                          -- the tlast on a byte not kept
                elsif i = f.length - 1 then
                    beat(f.data(i), '1', '1');
                else
                    beat(f.data(i), '1', '0');
                end if;
            end loop;
        end loop;
        wait;
    end process;

    ready : process
        variable k : natural := 0;
    begin
        wait until rising_edge(clock);
        k := (k + 1) mod 50000;
        if hash(555, k) mod 7 = 0 then m_tready <= '0'; else m_tready <= '1'; end if;
    end process;

    checker : process
        variable f : frame_type;
        variable rem_bytes, seg, offset, segment, e, id0, seq_lo : natural;
        variable last_seg : boolean;
        procedure expect(value : natural; last : boolean; what : string) is
        begin
            wait until rising_edge(clock) and m_tvalid = '1' and m_tready = '1';
            check_equal(to_integer(unsigned(m_tdata)), value, what);
            check_equal(m_tlast = '1', last, what & " tlast");
        end procedure;
    begin
        for n in 0 to frame_count - 1 loop
            f := make_frame(n);
            if not f.tso then
                for i in 0 to f.length - 1 loop
                    expect(f.data(i), i = f.length - 1, "frame " & to_string(n) & " byte " & to_string(i));
                end loop;
            else
                rem_bytes := f.payload; offset := 0; segment := 0;
                id0 := f.data(18) * 256 + f.data(19);
                while rem_bytes > 0 loop
                    seg := minimum(f.mss, rem_bytes);
                    last_seg := seg = rem_bytes;
                    for i in 0 to f.hdr_len - 1 loop
                        e := f.data(i);
                        case i is
                            when 16 => e := (f.hdr_len - 14 + seg) / 256;
                            when 17 => e := (f.hdr_len - 14 + seg) mod 256;
                            when 18 => e := ((id0 + segment) mod 65536) / 256;
                            when 19 => e := (id0 + segment) mod 256;
                            when 38 | 39 | 40 | 41 =>
                                e := to_integer(resize(shift_right(
                                    to_unsigned(f.data(38), 8) & to_unsigned(f.data(39), 8) & to_unsigned(f.data(40), 8)
                                    & to_unsigned(f.data(41), 8) + to_unsigned(offset, 32), 8 * (41 - i)), 8));
                            when 47 =>
                                if not last_seg then
                                    e := e - (e mod 2) - 8 * ((e / 8) mod 2);
                                end if;
                                if segment > 0 then
                                    e := e mod 128;
                                end if;
                            when others => null;
                        end case;
                        expect(e, false, "frame " & to_string(n) & " segment " & to_string(segment) & " header " & to_string(i));
                    end loop;
                    for i in 0 to seg - 1 loop
                        expect(f.data(f.hdr_len + offset + i), i = seg - 1,
                               "frame " & to_string(n) & " segment " & to_string(segment) & " payload " & to_string(i));
                    end loop;
                    rem_bytes := rem_bytes - seg; offset := offset + seg; segment := segment + 1;
                end loop;
            end if;
            checked <= n + 1;
        end loop;
        wait;
    end process;
end architecture sim;
