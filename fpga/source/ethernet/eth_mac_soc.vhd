library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.ethernet_pkg.all;
    use work.apb_pkg.all;

-- The Ethernet MAC as the SoC's platform takes it (tz100_soc_platform.v): hVHDL_gigabit_ethernet's ethernet_mac in
-- the place of Efinix's tseCore, by its ports and its registers, so the efinix_tse drivers of Linux and U-Boot
-- work with either. All ports plain signals by Efinix's names for the pins.
--
-- registers, byte offsets, on an AXI4-Lite slave in the peripheral clock (one access at a time):
--   0x000        R   g_version, by which software can tell this MAC from Efinix's (which reads 0x10)
--   0x004..0x1ff     ethernet_mac's, across to io_tseClk (apb_cdc)
--   0x200        RW  bit 0 resets the MAC's registers
--   0x204        RW  bit 0 resets the PHY
--   0x208, 0x20c RW  bit 0 resets the DMA's receive and transmit streams, and what of theirs is in the MAC
--   0x220..0x22c R   eth_tx_path's status, 0x230 R the MAC's side of it: 0 tx_reset, 1 the MAC's reset, 2 the
--                line's enable, 3 its clock runs (toggles each 1.05 ms); read when the transmit side stands
--   0x210, 0x214 RW  bit 0, kept: Efinix's checksum engines, not here (eth_tx_path has the card's)
-- Any other address reads 0; none answers with an error, where Efinix's MAC does (a kernel panic: issues.md 31).
--
-- What Efinix's has and this does not: 10 and 100 Mb/s, pause frames. The frames received come without their FCS
-- whatever CRC_FWD says.
entity eth_mac_soc is
    generic(
        g_version       : std_logic_vector(31 downto 0) := x"48564D31";   -- "HVM1"
        g_rx_fifo_depth : positive := 16384;     -- bytes: ten full frames while the DMA waits for the memory
        g_clocks_per_half_mdc : positive := 25   -- 2.5 MHz
    );
    port(
        io_peripheralClk   : in std_logic;
        io_peripheralReset : in std_logic;
        io_tseClk          : in std_logic;       -- 125 MHz
        pll_locked         : in std_logic;
        phy_sw_rst         : out std_logic;
        mac_ext_rst        : out std_logic;
        dma_rx_rst         : out std_logic;
        -- the transmit stream's reset (0x20c, or no PLL lock) in io_tseClk, for all that runs there: the DMA's stream
        -- side, eth_tx_path and the MAC's transmitter leave it together
        tx_stream_reset    : out std_logic;

        rgmii_txd_HI       : out std_logic_vector(3 downto 0);
        rgmii_txd_LO       : out std_logic_vector(3 downto 0);
        rgmii_tx_ctl_HI    : out std_logic;
        rgmii_tx_ctl_LO    : out std_logic;
        rgmii_txc_HI       : out std_logic;
        rgmii_txc_LO       : out std_logic;
        rgmii_rxd_HI       : in std_logic_vector(3 downto 0);
        rgmii_rxd_LO       : in std_logic_vector(3 downto 0);
        rgmii_rx_ctl_HI    : in std_logic;
        rgmii_rx_ctl_LO    : in std_logic;
        rgmii_rxc          : in std_logic;
        phy_mdi            : in std_logic;
        phy_mdo            : out std_logic;
        phy_mdo_en         : out std_logic;
        phy_mdc            : out std_logic;

        s_axi_awaddr       : in std_logic_vector(31 downto 0);
        s_axi_awvalid      : in std_logic;
        s_axi_awready      : out std_logic;
        s_axi_wdata        : in std_logic_vector(31 downto 0);
        s_axi_wvalid       : in std_logic;
        s_axi_wready       : out std_logic;
        s_axi_bresp        : out std_logic_vector(1 downto 0);
        s_axi_bvalid       : out std_logic;
        s_axi_bready       : in std_logic;
        s_axi_araddr       : in std_logic_vector(31 downto 0);
        s_axi_arvalid      : in std_logic;
        s_axi_arready      : out std_logic;
        s_axi_rresp        : out std_logic_vector(1 downto 0);
        s_axi_rdata        : out std_logic_vector(31 downto 0);
        s_axi_rlast        : out std_logic;
        s_axi_rvalid       : out std_logic;
        s_axi_rready       : in std_logic;

        -- the frames to send, in io_tseClk; without gaps within a frame (eth_tx_path)
        s_eth_tx_tvalid    : in std_logic;
        s_eth_tx_tready    : out std_logic;
        s_eth_tx_tdata     : in std_logic_vector(7 downto 0);
        s_eth_tx_tlast     : in std_logic;
        eth_tx_status      : in std_logic_vector(127 downto 0) := (others => '0');
        -- the frames received, in rgmii_rxc
        m_eth_rx_tvalid    : out std_logic;
        m_eth_rx_tready    : in std_logic;
        m_eth_rx_tdata     : out std_logic_vector(7 downto 0);
        m_eth_rx_tlast     : out std_logic
    );
end entity eth_mac_soc;

architecture rtl of eth_mac_soc is

    -- the AXI side
    type axi_states is (idle, decode, apb_setup, apb_access, respond);
    signal axi_state : axi_states := idle;
    signal is_write  : boolean := false;
    signal address   : std_logic_vector(15 downto 0) := (others => '0');
    signal data      : std_logic_vector(31 downto 0) := (others => '0');
    signal read_data : std_logic_vector(31 downto 0) := (others => '0');
    signal awready_r, wready_r, arready_r, bvalid_r, rvalid_r : std_logic := '0';

    signal controls  : std_logic_vector(5 downto 0) := (others => '0');   -- 0x200 .. 0x214
    constant c_mac : natural := 0;
    constant c_phy : natural := 1;
    constant c_rx  : natural := 2;
    constant c_tx  : natural := 3;

    signal path_status, path_status_r : std_logic_vector(127 downto 0) := (others => '0');
    signal own_status, own_status_r   : std_logic_vector(3 downto 0) := (others => '0');
    signal alive : unsigned(17 downto 0) := (others => '0');

    signal bus_in, mac_bus_in   : apb_in_record;
    signal bus_out, mac_bus_out : apb_out_record;

    -- the resets, each a register of the peripheral clock, brought to its clock where it is used
    signal mac_reset_request, rx_reset, tx_reset : std_logic := '1';
    signal mac_reset_sync : std_logic_vector(1 downto 0) := (others => '1');
    attribute async_reg : boolean;
    attribute async_reg of mac_reset_sync : signal is true;
    signal tx_reset_sync   : std_logic_vector(1 downto 0) := (others => '1');
    attribute async_reg of tx_reset_sync : signal is true;
    signal tx_reset_stream : std_logic := '1';

    -- the MAC's outputs as signals of this architecture: an out port as an instance's actual is what Efinity's
    -- synthesis has got wrong (PLAN.md)
    signal rgmii_rx, rgmii_tx, tx_clock : rgmii_ddio_record;
    signal mdc, mdio_out, mdio_oe : std_logic;
    signal tx_tready, rx_tvalid, rx_tlast : std_logic;
    signal rx_tdata : std_logic_vector(7 downto 0);

begin

    s_axi_awready <= awready_r;
    s_axi_wready  <= wready_r;
    s_axi_bresp   <= "00";
    s_axi_bvalid  <= bvalid_r;
    s_axi_arready <= arready_r;
    s_axi_rresp   <= "00";
    s_axi_rdata   <= read_data;
    s_axi_rlast   <= '1';
    s_axi_rvalid  <= rvalid_r;

    bus_in.psel    <= '1' when axi_state = apb_setup or axi_state = apb_access else '0';
    bus_in.penable <= '1' when axi_state = apb_access else '0';
    bus_in.pwrite  <= '1' when is_write else '0';
    bus_in.paddr   <= address;
    bus_in.pwdata  <= data;

    registers : process(io_peripheralClk)
        variable number : natural range 0 to 7;
    begin
        if rising_edge(io_peripheralClk) then
            path_status   <= eth_tx_status;
            path_status_r <= path_status;
            own_status    <= alive(17) & rgmii_tx.hi(4) & mac_reset_sync(1) & tx_reset_stream;
            own_status_r  <= own_status;

            awready_r <= '0';
            wready_r  <= '0';
            arready_r <= '0';

            CASE axi_state is
                WHEN idle =>
                    if s_axi_awvalid = '1' and s_axi_wvalid = '1' then
                        awready_r <= '1';
                        wready_r  <= '1';
                        is_write  <= true;
                        address   <= s_axi_awaddr(15 downto 2) & "00";
                        data      <= s_axi_wdata;
                        axi_state <= decode;
                    elsif s_axi_arvalid = '1' then
                        arready_r <= '1';
                        is_write  <= false;
                        address   <= s_axi_araddr(15 downto 2) & "00";
                        axi_state <= decode;
                    end if;

                WHEN decode =>
                    read_data <= (others => '0');
                    axi_state <= respond;
                    number    := to_integer(unsigned(address(4 downto 2)));
                    if address = x"0000" then
                        read_data <= g_version;
                    elsif address(15 downto 9) = "0000000" then
                        axi_state <= apb_setup;
                    elsif address(15 downto 5) = "00000010000" and number <= controls'high then
                        if is_write then
                            controls(number) <= data(0);
                        end if;
                        read_data(0) <= controls(number);
                    elsif address(15 downto 4) = x"022" then
                        CASE address(3 downto 2) is
                            WHEN "00"   => read_data <= path_status_r(31 downto 0);
                            WHEN "01"   => read_data <= path_status_r(63 downto 32);
                            WHEN "10"   => read_data <= path_status_r(95 downto 64);
                            WHEN others => read_data <= path_status_r(127 downto 96);
                        end CASE;
                    elsif address = x"0230" then
                        read_data(3 downto 0) <= own_status_r;
                    end if;

                WHEN apb_setup =>
                    axi_state <= apb_access;

                WHEN apb_access =>
                    if bus_out.pready = '1' then
                        read_data <= bus_out.prdata;
                        axi_state <= respond;
                    end if;

                WHEN respond =>
                    if is_write then
                        bvalid_r <= '1';
                        if bvalid_r = '1' and s_axi_bready = '1' then
                            bvalid_r  <= '0';
                            axi_state <= idle;
                        end if;
                    else
                        rvalid_r <= '1';
                        if rvalid_r = '1' and s_axi_rready = '1' then
                            rvalid_r  <= '0';
                            axi_state <= idle;
                        end if;
                    end if;
            end CASE;

            mac_reset_request <= controls(c_mac) or not pll_locked;
            rx_reset          <= controls(c_rx) or not pll_locked;
            tx_reset          <= controls(c_tx) or not pll_locked;

            if io_peripheralReset = '1' then
                axi_state <= idle;
                bvalid_r  <= '0';
                rvalid_r  <= '0';
                controls  <= (others => '0');
            end if;
        end if;
    end process;

    phy_sw_rst  <= controls(c_phy);
    dma_rx_rst  <= controls(c_rx);
    mac_ext_rst <= not pll_locked;

    u_bus_crossing : entity work.apb_cdc
    port map(
        s_clock  => io_peripheralClk
        ,s_reset => io_peripheralReset
        ,s_in    => bus_in
        ,s_out   => bus_out
        ,m_clock => io_tseClk
        ,m_out   => mac_bus_in
        ,m_in    => mac_bus_out
    );

    process(io_tseClk)
    begin
        if rising_edge(io_tseClk) then
            tx_reset_sync   <= tx_reset_sync(0) & tx_reset;
            tx_reset_stream <= tx_reset_sync(1);
            alive <= alive + 1;
        end if;
    end process;

    tx_stream_reset <= tx_reset_stream;

    process(io_tseClk, mac_reset_request)
    begin
        if mac_reset_request = '1' then
            mac_reset_sync <= (others => '1');
        elsif rising_edge(io_tseClk) then
            mac_reset_sync <= mac_reset_sync(0) & '0';
        end if;
    end process;

------------------------------------------------------------------------
    rgmii_rx.hi <= rgmii_rx_ctl_HI & rgmii_rxd_HI;
    rgmii_rx.lo <= rgmii_rx_ctl_LO & rgmii_rxd_LO;

    u_mac : entity work.ethernet_mac
    generic map(
        g_rx_fifo_depth        => g_rx_fifo_depth
        ,g_clocks_per_half_mdc => g_clocks_per_half_mdc
    )
    port map(
        clock         => io_tseClk
        ,reset        => mac_reset_sync(1)
        ,tx_reset     => tx_reset_stream
        ,paddr        => mac_bus_in.paddr(8 downto 0)
        ,psel         => mac_bus_in.psel
        ,penable      => mac_bus_in.penable
        ,pwrite       => mac_bus_in.pwrite
        ,pwdata       => mac_bus_in.pwdata
        ,pready       => mac_bus_out.pready
        ,prdata       => mac_bus_out.prdata
        ,pslverror    => mac_bus_out.pslverror
        ,s_tvalid     => s_eth_tx_tvalid
        ,s_tready     => tx_tready
        ,s_tdata      => s_eth_tx_tdata
        ,s_tlast      => s_eth_tx_tlast
        ,rx_clock     => rgmii_rxc
        ,rx_reset     => rx_reset
        ,m_tvalid     => rx_tvalid
        ,m_tready     => m_eth_rx_tready
        ,m_tdata      => rx_tdata
        ,m_tlast      => rx_tlast
        ,rgmii_rx_in  => rgmii_rx
        ,rgmii_tx_out => rgmii_tx
        ,tx_clock_out => tx_clock
        ,mdc          => mdc
        ,mdio_out     => mdio_out
        ,mdio_oe      => mdio_oe
        ,mdio_in      => phy_mdi
        ,share_rx_out => open
    );

    s_eth_tx_tready <= tx_tready;
    m_eth_rx_tvalid <= rx_tvalid;
    m_eth_rx_tdata  <= rx_tdata;
    m_eth_rx_tlast  <= rx_tlast;

    rgmii_txd_HI    <= rgmii_tx.hi(3 downto 0);
    rgmii_txd_LO    <= rgmii_tx.lo(3 downto 0);
    rgmii_tx_ctl_HI <= rgmii_tx.hi(4);
    rgmii_tx_ctl_LO <= rgmii_tx.lo(4);
    rgmii_txc_HI    <= tx_clock.hi(0);
    rgmii_txc_LO    <= tx_clock.lo(0);
    phy_mdc         <= mdc;
    phy_mdo         <= mdio_out;
    phy_mdo_en      <= mdio_oe;

end architecture rtl;
