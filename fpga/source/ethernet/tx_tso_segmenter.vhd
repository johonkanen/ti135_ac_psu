library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_stream_pkg.all;
    use work.eth_stream_pkg.all;

-- TCP segmentation offload for the TSEMAC's transmit path: an 8 bit AXI stream stage between the transmit
-- DMA and tx_checksum_inserter. Linux hands the driver TCP frames of up to 64 kB (NETIF_F_TSO); this cuts each
-- into frames of one segment, the headers repeated in front of every piece, so the kernel builds, queues and
-- frees one packet where it handled 44.
--
-- A frame is segmented when it is Ethernet II IPv4 (no VLAN tag) with a 20 byte IP header, not a fragment,
-- TCP, and its IP total length is over 1500 (the MTU: such a frame cannot go out as it is). The segment size
-- (the payload bytes of a segment, gso_size) comes in the TCP checksum field, where the driver puts it: the
-- checksums are tx_checksum_inserter's to fill in, behind this stage. Every other frame passes unchanged.
--
-- Per segment: the IP total length, the IP identification counting up from the frame's, the TCP sequence number
-- advanced by the payload sent, FIN and PSH only in the last segment, CWR only in the first. The IP and TCP
-- checksum fields go out as they came (the inserter computes both from scratch).
--
-- The headers (up to 14 + 20 + 60 bytes) are kept in registers while the payload streams through, a byte a
-- clock; the input waits while headers go out. Bytes with tkeep low are dropped (a one byte stage in front, so
-- that a tlast on such a byte still ends the frame).
entity tx_tso_segmenter is
    port(
        -- diagnostic counters since reset, 32 bits each: 0 frames in, 1 frames segmented, 2 segments out,
        -- 3 segmented frames that ended before their IP total length, 4 that went on after it, 5 frames passed on
        -- unchanged
        clock    : in std_logic;
        reset    : in std_logic;
        -- eth_stream_pkg's records (axi_stream_pkg's calls): the frames in and out, each with its ready the other way
        s        : in eth_stream_record;
        s_tready : out std_logic;
        m        : out eth_stream_record;
        m_tready : in std_logic;
        counters : out std_logic_vector(6*32-1 downto 0);
        -- where it stands, for eth_tx_path's status
        status   : out std_logic_vector(31 downto 0)
    );
end entity tx_tso_segmenter;

architecture rtl of tx_tso_segmenter is
    constant header_max : natural := 94;    -- 14 + 20 + 60
    constant mtu        : natural := 1500;
    subtype byte is std_logic_vector(7 downto 0);
    type byte_array is array (natural range <>) of byte;

    -- the input with the tkeep low bytes taken out: a byte is held until it is known whether it is the last
    signal hold_valid, hold_last : std_logic := '0';
    signal hold_data             : byte := (others => '0');
    signal c_valid, c_ready, c_last : std_logic;

    type state_type is (capture, setup, header, payload, drain);
    signal state : state_type := capture;

    signal hdr        : byte_array(0 to header_max - 1) := (others => (others => '0'));
    signal count      : natural range 0 to 127 := 0;      -- bytes of the frame captured
    signal hdr_len    : natural range 0 to 127 := 0;      -- bytes of header to send
    signal tcp_end    : natural range 0 to 127 := 127;    -- capturing: where the TCP header ends, once known
    signal index      : natural range 0 to 127 := 0;
    signal ethertype_hi : byte := (others => '0');
    signal fragment   : boolean := false;
    signal candidate  : boolean := false;                 -- IPv4 TCP over the MTU: segmented if the header is whole
    signal tso        : boolean := false;
    signal frame_done : boolean := false;                 -- passing: the frame ended inside the captured bytes
    signal total_length : unsigned(15 downto 0) := (others => '0');
    signal mss, remaining, seg_len, left, seg_total, ip_id : unsigned(15 downto 0) := (others => '0');
    signal seq        : unsigned(31 downto 0) := (others => '0');
    signal flags      : byte := (others => '0');
    signal first, seg_last : boolean := false;
    type counter_array is array (0 to 5) of unsigned(31 downto 0);
    signal counter : counter_array := (others => (others => '0'));
    signal s_ready : std_logic;   -- s_tready, as read here
    signal m_out   : eth_stream_record;

begin

    m <= m_out;

    process(clock)
    begin
        if rising_edge(clock) then
            status(6 downto 0)   <= std_logic_vector(to_unsigned(count, 7));
            status(13 downto 7)  <= std_logic_vector(to_unsigned(index, 7));
            status(20 downto 14) <= std_logic_vector(to_unsigned(hdr_len, 7));
            status(23 downto 21) <= std_logic_vector(to_unsigned(state_type'pos(state), 3));
            status(24) <= hold_valid;
            status(25) <= hold_last;
            status(26) <= '1' when tso else '0';
            status(27) <= '1' when frame_done else '0';
            status(28) <= '1' when candidate else '0';
            status(31 downto 29) <= (others => '0');
        end if;
    end process;
    counters <= std_logic_vector(counter(5)) & std_logic_vector(counter(4)) & std_logic_vector(counter(3))
                & std_logic_vector(counter(2)) & std_logic_vector(counter(1)) & std_logic_vector(counter(0));

    c_valid <= '1' when hold_valid = '1' and (hold_last = '1' or (stream_data_is_valid(s)
                                                                  and (stream_data_is_kept(s) or stream_is_last(s))))
               else '0';
    c_last  <= '1' when hold_last = '1' or (stream_data_is_valid(s) and stream_is_last(s) and not stream_data_is_kept(s))
               else '0';
    s_ready  <= '1' when hold_valid = '0' or (hold_last = '0' and c_ready = '1') else '0';
    s_tready <= s_ready;

    c_ready <= '1' when state = capture or state = drain or (state = payload and m_tready = '1') else '0';

    -- the output: a header byte (the segment's fields put in), or the payload's byte; the segmenter has no tdest
    -- (the path takes the DMA's past it)
    process(all)
        variable d    : byte;
        variable last : boolean;
    begin
        last := false;
        if state = header then
            d := hdr(index mod header_max);
            if tso then
                case index is
                    when 16 => d := std_logic_vector(seg_total(15 downto 8));
                    when 17 => d := std_logic_vector(seg_total(7 downto 0));
                    when 18 => d := std_logic_vector(ip_id(15 downto 8));
                    when 19 => d := std_logic_vector(ip_id(7 downto 0));
                    when 38 => d := std_logic_vector(seq(31 downto 24));
                    when 39 => d := std_logic_vector(seq(23 downto 16));
                    when 40 => d := std_logic_vector(seq(15 downto 8));
                    when 41 => d := std_logic_vector(seq(7 downto 0));
                    when 47 =>
                        d := flags;
                        if not seg_last then
                            d(0) := '0';    -- FIN
                            d(3) := '0';    -- PSH
                        end if;
                        if not first then
                            d(7) := '0';    -- CWR
                        end if;
                    when others => null;
                end case;
            elsif frame_done and index = hdr_len - 1 then
                last := true;
            end if;
        else
            d := hold_data;
            if tso then
                last := left = 1 or c_last = '1';
            else
                last := c_last = '1';
            end if;
        end if;
        m_out <= eth_stream_idle;
        if state = header or (state = payload and c_valid = '1') then
            write_stream(m_out, d, last);
        end if;
    end process;

    process(clock)
        variable pass      : boolean;
        variable doff      : natural range 0 to 15;
        variable length_hi : unsigned(15 downto 0);
    begin
        if rising_edge(clock) then
            -- the one byte stage
            if c_valid = '1' and c_ready = '1' then
                hold_valid <= '0';
            end if;
            if write_was_accepted(s, s_ready) then
                if stream_data_is_kept(s) then
                    hold_data  <= get_stream_data(s);
                    hold_last  <= '1' when stream_is_last(s) else '0';
                    hold_valid <= '1';
                elsif stream_is_last(s) then
                    hold_valid <= '0';
                    hold_last  <= '0';
                end if;
            end if;

            if c_valid = '1' and c_ready = '1' and c_last = '1' then
                counter(0) <= counter(0) + 1;
            end if;
            if write_was_accepted(m_out, m_tready) and stream_is_last(m_out) then
                if tso then
                    counter(2) <= counter(2) + 1;
                else
                    counter(5) <= counter(5) + 1;
                end if;
            end if;

            case state is
                when capture =>
                    if c_valid = '1' then
                        pass := c_last = '1';
                        if count < header_max then
                            hdr(count) <= hold_data;
                        end if;
                        case count is
                            when 12 => ethertype_hi <= hold_data;
                            when 13 => pass := pass or ethertype_hi /= x"08" or hold_data /= x"00";
                            when 14 => pass := pass or hold_data /= x"45";
                            when 16 => total_length(15 downto 8) <= unsigned(hold_data);
                            when 17 => total_length(7 downto 0) <= unsigned(hold_data);
                            when 20 => fragment <= hold_data(5) = '1' or hold_data(4 downto 0) /= "00000";
                            when 21 => fragment <= fragment or hold_data /= x"00";
                            when 23 =>
                                pass := pass or hold_data /= x"06" or fragment or total_length <= mtu;
                                candidate <= not pass;
                            when 46 =>
                                doff := to_integer(unsigned(hold_data(7 downto 4)));
                                if doff < 5 then
                                    pass := true;
                                else
                                    tcp_end <= 34 + 4 * doff;
                                end if;
                            when others => null;
                        end case;
                        count <= count + 1;
                        if not pass and candidate and count + 1 = tcp_end then
                            -- the headers are whole: the segment size from the TCP checksum field
                            if hdr(50) = x"00" and hdr(51) = x"00" then
                                pass := true;
                            else
                                mss       <= unsigned(hdr(50)) & unsigned(hdr(51));
                                remaining <= total_length - to_unsigned(tcp_end - 14, 16);
                                hdr_len   <= tcp_end;
                                seq       <= unsigned(hdr(38)) & unsigned(hdr(39)) & unsigned(hdr(40)) & unsigned(hdr(41));
                                ip_id     <= unsigned(hdr(18)) & unsigned(hdr(19));
                                flags     <= hdr(47);
                                first     <= true;
                                tso       <= true;
                                state     <= setup;
                                counter(1) <= counter(1) + 1;
                            end if;
                        end if;
                        if pass then
                            hdr_len    <= count + 1;
                            tso        <= false;
                            frame_done <= c_last = '1';
                            index      <= 0;
                            state      <= header;
                        end if;
                    end if;

                when setup =>
                    if remaining <= mss then
                        seg_len   <= remaining;
                        seg_last  <= true;
                        seg_total <= remaining + to_unsigned(hdr_len - 14, 16);
                    else
                        seg_len   <= mss;
                        seg_last  <= false;
                        seg_total <= mss + to_unsigned(hdr_len - 14, 16);
                    end if;
                    index <= 0;
                    state <= header;

                when header =>
                    if m_tready = '1' then
                        if index = hdr_len - 1 then
                            left <= seg_len;
                            if not tso and frame_done then
                                state <= capture;
                            else
                                state <= payload;
                            end if;
                        else
                            index <= index + 1;
                        end if;
                    end if;

                when payload =>
                    if c_valid = '1' and m_tready = '1' then
                        left <= left - 1;
                        if not tso then
                            if c_last = '1' then
                                state <= capture;
                            end if;
                        elsif left = 1 or c_last = '1' then
                            if c_last = '1' then
                                state <= capture;
                                if not seg_last or left /= 1 then
                                    counter(3) <= counter(3) + 1;
                                end if;
                            elsif seg_last then
                                counter(4) <= counter(4) + 1;
                                state <= drain;     -- bytes after the IP total length: not sent
                            else
                                remaining <= remaining - seg_len;
                                seq       <= seq + seg_len;
                                ip_id     <= ip_id + 1;
                                first     <= false;
                                state     <= setup;
                            end if;
                        end if;
                    end if;

                when drain =>
                    if c_valid = '1' and c_last = '1' then
                        state <= capture;
                    end if;
            end case;

            -- a new frame
            if state /= capture then
                count     <= 0;
                tcp_end   <= 127;
                fragment  <= false;
                candidate <= false;
            end if;

            if reset = '1' then
                state      <= capture;
                hold_valid <= '0';
                hold_last  <= '0';
                count      <= 0;
                tcp_end    <= 127;
                fragment   <= false;
                candidate  <= false;
                tso        <= false;
            end if;
        end if;
    end process;

end architecture rtl;
