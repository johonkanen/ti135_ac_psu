library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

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
-- The ports are eth_stream_pkg's records, each stream's ready the other way. The DMA's tdest goes to the MAC with
-- every frame.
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
    signal gap_open : std_logic;
    signal mac_tvalid : std_logic;

begin

    u_segmenter : entity work.tx_tso_segmenter
    port map(clock => clock, reset => reset, s => dma, s_tready => dma_tready, m => segments,
             m_tready => segments_tready, counters => open);

    -- the DMA's destination with the segments
    to_inserter <= (tvalid => segments.tvalid, tdata => segments.tdata, tkeep => '1', tdest => dma.tdest,
                    tlast => segments.tlast);

    u_checksums : entity work.tx_checksum_inserter
    port map(clock => clock, reset => reset, s => to_inserter, s_tready => segments_tready, m => checked,
             m_tready => checked_tready);

    -- the pause after a frame: the stream to the MAC closed for it
    gap_open       <= '1' when gap = 0 else '0';
    mac_tvalid     <= checked.tvalid and gap_open;
    checked_tready <= mac_tready and gap_open;
    mac <= (tvalid => mac_tvalid, tdata => checked.tdata, tkeep => '1', tdest => checked.tdest, tlast => checked.tlast);

    process(clock)
    begin
        if rising_edge(clock) then
            if mac_tvalid = '1' and mac_tready = '1' and checked.tlast = '1' then
                gap <= g_gap_clocks;
            elsif gap /= 0 then
                gap <= gap - 1;
            end if;
        end if;
    end process;

end architecture rtl;
