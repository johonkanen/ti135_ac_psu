library ieee;
    use ieee.std_logic_1164.all;

-- The Ethernet frames' byte stream between the DMA, the transmit path's stages and the MAC (AXI stream, 8 bits):
-- what goes with the data, the ready coming back as a signal of its own.
package eth_stream_pkg is

    type eth_stream_record is record
        tvalid : std_logic;
        tdata  : std_logic_vector(7 downto 0);
        tkeep  : std_logic;                      -- the byte counts ('0': a beat without one)
        tdest  : std_logic_vector(3 downto 0);   -- the DMA's, passed on to the MAC's wrapper
        tlast  : std_logic;                      -- a frame's last byte
    end record;

    constant eth_stream_idle : eth_stream_record :=
        (tvalid => '0', tdata => (others => '0'), tkeep => '1', tdest => (others => '0'), tlast => '0');

end package eth_stream_pkg;
