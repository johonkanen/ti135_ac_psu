library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;
    use work.axi_master_pkg.all;

-- The eMMC host as the SoC's platform takes it (tz100_soc_platform.v): emmc_host with its registers on an
-- AXI4-Lite slave in the peripheral clock (emmc_bus_axi) and its memory port in the memory port's clock
-- (emmc_axi_bridge), all ports plain signals by Efinix's names for the pins.
--
-- The pins are the card's as they are for Efinix's controller too: the outputs' DDIO registers on clk_200m
-- inverted, the clock pin's on clk_200m_shift inverted (the PLL's output 3), the inputs' on the receive clock,
-- the tuned clk_200m_cal (the PLL's output 2). The card's data strobe has input registers on that clock too.
entity emmc_host_soc is
    generic(
        g_fifo_address_bits : positive := 11     -- the data buffer: 2**g_fifo_address_bits words of 32 bits
    );
    port(
        clock           : in std_logic;     -- clk_200m
        reset           : in std_logic := '0';   -- the system's reset (any clock): the registers as after configuration

        -- the registers
        s_axi_aclk      : in std_logic;
        s_axi_awaddr    : in std_logic_vector(9 downto 0);
        s_axi_awvalid   : in std_logic;
        s_axi_awready   : out std_logic;
        s_axi_wdata     : in std_logic_vector(31 downto 0);
        s_axi_wstrb     : in std_logic_vector(3 downto 0);
        s_axi_wvalid    : in std_logic;
        s_axi_wready    : out std_logic;
        s_axi_bresp     : out std_logic_vector(1 downto 0);
        s_axi_bvalid    : out std_logic;
        s_axi_bready    : in std_logic;
        s_axi_araddr    : in std_logic_vector(9 downto 0);
        s_axi_arvalid   : in std_logic;
        s_axi_arready   : out std_logic;
        s_axi_rdata     : out std_logic_vector(31 downto 0);
        s_axi_rresp     : out std_logic_vector(1 downto 0);
        s_axi_rvalid    : out std_logic;
        s_axi_rlast     : out std_logic;
        s_axi_rready    : in std_logic;
        interrupt       : out std_logic;
        owns_pins       : out std_logic;    -- this host has the card's pins and the memory port (a vendor register)

        -- the memory
        m_axi_clk       : in std_logic;
        m_axi_awvalid   : out std_logic;
        m_axi_awready   : in std_logic;
        m_axi_awaddr    : out std_logic_vector(31 downto 0);
        m_axi_awlen     : out std_logic_vector(7 downto 0);
        m_axi_awsize    : out std_logic_vector(2 downto 0);
        m_axi_awburst   : out std_logic_vector(1 downto 0);
        m_axi_wvalid    : out std_logic;
        m_axi_wready    : in std_logic;
        m_axi_wdata     : out std_logic_vector(127 downto 0);
        m_axi_wstrb     : out std_logic_vector(15 downto 0);
        m_axi_wlast     : out std_logic;
        m_axi_bvalid    : in std_logic;
        m_axi_bready    : out std_logic;
        m_axi_bresp     : in std_logic_vector(1 downto 0);
        m_axi_arvalid   : out std_logic;
        m_axi_arready   : in std_logic;
        m_axi_araddr    : out std_logic_vector(31 downto 0);
        m_axi_arlen     : out std_logic_vector(7 downto 0);
        m_axi_arsize    : out std_logic_vector(2 downto 0);
        m_axi_arburst   : out std_logic_vector(1 downto 0);
        m_axi_rvalid    : in std_logic;
        m_axi_rready    : out std_logic;
        m_axi_rdata     : in std_logic_vector(127 downto 0);
        m_axi_rresp     : in std_logic_vector(1 downto 0);
        m_axi_rlast     : in std_logic;

        -- the card
        emmc_rstn       : out std_logic;
        emmc_clk_HI     : out std_logic;
        emmc_clk_LO     : out std_logic;
        emmc_cmd_OUT_HI : out std_logic;
        emmc_cmd_OUT_LO : out std_logic;
        emmc_cmd_OE     : out std_logic;
        emmc_cmd_IN_HI  : in std_logic;
        emmc_cmd_IN_LO  : in std_logic;
        emmc_dat_OUT_HI : out std_logic_vector(7 downto 0);
        emmc_dat_OUT_LO : out std_logic_vector(7 downto 0);
        emmc_dat_OE     : out std_logic_vector(7 downto 0);
        emmc_dat_IN_HI  : in std_logic_vector(7 downto 0);
        emmc_dat_IN_LO  : in std_logic_vector(7 downto 0);
        rx_clock        : in std_logic;
        probe_clock     : in std_logic := '0';   -- clk_200m_probe: the strobe's input registers' clock
        emmc_ds_IN_HI   : in std_logic := '0';     -- the card's data strobe: input registers as the lines'
        emmc_ds_IN_LO   : in std_logic := '0';
        pll_SHIFT       : out std_logic_vector(2 downto 0);
        pll_SHIFT_SEL   : out std_logic_vector(4 downto 0);
        pll_SHIFT_ENA   : out std_logic
    );
end entity emmc_host_soc;

architecture rtl of emmc_host_soc is

    signal bus_in     : emmc_bus_in_record;
    signal bus_out    : emmc_bus_out_record;
    signal axi_out, memory_out : axi_master_out_record;
    signal axi_in, memory_in   : axi_master_in_record;
    signal clock_pins : emmc_clock_pins_record;
    signal cmd_pins   : emmc_cmd_pins_record;
    signal dat_pins   : emmc_dat_pins_record;
    signal rx_pins    : emmc_rx_pins_record;
    signal settings   : emmc_settings_record;
    signal pll        : emmc_pll_shift_record;


    -- the system's reset in the host's clock and in the registers' bus's
    signal reset_sync, axi_reset_sync : std_logic_vector(2 downto 0) := "000";
    attribute async_reg : boolean;
    attribute async_reg of reset_sync, axi_reset_sync : signal is true;
    signal host_reset : boolean := false;

    -- the out ports from signals of this architecture, not as instances' actuals (PLAN.md: Efinity)
    signal awready, wready, bvalid, arready, rvalid, rlast, interrupt_i : std_logic;
    signal bresp, rresp : std_logic_vector(1 downto 0);
    signal rdata : std_logic_vector(31 downto 0);

begin

    process(clock)
    begin
        if rising_edge(clock) then
            reset_sync <= reset_sync(1 downto 0) & reset;
            host_reset <= reset_sync(2) = '1';
        end if;
    end process;

    process(s_axi_aclk)
    begin
        if rising_edge(s_axi_aclk) then
            axi_reset_sync <= axi_reset_sync(1 downto 0) & reset;
        end if;
    end process;

    u_bus : entity work.emmc_bus_axi
    port map(axi_clock => s_axi_aclk, axi_reset => axi_reset_sync(2), awaddr => s_axi_awaddr, awvalid => s_axi_awvalid, awready => awready,
             wdata => s_axi_wdata, wstrb => s_axi_wstrb, wvalid => s_axi_wvalid, wready => wready,
             bresp => bresp, bvalid => bvalid, bready => s_axi_bready, araddr => s_axi_araddr,
             arvalid => s_axi_arvalid, arready => arready, rdata => rdata, rresp => rresp,
             rvalid => rvalid, rlast => rlast, rready => s_axi_rready,
             clock => clock, bus_in => bus_in, bus_out => bus_out);

    u_host : entity work.emmc_host
    generic map(g_fifo_address_bits => g_fifo_address_bits)
    port map(clock => clock, reset => host_reset, bus_in => bus_in, bus_out => bus_out, interrupt => interrupt_i,
             axi_out => axi_out,
             axi_in => axi_in, clock_pins => clock_pins, cmd_pins => cmd_pins, dat_pins => dat_pins,
             rx_clock => rx_clock, probe_clock => probe_clock, rx_pins => rx_pins,
             settings => settings, pll => pll);

    u_bridge : entity work.emmc_axi_bridge
    port map(clock => clock, axi_out => axi_out, axi_in => axi_in, memory_clock => m_axi_clk,
             memory_out => memory_out, memory_in => memory_in);

    memory_in <= (awready => m_axi_awready, wready => m_axi_wready, bvalid => m_axi_bvalid, bresp => m_axi_bresp,
                  arready => m_axi_arready, rvalid => m_axi_rvalid, rdata => m_axi_rdata, rresp => m_axi_rresp,
                  rlast => m_axi_rlast);
    m_axi_awvalid <= memory_out.awvalid;
    m_axi_awaddr  <= memory_out.awaddr;
    m_axi_awlen   <= memory_out.awlen;
    m_axi_awsize  <= memory_out.awsize;
    m_axi_awburst <= memory_out.awburst;
    m_axi_wvalid  <= memory_out.wvalid;
    m_axi_wdata   <= memory_out.wdata;
    m_axi_wstrb   <= memory_out.wstrb;
    m_axi_wlast   <= memory_out.wlast;
    m_axi_bready  <= memory_out.bready;
    m_axi_arvalid <= memory_out.arvalid;
    m_axi_araddr  <= memory_out.araddr;
    m_axi_arlen   <= memory_out.arlen;
    m_axi_arsize  <= memory_out.arsize;
    m_axi_arburst <= memory_out.arburst;
    m_axi_rready  <= memory_out.rready;

    s_axi_awready <= awready;
    s_axi_wready  <= wready;
    s_axi_bresp   <= bresp;
    s_axi_bvalid  <= bvalid;
    s_axi_arready <= arready;
    s_axi_rdata   <= rdata;
    s_axi_rresp   <= rresp;
    s_axi_rvalid  <= rvalid;
    s_axi_rlast   <= rlast;
    interrupt     <= interrupt_i;

    rx_pins <= (cmd_hi => emmc_cmd_IN_HI, cmd_lo => emmc_cmd_IN_LO, dat_hi => emmc_dat_IN_HI,
                dat_lo => emmc_dat_IN_LO, ds_hi => emmc_ds_IN_HI, ds_lo => emmc_ds_IN_LO);
    emmc_rstn       <= settings.rst_n;
    emmc_clk_HI     <= clock_pins.clk_hi;
    emmc_clk_LO     <= clock_pins.clk_lo;
    emmc_cmd_OUT_HI <= cmd_pins.cmd_hi;
    emmc_cmd_OUT_LO <= cmd_pins.cmd_lo;
    emmc_cmd_OE     <= cmd_pins.cmd_oe;
    emmc_dat_OUT_HI <= dat_pins.dat_hi;
    emmc_dat_OUT_LO <= dat_pins.dat_lo;
    emmc_dat_OE     <= dat_pins.dat_oe;
    pll_SHIFT       <= pll.shift;
    pll_SHIFT_SEL   <= pll.shift_sel;
    pll_SHIFT_ENA   <= pll.shift_ena;

    owns_pins     <= '1' when settings.owns_pins else '0';

end architecture rtl;
