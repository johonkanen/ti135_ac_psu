library ieee;
    use ieee.std_logic_1164.all;

    use work.axi_stream_pkg.all;

-- The Ethernet frames' byte stream between the DMA, the transmit path's stages and the MAC: an axi_stream_pkg
-- stream of 8 bits (its calls work on it), tkeep a bit for the byte ('0': a beat without one), tdest the DMA's,
-- passed on to the MAC's wrapper, tlast a frame's last byte. The ready comes back as a signal of its own.
package eth_stream_pkg is

    subtype eth_stream_record is axi_stream_record(tdata(7 downto 0), tkeep(0 downto 0), tdest(3 downto 0));

    constant eth_stream_idle : eth_stream_record :=
        (tvalid => '0', tdata => (others => '0'), tkeep => "1", tdest => (others => '0'), tlast => '0');

end package eth_stream_pkg;
