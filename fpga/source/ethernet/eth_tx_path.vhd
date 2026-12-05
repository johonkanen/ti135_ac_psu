library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_stream_pkg.all;
    use work.eth_stream_pkg.all;

-- The Ethernet transmit path between the DMA and the MAC, what Linux leaves to the FPGA (the efinix_tse driver's
-- patches; psud turns the offloads on when the image's capabilities say so):
--   tx_tso_segmenter      TCP frames over the MTU (up to 64 kB, the segment size in the TCP checksum field) cut
--                         into segments
--   tx_checksum_inserter  each frame's IPv4, TCP, UDP or ICMP checksum filled in (store and forward)
--   a pause of g_gap_clocks after every frame handed to the MAC's wrapper. The MAC needs 24 byte times a frame of
--   its own (preamble, FCS, gap), so frames arriving back to back, as the segmenter makes them, keep tseCore's
--   transmit FIFO (4096 bytes, no overflow protection) full all the time; on the card TCP then lost about 0.5 %
--   of its segments. With the pause the FIFO stays near empty and the wire is as busy as before.
--
-- The ports are eth_stream_pkg's records (axi_stream_pkg's calls), each stream's ready the other way. The DMA's
-- tdest goes to the MAC with every frame.
entity eth_tx_path is
    generic(
        g_gap_clocks : natural range 0 to 63 := 32
    );
    port(
        clock      : in std_logic;
        reset      : in std_logic;
        dma        : in eth_stream_record;
        dma_tready : out std_logic;
        mac        : out eth_stream_record;
        mac_tready : in std_logic
    );
end entity eth_tx_path;

architecture rtl of eth_tx_path is

    signal segments, to_inserter, checked : eth_stream_record;
    signal segments_tready, checked_tready : std_logic;
    signal gap      : natural range 0 to 63 := 0;
    signal to_mac   : eth_stream_record;   -- mac, as read here

begin

    u_segmenter : entity work.tx_tso_segmenter
    port map(clock => clock, reset => reset, s => dma, s_tready => dma_tready, m => segments,
             m_tready => segments_tready, counters => open);

    -- the DMA's destination with the segments
    process(all)
    begin
        to_inserter <= segments;
        set_stream_dest(to_inserter, get_stream_dest(dma));
    end process;

    u_checksums : entity work.tx_checksum_inserter
    port map(clock => clock, reset => reset, s => to_inserter, s_tready => segments_tready, m => checked,
             m_tready => checked_tready);

    -- the pause after a frame: the stream to the MAC closed for it
    process(all)
    begin
        to_mac <= eth_stream_idle;
        if stream_data_is_valid(checked) and gap = 0 then
            write_stream(to_mac, get_stream_data(checked), stream_is_last(checked));
        end if;
        set_stream_dest(to_mac, get_stream_dest(checked));
    end process;
    mac <= to_mac;
    checked_tready <= mac_tready when gap = 0 else '0';

    process(clock)
    begin
        if rising_edge(clock) then
            if write_was_accepted(to_mac, mac_tready) and stream_is_last(to_mac) then
                gap <= g_gap_clocks;
            elsif gap /= 0 then
                gap <= gap - 1;
            end if;
        end if;
    end process;

end architecture rtl;
