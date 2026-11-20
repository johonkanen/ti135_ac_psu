-- The Tz100 card's SoC design, stage A of the bring-up (PLAN.md): the hard quad-core RISC-V with its LPDDR4,
-- the soft logic block of efx_hard_soc (UART0 console, SPI0 on the configuration flash, GPIO0, watchdog,
-- APB slave 0), two LEDs, and the J3 translators held off.
--
-- The ports are the Interface Designer project's (gen_peri.py, gen_ips.py, fix_peri.py): the hard SoC block's
-- AXI slave (axiA_*), DDR master (io_ddrMasters_0_*), interrupts, JTAG and clocks, the DDR controller's status,
-- and the GPIOs. Names must match tz100_soc.peri.xml (outflow/tz100_soc_template.v).
--
-- LEDs: led0_n blinks at 1.5 Hz from the peripheral clock (the FPGA is configured and PLL_BL1 runs), led1_n is
-- GPIO0 bit 0 (on when Linux writes 1). The DDR master port has no user yet: stage B's Ethernet DMA.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tz100_soc_top is
    port (
        -- clocks and resets from PLL_BL0 (system, memory, DDR) and PLL_BL1 (peripheral, DDR master)
        io_systemClk                            : in  std_logic;
        io_memoryClk                            : in  std_logic;
        io_sysFbClk                             : in  std_logic;
        io_memFbClk                             : in  std_logic;
        io_peripheralClk                        : in  std_logic;
        io_ddrMasters_0_clk                     : in  std_logic;
        pll_system_locked                       : in  std_logic;
        pll_peripheral_locked                   : in  std_logic;
        soc_pll_sys_clk_ext_clk                 : in  std_logic;
        soc_pll_peri_clk_ext_clk                : in  std_logic;
        io_peripheralReset                      : in  std_logic;
        io_systemReset                          : in  std_logic;
        io_ddrMasters_0_reset                   : in  std_logic;
        io_asyncReset                           : out std_logic;

        -- the FPGA JTAG TAP (USER1) to the SoC's debug module
        jtagCtrl_tck                            : in  std_logic;
        ut_jtagCtrl_capture                     : in  std_logic;
        ut_jtagCtrl_reset                       : in  std_logic;
        ut_jtagCtrl_enable                      : in  std_logic;
        ut_jtagCtrl_shift                       : in  std_logic;
        ut_jtagCtrl_tdi                         : in  std_logic;
        ut_jtagCtrl_update                      : in  std_logic;
        ut_jtagCtrl_tdo                         : out std_logic;
        jtagCtrl_tdo                            : in  std_logic;
        jtagCtrl_capture                        : out std_logic;
        jtagCtrl_enable                         : out std_logic;
        jtagCtrl_reset                          : out std_logic;
        jtagCtrl_shift                          : out std_logic;
        jtagCtrl_tdi                            : out std_logic;
        jtagCtrl_update                         : out std_logic;

        -- DDR controller configuration (the soft logic block runs it) and status
        cfg_done                                : in  std_logic;
        cfg_reset                               : out std_logic;
        cfg_sel                                 : out std_logic;
        cfg_start                               : out std_logic;
        ddr_inst1_CTRL_BUSY                     : in  std_logic;
        ddr_inst1_CTRL_CKE                      : in  std_logic_vector(1 downto 0);
        ddr_inst1_CTRL_CMD_Q_ALMOST_FULL        : in  std_logic;
        ddr_inst1_CTRL_DP_IDLE                  : in  std_logic;
        ddr_inst1_CTRL_INT                      : in  std_logic;
        ddr_inst1_CTRL_MEM_RST_VALID            : in  std_logic;
        ddr_inst1_CTRL_PORT_BUSY                : in  std_logic_vector(1 downto 0);
        ddr_inst1_CTRL_REFRESH                  : in  std_logic;

        -- the SoC's AXI master to the fabric (0xe8000000.., peripherals of the soft logic block)
        axiA_araddr                             : in  std_logic_vector(31 downto 0);
        axiA_arburst                            : in  std_logic_vector(1 downto 0);
        axiA_arcache                            : in  std_logic_vector(3 downto 0);
        axiA_arlen                              : in  std_logic_vector(7 downto 0);
        axiA_arlock                             : in  std_logic;
        axiA_arprot                             : in  std_logic_vector(2 downto 0);
        axiA_arqos                              : in  std_logic_vector(3 downto 0);
        axiA_arregion                           : in  std_logic_vector(3 downto 0);
        axiA_arsize                             : in  std_logic_vector(2 downto 0);
        axiA_arvalid                            : in  std_logic;
        axiA_arready                            : out std_logic;
        axiA_awaddr                             : in  std_logic_vector(31 downto 0);
        axiA_awburst                            : in  std_logic_vector(1 downto 0);
        axiA_awcache                            : in  std_logic_vector(3 downto 0);
        axiA_awlen                              : in  std_logic_vector(7 downto 0);
        axiA_awlock                             : in  std_logic;
        axiA_awprot                             : in  std_logic_vector(2 downto 0);
        axiA_awqos                              : in  std_logic_vector(3 downto 0);
        axiA_awregion                           : in  std_logic_vector(3 downto 0);
        axiA_awsize                             : in  std_logic_vector(2 downto 0);
        axiA_awvalid                            : in  std_logic;
        axiA_awready                            : out std_logic;
        axiA_wdata                              : in  std_logic_vector(31 downto 0);
        axiA_wlast                              : in  std_logic;
        axiA_wstrb                              : in  std_logic_vector(3 downto 0);
        axiA_wvalid                             : in  std_logic;
        axiA_wready                             : out std_logic;
        axiA_bresp                              : out std_logic_vector(1 downto 0);
        axiA_bvalid                             : out std_logic;
        axiA_bready                             : in  std_logic;
        axiA_rdata                              : out std_logic_vector(31 downto 0);
        axiA_rlast                              : out std_logic;
        axiA_rresp                              : out std_logic_vector(1 downto 0);
        axiA_rvalid                             : out std_logic;
        axiA_rready                             : in  std_logic;
        axiAInterrupt                           : out std_logic;

        -- the fabric's AXI master into the SoC's memory port (DDR), 128 bit
        io_ddrMasters_0_ar_ready                : in  std_logic;
        io_ddrMasters_0_aw_ready                : in  std_logic;
        io_ddrMasters_0_b_payload_id            : in  std_logic_vector(3 downto 0);
        io_ddrMasters_0_b_payload_resp          : in  std_logic_vector(1 downto 0);
        io_ddrMasters_0_b_valid                 : in  std_logic;
        io_ddrMasters_0_r_payload_data          : in  std_logic_vector(127 downto 0);
        io_ddrMasters_0_r_payload_id            : in  std_logic_vector(3 downto 0);
        io_ddrMasters_0_r_payload_last          : in  std_logic;
        io_ddrMasters_0_r_payload_resp          : in  std_logic_vector(1 downto 0);
        io_ddrMasters_0_r_valid                 : in  std_logic;
        io_ddrMasters_0_w_ready                 : in  std_logic;
        io_ddrMasters_0_ar_payload_addr         : out std_logic_vector(31 downto 0);
        io_ddrMasters_0_ar_payload_burst        : out std_logic_vector(1 downto 0);
        io_ddrMasters_0_ar_payload_cache        : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_ar_payload_id           : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_ar_payload_len          : out std_logic_vector(7 downto 0);
        io_ddrMasters_0_ar_payload_lock         : out std_logic;
        io_ddrMasters_0_ar_payload_prot         : out std_logic_vector(2 downto 0);
        io_ddrMasters_0_ar_payload_qos          : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_ar_payload_region       : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_ar_payload_size         : out std_logic_vector(2 downto 0);
        io_ddrMasters_0_ar_valid                : out std_logic;
        io_ddrMasters_0_aw_payload_addr         : out std_logic_vector(31 downto 0);
        io_ddrMasters_0_aw_payload_allStrb      : out std_logic;
        io_ddrMasters_0_aw_payload_burst        : out std_logic_vector(1 downto 0);
        io_ddrMasters_0_aw_payload_cache        : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_aw_payload_id           : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_aw_payload_len          : out std_logic_vector(7 downto 0);
        io_ddrMasters_0_aw_payload_lock         : out std_logic;
        io_ddrMasters_0_aw_payload_prot         : out std_logic_vector(2 downto 0);
        io_ddrMasters_0_aw_payload_qos          : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_aw_payload_region       : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_aw_payload_size         : out std_logic_vector(2 downto 0);
        io_ddrMasters_0_aw_valid                : out std_logic;
        io_ddrMasters_0_b_ready                 : out std_logic;
        io_ddrMasters_0_r_ready                 : out std_logic;
        io_ddrMasters_0_w_payload_data          : out std_logic_vector(127 downto 0);
        io_ddrMasters_0_w_payload_last          : out std_logic;
        io_ddrMasters_0_w_payload_strb          : out std_logic_vector(15 downto 0);
        io_ddrMasters_0_w_valid                 : out std_logic;

        -- interrupts into the SoC's PLIC (user interrupt A = PLIC 1 ... X = 24)
        userInterruptA                          : out std_logic;
        userInterruptB                          : out std_logic;
        userInterruptC                          : out std_logic;
        userInterruptD                          : out std_logic;
        userInterruptE                          : out std_logic;
        userInterruptF                          : out std_logic;
        userInterruptG                          : out std_logic;
        userInterruptH                          : out std_logic;
        userInterruptI                          : out std_logic;
        userInterruptJ                          : out std_logic;
        userInterruptK                          : out std_logic;
        userInterruptL                          : out std_logic;
        userInterruptM                          : out std_logic;
        userInterruptN                          : out std_logic;
        userInterruptO                          : out std_logic;
        userInterruptP                          : out std_logic;
        userInterruptQ                          : out std_logic;
        userInterruptR                          : out std_logic;
        userInterruptS                          : out std_logic;
        userInterruptT                          : out std_logic;
        userInterruptU                          : out std_logic;
        userInterruptV                          : out std_logic;
        userInterruptW                          : out std_logic;
        userInterruptX                          : out std_logic;

        -- board I/O
        system_uart_0_io_rxd                    : in  std_logic;
        system_uart_0_io_txd                    : out std_logic;
        system_spi_0_io_sclk_write              : out std_logic;
        system_spi_0_io_ss                      : out std_logic_vector(0 downto 0);
        system_spi_0_io_data_0_read             : in  std_logic;
        system_spi_0_io_data_0_write            : out std_logic;
        system_spi_0_io_data_0_writeEnable      : out std_logic;
        system_spi_0_io_data_1_read             : in  std_logic;
        system_spi_0_io_data_1_write            : out std_logic;
        system_spi_0_io_data_1_writeEnable      : out std_logic;
        system_spi_0_io_data_2_read             : in  std_logic;
        system_spi_0_io_data_2_write            : out std_logic;
        system_spi_0_io_data_2_writeEnable      : out std_logic;
        system_spi_0_io_data_3_read             : in  std_logic;
        system_spi_0_io_data_3_write            : out std_logic;
        system_spi_0_io_data_3_writeEnable      : out std_logic;
        led0_n                                  : out std_logic;
        led1_n                                  : out std_logic;
        j3_oe_n                                 : out std_logic
    );
end entity tz100_soc_top;

architecture rtl of tz100_soc_top is

    component hard_soc is
        port (
            io_peripheralClk : in std_logic;
            io_peripheralReset : in std_logic;
            io_asyncReset : out std_logic;
            io_gpio_sw_n : in std_logic;
            pll_peripheral_locked : in std_logic;
            pll_system_locked : in std_logic;
            jtagCtrl_capture : out std_logic;
            jtagCtrl_enable : out std_logic;
            jtagCtrl_reset : out std_logic;
            jtagCtrl_shift : out std_logic;
            jtagCtrl_tdi : out std_logic;
            jtagCtrl_tdo : in std_logic;
            jtagCtrl_update : out std_logic;
            ut_jtagCtrl_capture : in std_logic;
            ut_jtagCtrl_enable : in std_logic;
            ut_jtagCtrl_reset : in std_logic;
            ut_jtagCtrl_shift : in std_logic;
            ut_jtagCtrl_tdi : in std_logic;
            ut_jtagCtrl_tdo : out std_logic;
            ut_jtagCtrl_update : in std_logic;
            system_spi_0_io_data_0_read : in std_logic;
            system_spi_0_io_data_0_write : out std_logic;
            system_spi_0_io_data_0_writeEnable : out std_logic;
            system_spi_0_io_data_1_read : in std_logic;
            system_spi_0_io_data_1_write : out std_logic;
            system_spi_0_io_data_1_writeEnable : out std_logic;
            system_spi_0_io_data_2_read : in std_logic;
            system_spi_0_io_data_2_write : out std_logic;
            system_spi_0_io_data_2_writeEnable : out std_logic;
            system_spi_0_io_data_3_read : in std_logic;
            system_spi_0_io_data_3_write : out std_logic;
            system_spi_0_io_data_3_writeEnable : out std_logic;
            system_spi_0_io_sclk_write : out std_logic;
            system_spi_0_io_ss : out std_logic_vector(3 downto 0);
            system_uart_0_io_rxd : in std_logic;
            system_uart_0_io_txd : out std_logic;
            system_gpio_0_io_read : in std_logic_vector(3 downto 0);
            system_gpio_0_io_write : out std_logic_vector(3 downto 0);
            system_gpio_0_io_writeEnable : out std_logic_vector(3 downto 0);
            cfg_done : in std_logic;
            cfg_start : out std_logic;
            cfg_sel : out std_logic;
            cfg_reset : out std_logic;
            axiAInterrupt : out std_logic;
            axiA_awaddr : in std_logic_vector(31 downto 0);
            axiA_awlen : in std_logic_vector(7 downto 0);
            axiA_awsize : in std_logic_vector(2 downto 0);
            axiA_awburst : in std_logic_vector(1 downto 0);
            axiA_awlock : in std_logic;
            axiA_awcache : in std_logic_vector(3 downto 0);
            axiA_awprot : in std_logic_vector(2 downto 0);
            axiA_awqos : in std_logic_vector(3 downto 0);
            axiA_awregion : in std_logic_vector(3 downto 0);
            axiA_awvalid : in std_logic;
            axiA_awready : out std_logic;
            axiA_wdata : in std_logic_vector(31 downto 0);
            axiA_wstrb : in std_logic_vector(3 downto 0);
            axiA_wvalid : in std_logic;
            axiA_wlast : in std_logic;
            axiA_wready : out std_logic;
            axiA_bresp : out std_logic_vector(1 downto 0);
            axiA_bvalid : out std_logic;
            axiA_bready : in std_logic;
            axiA_araddr : in std_logic_vector(31 downto 0);
            axiA_arlen : in std_logic_vector(7 downto 0);
            axiA_arsize : in std_logic_vector(2 downto 0);
            axiA_arburst : in std_logic_vector(1 downto 0);
            axiA_arlock : in std_logic;
            axiA_arcache : in std_logic_vector(3 downto 0);
            axiA_arprot : in std_logic_vector(2 downto 0);
            axiA_arqos : in std_logic_vector(3 downto 0);
            axiA_arregion : in std_logic_vector(3 downto 0);
            axiA_arvalid : in std_logic;
            axiA_arready : out std_logic;
            axiA_rdata : out std_logic_vector(31 downto 0);
            axiA_rresp : out std_logic_vector(1 downto 0);
            axiA_rlast : out std_logic;
            axiA_rvalid : out std_logic;
            axiA_rready : in std_logic;
            userInterruptA : out std_logic;
            userInterruptB : out std_logic;
            userInterruptC : out std_logic;
            userInterruptD : out std_logic;
            userInterruptE : out std_logic;
            io_apbSlave_0_PADDR : out std_logic_vector(31 downto 0);
            io_apbSlave_0_PENABLE : out std_logic;
            io_apbSlave_0_PRDATA : in std_logic_vector(31 downto 0);
            io_apbSlave_0_PREADY : in std_logic;
            io_apbSlave_0_PSEL : out std_logic;
            io_apbSlave_0_PSLVERROR : in std_logic;
            io_apbSlave_0_PWDATA : out std_logic_vector(31 downto 0);
            io_apbSlave_0_PWRITE : out std_logic;
            system_watchdog_hardPanic_reset : out std_logic
        );
    end component hard_soc;

    signal soc_async_reset   : std_logic;
    signal watchdog_reset    : std_logic;
    signal spi_ss            : std_logic_vector(3 downto 0);
    signal gpio_write        : std_logic_vector(3 downto 0);
    signal gpio_write_enable : std_logic_vector(3 downto 0);

    -- APB slave 0 (0xe8100000, 64 kB): the PSU's register bus comes here; until then it answers 0
    signal apb_paddr   : std_logic_vector(31 downto 0);
    signal apb_penable : std_logic;
    signal apb_psel    : std_logic;
    signal apb_pwdata  : std_logic_vector(31 downto 0);
    signal apb_pwrite  : std_logic;

    signal blink_counter : unsigned(26 downto 0) := (others => '0');

begin

    u_soc : hard_soc
    port map (
        io_peripheralClk                   => io_peripheralClk,
        io_peripheralReset                 => io_peripheralReset,
        io_asyncReset                      => soc_async_reset,
        io_gpio_sw_n                       => '1',
        pll_peripheral_locked              => pll_peripheral_locked,
        pll_system_locked                  => pll_system_locked,
        jtagCtrl_capture                   => jtagCtrl_capture,
        jtagCtrl_enable                    => jtagCtrl_enable,
        jtagCtrl_reset                     => jtagCtrl_reset,
        jtagCtrl_shift                     => jtagCtrl_shift,
        jtagCtrl_tdi                       => jtagCtrl_tdi,
        jtagCtrl_tdo                       => jtagCtrl_tdo,
        jtagCtrl_update                    => jtagCtrl_update,
        ut_jtagCtrl_capture                => ut_jtagCtrl_capture,
        ut_jtagCtrl_enable                 => ut_jtagCtrl_enable,
        ut_jtagCtrl_reset                  => ut_jtagCtrl_reset,
        ut_jtagCtrl_shift                  => ut_jtagCtrl_shift,
        ut_jtagCtrl_tdi                    => ut_jtagCtrl_tdi,
        ut_jtagCtrl_tdo                    => ut_jtagCtrl_tdo,
        ut_jtagCtrl_update                 => ut_jtagCtrl_update,
        system_spi_0_io_data_0_read        => system_spi_0_io_data_0_read,
        system_spi_0_io_data_0_write       => system_spi_0_io_data_0_write,
        system_spi_0_io_data_0_writeEnable => system_spi_0_io_data_0_writeEnable,
        system_spi_0_io_data_1_read        => system_spi_0_io_data_1_read,
        system_spi_0_io_data_1_write       => system_spi_0_io_data_1_write,
        system_spi_0_io_data_1_writeEnable => system_spi_0_io_data_1_writeEnable,
        system_spi_0_io_data_2_read        => system_spi_0_io_data_2_read,
        system_spi_0_io_data_2_write       => system_spi_0_io_data_2_write,
        system_spi_0_io_data_2_writeEnable => system_spi_0_io_data_2_writeEnable,
        system_spi_0_io_data_3_read        => system_spi_0_io_data_3_read,
        system_spi_0_io_data_3_write       => system_spi_0_io_data_3_write,
        system_spi_0_io_data_3_writeEnable => system_spi_0_io_data_3_writeEnable,
        system_spi_0_io_sclk_write         => system_spi_0_io_sclk_write,
        system_spi_0_io_ss                 => spi_ss,
        system_uart_0_io_rxd               => system_uart_0_io_rxd,
        system_uart_0_io_txd               => system_uart_0_io_txd,
        system_gpio_0_io_read              => gpio_write,
        system_gpio_0_io_write             => gpio_write,
        system_gpio_0_io_writeEnable       => gpio_write_enable,
        cfg_done                           => cfg_done,
        cfg_start                          => cfg_start,
        cfg_sel                            => cfg_sel,
        cfg_reset                          => cfg_reset,
        axiAInterrupt                      => axiAInterrupt,
        axiA_awaddr                        => axiA_awaddr,
        axiA_awlen                         => axiA_awlen,
        axiA_awsize                        => axiA_awsize,
        axiA_awburst                       => axiA_awburst,
        axiA_awlock                        => axiA_awlock,
        axiA_awcache                       => axiA_awcache,
        axiA_awprot                        => axiA_awprot,
        axiA_awqos                         => axiA_awqos,
        axiA_awregion                      => axiA_awregion,
        axiA_awvalid                       => axiA_awvalid,
        axiA_awready                       => axiA_awready,
        axiA_wdata                         => axiA_wdata,
        axiA_wstrb                         => axiA_wstrb,
        axiA_wvalid                        => axiA_wvalid,
        axiA_wlast                         => axiA_wlast,
        axiA_wready                        => axiA_wready,
        axiA_bresp                         => axiA_bresp,
        axiA_bvalid                        => axiA_bvalid,
        axiA_bready                        => axiA_bready,
        axiA_araddr                        => axiA_araddr,
        axiA_arlen                         => axiA_arlen,
        axiA_arsize                        => axiA_arsize,
        axiA_arburst                       => axiA_arburst,
        axiA_arlock                        => axiA_arlock,
        axiA_arcache                       => axiA_arcache,
        axiA_arprot                        => axiA_arprot,
        axiA_arqos                         => axiA_arqos,
        axiA_arregion                      => axiA_arregion,
        axiA_arvalid                       => axiA_arvalid,
        axiA_arready                       => axiA_arready,
        axiA_rdata                         => axiA_rdata,
        axiA_rresp                         => axiA_rresp,
        axiA_rlast                         => axiA_rlast,
        axiA_rvalid                        => axiA_rvalid,
        axiA_rready                        => axiA_rready,
        -- A UART0, B SPI0, C/D GPIO0, E watchdog (ip/hard_soc/hard_soc.v)
        userInterruptA                     => userInterruptA,
        userInterruptB                     => userInterruptB,
        userInterruptC                     => userInterruptC,
        userInterruptD                     => userInterruptD,
        userInterruptE                     => userInterruptE,
        io_apbSlave_0_PADDR                => apb_paddr,
        io_apbSlave_0_PENABLE              => apb_penable,
        io_apbSlave_0_PRDATA               => (others => '0'),
        io_apbSlave_0_PREADY               => '1',
        io_apbSlave_0_PSEL                 => apb_psel,
        io_apbSlave_0_PSLVERROR            => '0',
        io_apbSlave_0_PWDATA               => apb_pwdata,
        io_apbSlave_0_PWRITE               => apb_pwrite,
        system_watchdog_hardPanic_reset    => watchdog_reset
    );

    io_asyncReset <= soc_async_reset or watchdog_reset;
    system_spi_0_io_ss(0) <= spi_ss(0);

    userInterruptF <= '0';
    userInterruptG <= '0';
    userInterruptH <= '0';
    userInterruptI <= '0';
    userInterruptJ <= '0';
    userInterruptK <= '0';
    userInterruptL <= '0';
    userInterruptM <= '0';
    userInterruptN <= '0';
    userInterruptO <= '0';
    userInterruptP <= '0';
    userInterruptQ <= '0';
    userInterruptR <= '0';
    userInterruptS <= '0';
    userInterruptT <= '0';
    userInterruptU <= '0';
    userInterruptV <= '0';
    userInterruptW <= '0';
    userInterruptX <= '0';

    -- no fabric master on the SoC's memory port yet
    io_ddrMasters_0_ar_payload_addr   <= (others => '0');
    io_ddrMasters_0_ar_payload_burst  <= "01";
    io_ddrMasters_0_ar_payload_cache  <= "1111";
    io_ddrMasters_0_ar_payload_id     <= (others => '0');
    io_ddrMasters_0_ar_payload_len    <= (others => '0');
    io_ddrMasters_0_ar_payload_lock   <= '0';
    io_ddrMasters_0_ar_payload_prot   <= (others => '0');
    io_ddrMasters_0_ar_payload_qos    <= (others => '0');
    io_ddrMasters_0_ar_payload_region <= (others => '0');
    io_ddrMasters_0_ar_payload_size   <= "100";
    io_ddrMasters_0_ar_valid          <= '0';
    io_ddrMasters_0_aw_payload_addr   <= (others => '0');
    io_ddrMasters_0_aw_payload_allStrb <= '0';
    io_ddrMasters_0_aw_payload_burst  <= "01";
    io_ddrMasters_0_aw_payload_cache  <= "1111";
    io_ddrMasters_0_aw_payload_id     <= (others => '0');
    io_ddrMasters_0_aw_payload_len    <= (others => '0');
    io_ddrMasters_0_aw_payload_lock   <= '0';
    io_ddrMasters_0_aw_payload_prot   <= (others => '0');
    io_ddrMasters_0_aw_payload_qos    <= (others => '0');
    io_ddrMasters_0_aw_payload_region <= (others => '0');
    io_ddrMasters_0_aw_payload_size   <= "100";
    io_ddrMasters_0_aw_valid          <= '0';
    io_ddrMasters_0_b_ready           <= '1';
    io_ddrMasters_0_r_ready           <= '1';
    io_ddrMasters_0_w_payload_data    <= (others => '0');
    io_ddrMasters_0_w_payload_last    <= '0';
    io_ddrMasters_0_w_payload_strb    <= (others => '0');
    io_ddrMasters_0_w_valid           <= '0';

    -- power stage outputs off: the translators to J3 disabled
    j3_oe_n <= '1';

    blink : process (io_peripheralClk)
    begin
        if rising_edge(io_peripheralClk) then
            blink_counter <= blink_counter + 1;
        end if;
    end process;
    led0_n <= blink_counter(blink_counter'high);
    led1_n <= not (gpio_write(0) and gpio_write_enable(0));

end architecture rtl;
