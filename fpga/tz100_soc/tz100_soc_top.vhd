library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.dhb_modulator_pkg.all;
    use work.ad_subsystem_pkg.all;
    use work.lcd_display_pkg.all;
    use work.scope_subsystem_pkg.all;
    use work.psu_core_pkg.all;
    use work.apb_pkg.all;
    use work.eth_stream_pkg.all;
    use work.axi_master_pkg.all;

-- The Tz100 card's top level: the SoC and what it needs in the fabric (tz100_soc_platform.v: the hard RISC-V's
-- buses, the DDR's masters, the Ethernet MAC, the eMMC, the scope's DMA; Efinix's modules, in Verilog), and the
-- power supply's logic (fpga/psu/psu_core.vhd) on the card's pins.
--
--   the register bus  the SoC's APB slave 0 (0xe8100000) below 0x8000, from the platform in io_peripheralClk's
--                     domain, across to the PSU logic's 125 MHz (apb_cdc)
--   the scope         psu_core's ring writer straight into the capture ring in DDR (a master of the platform's
--                     memory interconnect)
--   the measurement   psu_core's measurement log, every scaled measurement into its own ring in DDR (another
--   log               master of the interconnect)
--   Ethernet          the transmit path between the platform's DMA and its MAC (eth_tx_path: TCP segmentation,
--                     the checksums)
--   the pins          psu_core's by what they are (psu_core_pkg) put on the card's nets here, which are the power
--                     board's J11 signals (gen_peri.py PSU_PINS, checked against the ordered card by
--                     check_card_pins.py); the outputs go to J3 through the translators (j3_oe_n)
--
-- The ports are the Interface Designer project's (gen_peri.py, gen_ips.py, fix_peri.py); all but the PSU logic's
-- go to the platform as they are.
entity tz100_soc_top is
    port (
        -- clocks and resets: PLL_BL0 (system, memory, DDR), PLL_BL1 (peripheral, DDR master), PLL_BL2 (Ethernet),
        -- PLL_BR1 (eMMC, from the peripheral clock)
        io_systemClk                       : in  std_logic;
        io_memoryClk                       : in  std_logic;
        io_sysFbClk                        : in  std_logic;
        io_memFbClk                        : in  std_logic;
        io_peripheralClk                   : in  std_logic;
        io_ddrMasters_0_clk                : in  std_logic;
        io_tseClk                          : in  std_logic;
        clk_200m                           : in  std_logic;
        clk_200m_cal                       : in  std_logic;
        clk_200m_probe                     : in  std_logic;
        emmc_ds_IN_HI                      : in  std_logic;
        emmc_ds_IN_LO                      : in  std_logic;
        clk_200m_shift                     : in  std_logic;
        tse_emmc_fbClk                     : in  std_logic;
        psu_clk_200                        : in  std_logic;
        pll_system_locked                  : in  std_logic;
        pll_peripheral_locked              : in  std_logic;
        pll_tse_locked                     : in  std_logic;
        emmc_pll_locked                    : in  std_logic;
        soc_pll_sys_clk_ext_clk            : in  std_logic;
        soc_pll_peri_clk_ext_clk           : in  std_logic;
        tse_emmc_pll_ext_clk               : in  std_logic;
        io_peripheralReset                 : in  std_logic;
        io_systemReset                     : in  std_logic;
        io_ddrMasters_0_reset              : in  std_logic;
        io_asyncReset                      : out std_logic;
        pll_SHIFT                          : out std_logic_vector(2 downto 0);
        pll_SHIFT_SEL                      : out std_logic_vector(4 downto 0);
        pll_SHIFT_ENA                      : out std_logic;
        -- the FPGA JTAG TAP (USER1) to the SoC's debug module
        jtagCtrl_tck                       : in  std_logic;
        ut_jtagCtrl_capture                : in  std_logic;
        ut_jtagCtrl_reset                  : in  std_logic;
        ut_jtagCtrl_enable                 : in  std_logic;
        ut_jtagCtrl_shift                  : in  std_logic;
        ut_jtagCtrl_tdi                    : in  std_logic;
        ut_jtagCtrl_update                 : in  std_logic;
        ut_jtagCtrl_tdo                    : out std_logic;
        jtagCtrl_tdo                       : in  std_logic;
        jtagCtrl_capture                   : out std_logic;
        jtagCtrl_enable                    : out std_logic;
        jtagCtrl_reset                     : out std_logic;
        jtagCtrl_shift                     : out std_logic;
        jtagCtrl_tdi                       : out std_logic;
        jtagCtrl_update                    : out std_logic;
        -- DDR controller configuration (the soft logic block runs it) and status
        cfg_done                           : in  std_logic;
        cfg_reset                          : out std_logic;
        cfg_sel                            : out std_logic;
        cfg_start                          : out std_logic;
        ddr_inst1_CTRL_BUSY                : in  std_logic;
        ddr_inst1_CTRL_CKE                 : in  std_logic_vector(1 downto 0);
        ddr_inst1_CTRL_CMD_Q_ALMOST_FULL   : in  std_logic;
        ddr_inst1_CTRL_DP_IDLE             : in  std_logic;
        ddr_inst1_CTRL_INT                 : in  std_logic;
        ddr_inst1_CTRL_MEM_RST_VALID       : in  std_logic;
        ddr_inst1_CTRL_PORT_BUSY           : in  std_logic_vector(1 downto 0);
        ddr_inst1_CTRL_REFRESH             : in  std_logic;
        -- the SoC's AXI master to the fabric
        axiA_awaddr                        : in  std_logic_vector(31 downto 0);
        axiA_awlen                         : in  std_logic_vector(7 downto 0);
        axiA_awsize                        : in  std_logic_vector(2 downto 0);
        axiA_awburst                       : in  std_logic_vector(1 downto 0);
        axiA_awlock                        : in  std_logic;
        axiA_awcache                       : in  std_logic_vector(3 downto 0);
        axiA_awprot                        : in  std_logic_vector(2 downto 0);
        axiA_awqos                         : in  std_logic_vector(3 downto 0);
        axiA_awregion                      : in  std_logic_vector(3 downto 0);
        axiA_awvalid                       : in  std_logic;
        axiA_awready                       : out std_logic;
        axiA_wdata                         : in  std_logic_vector(31 downto 0);
        axiA_wstrb                         : in  std_logic_vector(3 downto 0);
        axiA_wvalid                        : in  std_logic;
        axiA_wlast                         : in  std_logic;
        axiA_wready                        : out std_logic;
        axiA_bresp                         : out std_logic_vector(1 downto 0);
        axiA_bvalid                        : out std_logic;
        axiA_bready                        : in  std_logic;
        axiA_araddr                        : in  std_logic_vector(31 downto 0);
        axiA_arlen                         : in  std_logic_vector(7 downto 0);
        axiA_arsize                        : in  std_logic_vector(2 downto 0);
        axiA_arburst                       : in  std_logic_vector(1 downto 0);
        axiA_arlock                        : in  std_logic;
        axiA_arcache                       : in  std_logic_vector(3 downto 0);
        axiA_arprot                        : in  std_logic_vector(2 downto 0);
        axiA_arqos                         : in  std_logic_vector(3 downto 0);
        axiA_arregion                      : in  std_logic_vector(3 downto 0);
        axiA_arvalid                       : in  std_logic;
        axiA_arready                       : out std_logic;
        axiA_rdata                         : out std_logic_vector(31 downto 0);
        axiA_rresp                         : out std_logic_vector(1 downto 0);
        axiA_rlast                         : out std_logic;
        axiA_rvalid                        : out std_logic;
        axiA_rready                        : in  std_logic;
        axiAInterrupt                      : out std_logic;
        -- the fabric's AXI master into the SoC's memory port, 128 bit
        io_ddrMasters_0_aw_valid           : out std_logic;
        io_ddrMasters_0_aw_ready           : in  std_logic;
        io_ddrMasters_0_aw_payload_addr    : out std_logic_vector(31 downto 0);
        io_ddrMasters_0_aw_payload_id      : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_aw_payload_region  : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_aw_payload_len     : out std_logic_vector(7 downto 0);
        io_ddrMasters_0_aw_payload_size    : out std_logic_vector(2 downto 0);
        io_ddrMasters_0_aw_payload_burst   : out std_logic_vector(1 downto 0);
        io_ddrMasters_0_aw_payload_lock    : out std_logic;
        io_ddrMasters_0_aw_payload_cache   : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_aw_payload_qos     : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_aw_payload_prot    : out std_logic_vector(2 downto 0);
        io_ddrMasters_0_aw_payload_allStrb : out std_logic;
        io_ddrMasters_0_w_valid            : out std_logic;
        io_ddrMasters_0_w_ready            : in  std_logic;
        io_ddrMasters_0_w_payload_data     : out std_logic_vector(127 downto 0);
        io_ddrMasters_0_w_payload_strb     : out std_logic_vector(15 downto 0);
        io_ddrMasters_0_w_payload_last     : out std_logic;
        io_ddrMasters_0_b_valid            : in  std_logic;
        io_ddrMasters_0_b_ready            : out std_logic;
        io_ddrMasters_0_b_payload_id       : in  std_logic_vector(3 downto 0);
        io_ddrMasters_0_b_payload_resp     : in  std_logic_vector(1 downto 0);
        io_ddrMasters_0_ar_valid           : out std_logic;
        io_ddrMasters_0_ar_ready           : in  std_logic;
        io_ddrMasters_0_ar_payload_addr    : out std_logic_vector(31 downto 0);
        io_ddrMasters_0_ar_payload_id      : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_ar_payload_region  : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_ar_payload_len     : out std_logic_vector(7 downto 0);
        io_ddrMasters_0_ar_payload_size    : out std_logic_vector(2 downto 0);
        io_ddrMasters_0_ar_payload_burst   : out std_logic_vector(1 downto 0);
        io_ddrMasters_0_ar_payload_lock    : out std_logic;
        io_ddrMasters_0_ar_payload_cache   : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_ar_payload_qos     : out std_logic_vector(3 downto 0);
        io_ddrMasters_0_ar_payload_prot    : out std_logic_vector(2 downto 0);
        io_ddrMasters_0_r_valid            : in  std_logic;
        io_ddrMasters_0_r_ready            : out std_logic;
        io_ddrMasters_0_r_payload_data     : in  std_logic_vector(127 downto 0);
        io_ddrMasters_0_r_payload_id       : in  std_logic_vector(3 downto 0);
        io_ddrMasters_0_r_payload_resp     : in  std_logic_vector(1 downto 0);
        io_ddrMasters_0_r_payload_last     : in  std_logic;
        -- interrupts into the SoC's PLIC (user interrupt A = PLIC 1 ... X = 24)
        userInterruptA                     : out std_logic;
        userInterruptB                     : out std_logic;
        userInterruptC                     : out std_logic;
        userInterruptD                     : out std_logic;
        userInterruptE                     : out std_logic;
        userInterruptF                     : out std_logic;
        userInterruptG                     : out std_logic;
        userInterruptH                     : out std_logic;
        userInterruptI                     : out std_logic;
        userInterruptJ                     : out std_logic;
        userInterruptK                     : out std_logic;
        userInterruptL                     : out std_logic;
        userInterruptM                     : out std_logic;
        userInterruptN                     : out std_logic;
        userInterruptO                     : out std_logic;
        userInterruptP                     : out std_logic;
        userInterruptQ                     : out std_logic;
        userInterruptR                     : out std_logic;
        userInterruptS                     : out std_logic;
        userInterruptT                     : out std_logic;
        userInterruptU                     : out std_logic;
        userInterruptV                     : out std_logic;
        userInterruptW                     : out std_logic;
        userInterruptX                     : out std_logic;
        -- console, configuration flash, LEDs, J3 translator enable
        system_uart_0_io_rxd               : in  std_logic;
        system_uart_0_io_txd               : out std_logic;
        system_spi_0_io_sclk_write         : out std_logic;
        system_spi_0_io_ss                 : out std_logic_vector(0 downto 0);
        system_spi_0_io_data_0_read        : in  std_logic;
        system_spi_0_io_data_0_write       : out std_logic;
        system_spi_0_io_data_0_writeEnable : out std_logic;
        system_spi_0_io_data_1_read        : in  std_logic;
        system_spi_0_io_data_1_write       : out std_logic;
        system_spi_0_io_data_1_writeEnable : out std_logic;
        system_spi_0_io_data_2_read        : in  std_logic;
        system_spi_0_io_data_2_write       : out std_logic;
        system_spi_0_io_data_2_writeEnable : out std_logic;
        system_spi_0_io_data_3_read        : in  std_logic;
        system_spi_0_io_data_3_write       : out std_logic;
        system_spi_0_io_data_3_writeEnable : out std_logic;
        led0_n                             : out std_logic;
        led1_n                             : out std_logic;
        j3_oe_n                            : out std_logic;
        -- Ethernet: RGMII, MDIO and reset of the RTL8211FDI
        rgmii_rxc                          : in  std_logic;
        rgmii_rxd_HI                       : in  std_logic_vector(3 downto 0);
        rgmii_rxd_LO                       : in  std_logic_vector(3 downto 0);
        rgmii_rx_ctl_HI                    : in  std_logic;
        rgmii_rx_ctl_LO                    : in  std_logic;
        rgmii_txd_HI                       : out std_logic_vector(3 downto 0);
        rgmii_txd_LO                       : out std_logic_vector(3 downto 0);
        rgmii_tx_ctl_HI                    : out std_logic;
        rgmii_tx_ctl_LO                    : out std_logic;
        rgmii_txc_HI                       : out std_logic;
        rgmii_txc_LO                       : out std_logic;
        phy_mdc                            : out std_logic;
        phy_mdi                            : in  std_logic;
        phy_mdo                            : out std_logic;
        phy_mdo_en                         : out std_logic;
        eth_rst_n                          : out std_logic;
        eth_int_n                          : in  std_logic;
        -- eMMC
        emmc_rstn                          : out std_logic;
        emmc_clk_HI                        : out std_logic;
        emmc_clk_LO                        : out std_logic;
        emmc_cmd_IN_HI                     : in  std_logic;
        emmc_cmd_IN_LO                     : in  std_logic;
        emmc_cmd_OUT_HI                    : out std_logic;
        emmc_cmd_OUT_LO                    : out std_logic;
        emmc_cmd_OE                        : out std_logic;
        emmc_dat_IN_HI                     : in  std_logic_vector(7 downto 0);
        emmc_dat_IN_LO                     : in  std_logic_vector(7 downto 0);
        emmc_dat_OUT_HI                    : out std_logic_vector(7 downto 0);
        emmc_dat_OUT_LO                    : out std_logic_vector(7 downto 0);
        emmc_dat_OE                        : out std_logic_vector(7 downto 0);
        -- the PSU logic's pins (fpga/psu/psu_core.vhd), by the card's net names = the power board's J11 signals;
        -- outputs to J3 through the translators (j3_oe_n)
        pwm_g1_iso                         : out std_logic;
        pwm_g2_iso                         : out std_logic;
        pwm_g3_iso                         : out std_logic;
        pwm_g4_iso                         : out std_logic;
        pwm_q5                             : out std_logic;
        pwm_q6                             : out std_logic;
        pwm_q7                             : out std_logic;   -- held low: Q7 is on pwm_q7_flywire
        pwm_q8                             : out std_logic;
        dab_pwm_pri_hi_iso                 : out std_logic;
        dab_pwm_pri_lo_iso                 : out std_logic;
        dab_pwm_hi_sec                     : out std_logic;
        dab_pwm_lo_sec                     : out std_logic;
        pwm_trans1_iso                     : out std_logic;
        pwm_trans2_iso                     : out std_logic;
        pwm_trans3_iso                     : out std_logic;
        pwm_trans4                         : out std_logic;
        pwm_trans5                         : out std_logic;
        pwm_trans6                         : out std_logic;
        gpio_bypass_rly_iso                : out std_logic;
        gpio_bypass_rly_isolated           : out std_logic;
        adclk_iso                          : out std_logic;
        inu_adclk                          : out std_logic;
        adclk_dab                          : out std_logic;
        mdata_iso                          : in  std_logic;
        mdata_inu                          : in  std_logic;
        mdata_dab                          : in  std_logic;
        cs1_iso                            : out std_logic;
        clk1_iso                           : out std_logic;
        sdata1_iso                         : in  std_logic;
        adasel0_iso                        : out std_logic;
        adasel1_iso                        : out std_logic;
        adasel2_iso                        : out std_logic;
        adc_cs_n                           : out std_logic;
        adc_sclk                           : out std_logic;
        adc_sdo                            : in  std_logic;
        adbsel0                            : out std_logic;
        adbsel1                            : out std_logic;
        adbsel2                            : out std_logic;
        lcd_cs_n                           : out std_logic;
        lcd_reset_n                        : out std_logic;
        lcd_dc                             : out std_logic;
        lcd_sck                            : out std_logic;
        lcd_mosi                           : out std_logic;
        lcd_led                            : out std_logic;
        t_cs_n                             : out std_logic;
        t_clk                              : out std_logic;
        t_din                              : out std_logic;
        -- the baseboard's flywire (gen_peri.py): Q7 out on the face panel header's T_DO pin, the touch data
        -- in on its T_IRQ pin
        pwm_q7_flywire                     : out std_logic;
        t_irq                              : in  std_logic;
        -- internal reconfiguration (remote update, in psu_core); its clock is the oscillator's, enabled here
        osc_ena                            : out std_logic;
        cfg_CBSEL                          : out std_logic_vector(1 downto 0);
        cfg_ENA                            : out std_logic;
        cfg_CONFIG                         : out std_logic;
        cfg_ERROR                          : in  std_logic
    );
end entity tz100_soc_top;

architecture rtl of tz100_soc_top is

    component tz100_soc_platform is
        port (
            -- clocks and resets: PLL_BL0 (system, memory, DDR), PLL_BL1 (peripheral, DDR master), PLL_BL2 (Ethernet),
            -- PLL_BR1 (eMMC, from the peripheral clock)
            io_systemClk                       : in  std_logic;
            io_memoryClk                       : in  std_logic;
            io_sysFbClk                        : in  std_logic;
            io_memFbClk                        : in  std_logic;
            io_peripheralClk                   : in  std_logic;
            io_ddrMasters_0_clk                : in  std_logic;
            io_tseClk                          : in  std_logic;
            clk_200m                           : in  std_logic;
            clk_200m_cal                       : in  std_logic;
            clk_200m_probe                     : in  std_logic;
            emmc_ds_IN_HI                      : in  std_logic;
            emmc_ds_IN_LO                      : in  std_logic;
            clk_200m_shift                     : in  std_logic;
            tse_emmc_fbClk                     : in  std_logic;
            pll_system_locked                  : in  std_logic;
            pll_peripheral_locked              : in  std_logic;
            pll_tse_locked                     : in  std_logic;
            emmc_pll_locked                    : in  std_logic;
            soc_pll_sys_clk_ext_clk            : in  std_logic;
            soc_pll_peri_clk_ext_clk           : in  std_logic;
            tse_emmc_pll_ext_clk               : in  std_logic;
            io_peripheralReset                 : in  std_logic;
            io_systemReset                     : in  std_logic;
            io_ddrMasters_0_reset              : in  std_logic;
            io_asyncReset                      : out std_logic;
            pll_SHIFT                          : out std_logic_vector(2 downto 0);
            pll_SHIFT_SEL                      : out std_logic_vector(4 downto 0);
            pll_SHIFT_ENA                      : out std_logic;
            -- the FPGA JTAG TAP (USER1) to the SoC's debug module
            jtagCtrl_tck                       : in  std_logic;
            ut_jtagCtrl_capture                : in  std_logic;
            ut_jtagCtrl_reset                  : in  std_logic;
            ut_jtagCtrl_enable                 : in  std_logic;
            ut_jtagCtrl_shift                  : in  std_logic;
            ut_jtagCtrl_tdi                    : in  std_logic;
            ut_jtagCtrl_update                 : in  std_logic;
            ut_jtagCtrl_tdo                    : out std_logic;
            jtagCtrl_tdo                       : in  std_logic;
            jtagCtrl_capture                   : out std_logic;
            jtagCtrl_enable                    : out std_logic;
            jtagCtrl_reset                     : out std_logic;
            jtagCtrl_shift                     : out std_logic;
            jtagCtrl_tdi                       : out std_logic;
            jtagCtrl_update                    : out std_logic;
            -- DDR controller configuration (the soft logic block runs it) and status
            cfg_done                           : in  std_logic;
            cfg_reset                          : out std_logic;
            cfg_sel                            : out std_logic;
            cfg_start                          : out std_logic;
            ddr_inst1_CTRL_BUSY                : in  std_logic;
            ddr_inst1_CTRL_CKE                 : in  std_logic_vector(1 downto 0);
            ddr_inst1_CTRL_CMD_Q_ALMOST_FULL   : in  std_logic;
            ddr_inst1_CTRL_DP_IDLE             : in  std_logic;
            ddr_inst1_CTRL_INT                 : in  std_logic;
            ddr_inst1_CTRL_MEM_RST_VALID       : in  std_logic;
            ddr_inst1_CTRL_PORT_BUSY           : in  std_logic_vector(1 downto 0);
            ddr_inst1_CTRL_REFRESH             : in  std_logic;
            -- the SoC's AXI master to the fabric
            axiA_awaddr                        : in  std_logic_vector(31 downto 0);
            axiA_awlen                         : in  std_logic_vector(7 downto 0);
            axiA_awsize                        : in  std_logic_vector(2 downto 0);
            axiA_awburst                       : in  std_logic_vector(1 downto 0);
            axiA_awlock                        : in  std_logic;
            axiA_awcache                       : in  std_logic_vector(3 downto 0);
            axiA_awprot                        : in  std_logic_vector(2 downto 0);
            axiA_awqos                         : in  std_logic_vector(3 downto 0);
            axiA_awregion                      : in  std_logic_vector(3 downto 0);
            axiA_awvalid                       : in  std_logic;
            axiA_awready                       : out std_logic;
            axiA_wdata                         : in  std_logic_vector(31 downto 0);
            axiA_wstrb                         : in  std_logic_vector(3 downto 0);
            axiA_wvalid                        : in  std_logic;
            axiA_wlast                         : in  std_logic;
            axiA_wready                        : out std_logic;
            axiA_bresp                         : out std_logic_vector(1 downto 0);
            axiA_bvalid                        : out std_logic;
            axiA_bready                        : in  std_logic;
            axiA_araddr                        : in  std_logic_vector(31 downto 0);
            axiA_arlen                         : in  std_logic_vector(7 downto 0);
            axiA_arsize                        : in  std_logic_vector(2 downto 0);
            axiA_arburst                       : in  std_logic_vector(1 downto 0);
            axiA_arlock                        : in  std_logic;
            axiA_arcache                       : in  std_logic_vector(3 downto 0);
            axiA_arprot                        : in  std_logic_vector(2 downto 0);
            axiA_arqos                         : in  std_logic_vector(3 downto 0);
            axiA_arregion                      : in  std_logic_vector(3 downto 0);
            axiA_arvalid                       : in  std_logic;
            axiA_arready                       : out std_logic;
            axiA_rdata                         : out std_logic_vector(31 downto 0);
            axiA_rresp                         : out std_logic_vector(1 downto 0);
            axiA_rlast                         : out std_logic;
            axiA_rvalid                        : out std_logic;
            axiA_rready                        : in  std_logic;
            axiAInterrupt                      : out std_logic;
            -- the fabric's AXI master into the SoC's memory port, 128 bit
            io_ddrMasters_0_aw_valid           : out std_logic;
            io_ddrMasters_0_aw_ready           : in  std_logic;
            io_ddrMasters_0_aw_payload_addr    : out std_logic_vector(31 downto 0);
            io_ddrMasters_0_aw_payload_id      : out std_logic_vector(3 downto 0);
            io_ddrMasters_0_aw_payload_region  : out std_logic_vector(3 downto 0);
            io_ddrMasters_0_aw_payload_len     : out std_logic_vector(7 downto 0);
            io_ddrMasters_0_aw_payload_size    : out std_logic_vector(2 downto 0);
            io_ddrMasters_0_aw_payload_burst   : out std_logic_vector(1 downto 0);
            io_ddrMasters_0_aw_payload_lock    : out std_logic;
            io_ddrMasters_0_aw_payload_cache   : out std_logic_vector(3 downto 0);
            io_ddrMasters_0_aw_payload_qos     : out std_logic_vector(3 downto 0);
            io_ddrMasters_0_aw_payload_prot    : out std_logic_vector(2 downto 0);
            io_ddrMasters_0_aw_payload_allStrb : out std_logic;
            io_ddrMasters_0_w_valid            : out std_logic;
            io_ddrMasters_0_w_ready            : in  std_logic;
            io_ddrMasters_0_w_payload_data     : out std_logic_vector(127 downto 0);
            io_ddrMasters_0_w_payload_strb     : out std_logic_vector(15 downto 0);
            io_ddrMasters_0_w_payload_last     : out std_logic;
            io_ddrMasters_0_b_valid            : in  std_logic;
            io_ddrMasters_0_b_ready            : out std_logic;
            io_ddrMasters_0_b_payload_id       : in  std_logic_vector(3 downto 0);
            io_ddrMasters_0_b_payload_resp     : in  std_logic_vector(1 downto 0);
            io_ddrMasters_0_ar_valid           : out std_logic;
            io_ddrMasters_0_ar_ready           : in  std_logic;
            io_ddrMasters_0_ar_payload_addr    : out std_logic_vector(31 downto 0);
            io_ddrMasters_0_ar_payload_id      : out std_logic_vector(3 downto 0);
            io_ddrMasters_0_ar_payload_region  : out std_logic_vector(3 downto 0);
            io_ddrMasters_0_ar_payload_len     : out std_logic_vector(7 downto 0);
            io_ddrMasters_0_ar_payload_size    : out std_logic_vector(2 downto 0);
            io_ddrMasters_0_ar_payload_burst   : out std_logic_vector(1 downto 0);
            io_ddrMasters_0_ar_payload_lock    : out std_logic;
            io_ddrMasters_0_ar_payload_cache   : out std_logic_vector(3 downto 0);
            io_ddrMasters_0_ar_payload_qos     : out std_logic_vector(3 downto 0);
            io_ddrMasters_0_ar_payload_prot    : out std_logic_vector(2 downto 0);
            io_ddrMasters_0_r_valid            : in  std_logic;
            io_ddrMasters_0_r_ready            : out std_logic;
            io_ddrMasters_0_r_payload_data     : in  std_logic_vector(127 downto 0);
            io_ddrMasters_0_r_payload_id       : in  std_logic_vector(3 downto 0);
            io_ddrMasters_0_r_payload_resp     : in  std_logic_vector(1 downto 0);
            io_ddrMasters_0_r_payload_last     : in  std_logic;
            -- interrupts into the SoC's PLIC (user interrupt A = PLIC 1 ... X = 24)
            userInterruptA                     : out std_logic;
            userInterruptB                     : out std_logic;
            userInterruptC                     : out std_logic;
            userInterruptD                     : out std_logic;
            userInterruptE                     : out std_logic;
            userInterruptF                     : out std_logic;
            userInterruptG                     : out std_logic;
            userInterruptH                     : out std_logic;
            userInterruptI                     : out std_logic;
            userInterruptJ                     : out std_logic;
            userInterruptK                     : out std_logic;
            userInterruptL                     : out std_logic;
            userInterruptM                     : out std_logic;
            userInterruptN                     : out std_logic;
            userInterruptO                     : out std_logic;
            userInterruptP                     : out std_logic;
            userInterruptQ                     : out std_logic;
            userInterruptR                     : out std_logic;
            userInterruptS                     : out std_logic;
            userInterruptT                     : out std_logic;
            userInterruptU                     : out std_logic;
            userInterruptV                     : out std_logic;
            userInterruptW                     : out std_logic;
            userInterruptX                     : out std_logic;
            -- console, configuration flash, LEDs, J3 translator enable
            system_uart_0_io_rxd               : in  std_logic;
            system_uart_0_io_txd               : out std_logic;
            system_spi_0_io_sclk_write         : out std_logic;
            system_spi_0_io_ss                 : out std_logic_vector(0 downto 0);
            system_spi_0_io_data_0_read        : in  std_logic;
            system_spi_0_io_data_0_write       : out std_logic;
            system_spi_0_io_data_0_writeEnable : out std_logic;
            system_spi_0_io_data_1_read        : in  std_logic;
            system_spi_0_io_data_1_write       : out std_logic;
            system_spi_0_io_data_1_writeEnable : out std_logic;
            system_spi_0_io_data_2_read        : in  std_logic;
            system_spi_0_io_data_2_write       : out std_logic;
            system_spi_0_io_data_2_writeEnable : out std_logic;
            system_spi_0_io_data_3_read        : in  std_logic;
            system_spi_0_io_data_3_write       : out std_logic;
            system_spi_0_io_data_3_writeEnable : out std_logic;
            led0_n                             : out std_logic;
            led1_n                             : out std_logic;
            -- Ethernet: RGMII, MDIO and reset of the RTL8211FDI
            rgmii_rxc                          : in  std_logic;
            rgmii_rxd_HI                       : in  std_logic_vector(3 downto 0);
            rgmii_rxd_LO                       : in  std_logic_vector(3 downto 0);
            rgmii_rx_ctl_HI                    : in  std_logic;
            rgmii_rx_ctl_LO                    : in  std_logic;
            rgmii_txd_HI                       : out std_logic_vector(3 downto 0);
            rgmii_txd_LO                       : out std_logic_vector(3 downto 0);
            rgmii_tx_ctl_HI                    : out std_logic;
            rgmii_tx_ctl_LO                    : out std_logic;
            rgmii_txc_HI                       : out std_logic;
            rgmii_txc_LO                       : out std_logic;
            phy_mdc                            : out std_logic;
            phy_mdi                            : in  std_logic;
            phy_mdo                            : out std_logic;
            phy_mdo_en                         : out std_logic;
            eth_rst_n                          : out std_logic;
            eth_int_n                          : in  std_logic;
            -- eMMC
            emmc_rstn                          : out std_logic;
            emmc_clk_HI                        : out std_logic;
            emmc_clk_LO                        : out std_logic;
            emmc_cmd_IN_HI                     : in  std_logic;
            emmc_cmd_IN_LO                     : in  std_logic;
            emmc_cmd_OUT_HI                    : out std_logic;
            emmc_cmd_OUT_LO                    : out std_logic;
            emmc_cmd_OE                        : out std_logic;
            emmc_dat_IN_HI                     : in  std_logic_vector(7 downto 0);
            emmc_dat_IN_LO                     : in  std_logic_vector(7 downto 0);
            emmc_dat_OUT_HI                    : out std_logic_vector(7 downto 0);
            emmc_dat_OUT_LO                    : out std_logic_vector(7 downto 0);
            emmc_dat_OE                        : out std_logic_vector(7 downto 0);
            -- to the PSU logic (the VHDL top level, tz100_soc_top.vhd): the SoC's APB slave 0 below 0x8000, the register
            -- bus, in io_peripheralClk's domain
            regs_PSEL                          : out std_logic;
            regs_PENABLE                       : out std_logic;
            regs_PWRITE                        : out std_logic;
            regs_PADDR                         : out std_logic_vector(15 downto 0);
            regs_PWDATA                        : out std_logic_vector(31 downto 0);
            regs_PRDATA                        : in  std_logic_vector(31 downto 0);
            regs_PREADY                        : in  std_logic;
            regs_PSLVERROR                     : in  std_logic;
            -- the scope's AXI master (its ring writer) into the memory port, in io_ddrMasters_0_clk's domain
            scope_awvalid                      : in  std_logic;
            scope_awaddr                       : in  std_logic_vector(31 downto 0);
            scope_awlen                        : in  std_logic_vector(7 downto 0);
            scope_awsize                       : in  std_logic_vector(2 downto 0);
            scope_awburst                      : in  std_logic_vector(1 downto 0);
            scope_wvalid                       : in  std_logic;
            scope_wdata                        : in  std_logic_vector(127 downto 0);
            scope_wstrb                        : in  std_logic_vector(15 downto 0);
            scope_wlast                        : in  std_logic;
            scope_bready                       : in  std_logic;
            scope_arvalid                      : in  std_logic;
            scope_araddr                       : in  std_logic_vector(31 downto 0);
            scope_arlen                        : in  std_logic_vector(7 downto 0);
            scope_arsize                       : in  std_logic_vector(2 downto 0);
            scope_arburst                      : in  std_logic_vector(1 downto 0);
            scope_rready                       : in  std_logic;
            scope_awready                      : out std_logic;
            scope_wready                       : out std_logic;
            scope_bvalid                       : out std_logic;
            scope_bresp                        : out std_logic_vector(1 downto 0);
            scope_arready                      : out std_logic;
            scope_rvalid                       : out std_logic;
            scope_rdata                        : out std_logic_vector(127 downto 0);
            scope_rresp                        : out std_logic_vector(1 downto 0);
            scope_rlast                        : out std_logic;
            -- the Ethernet frames to send, in io_tseClk's domain: from the DMA, to the MAC
            eth_tx_reset                       : out std_logic;
            eth_tx_status                      : in  std_logic_vector(127 downto 0);
            dma_tx_tvalid                      : out std_logic;
            dma_tx_tready                      : in  std_logic;
            dma_tx_tdata                       : out std_logic_vector(7 downto 0);
            dma_tx_tkeep                       : out std_logic_vector(0 downto 0);
            dma_tx_tdest                       : out std_logic_vector(3 downto 0);
            dma_tx_tlast                       : out std_logic;
            s_eth_tx_tvalid                    : in  std_logic;
            s_eth_tx_tready                    : out std_logic;
            s_eth_tx_tdata                     : in  std_logic_vector(7 downto 0);
            s_eth_tx_tkeep                     : in  std_logic_vector(0 downto 0);
            s_eth_tx_tdest                     : in  std_logic_vector(3 downto 0);
            s_eth_tx_tlast                     : in  std_logic;
            -- the logic's AXI master into the memory port, in io_ddrMasters_0_clk's domain
            logic_awvalid                      : in  std_logic;
            logic_awaddr                       : in  std_logic_vector(31 downto 0);
            logic_awlen                        : in  std_logic_vector(7 downto 0);
            logic_awsize                       : in  std_logic_vector(2 downto 0);
            logic_awburst                      : in  std_logic_vector(1 downto 0);
            logic_wvalid                       : in  std_logic;
            logic_wdata                        : in  std_logic_vector(127 downto 0);
            logic_wstrb                        : in  std_logic_vector(15 downto 0);
            logic_wlast                        : in  std_logic;
            logic_bready                       : in  std_logic;
            logic_arvalid                      : in  std_logic;
            logic_araddr                       : in  std_logic_vector(31 downto 0);
            logic_arlen                        : in  std_logic_vector(7 downto 0);
            logic_arsize                       : in  std_logic_vector(2 downto 0);
            logic_arburst                      : in  std_logic_vector(1 downto 0);
            logic_rready                       : in  std_logic;
            logic_awready                      : out std_logic;
            logic_wready                       : out std_logic;
            logic_bvalid                       : out std_logic;
            logic_bresp                        : out std_logic_vector(1 downto 0);
            logic_arready                      : out std_logic;
            logic_rvalid                       : out std_logic;
            logic_rdata                        : out std_logic_vector(127 downto 0);
            logic_rresp                        : out std_logic_vector(1 downto 0);
            logic_rlast                        : out std_logic;
            -- the measurement log's AXI master (psu_core's), in io_ddrMasters_0_clk's domain
            log_awvalid                        : in  std_logic;
            log_awaddr                         : in  std_logic_vector(31 downto 0);
            log_awlen                          : in  std_logic_vector(7 downto 0);
            log_awsize                         : in  std_logic_vector(2 downto 0);
            log_awburst                        : in  std_logic_vector(1 downto 0);
            log_wvalid                         : in  std_logic;
            log_wdata                          : in  std_logic_vector(127 downto 0);
            log_wstrb                          : in  std_logic_vector(15 downto 0);
            log_wlast                          : in  std_logic;
            log_bready                         : in  std_logic;
            log_arvalid                        : in  std_logic;
            log_araddr                         : in  std_logic_vector(31 downto 0);
            log_arlen                          : in  std_logic_vector(7 downto 0);
            log_arsize                         : in  std_logic_vector(2 downto 0);
            log_arburst                        : in  std_logic_vector(1 downto 0);
            log_rready                         : in  std_logic;
            log_awready                        : out std_logic;
            log_wready                         : out std_logic;
            log_bvalid                         : out std_logic;
            log_bresp                          : out std_logic_vector(1 downto 0);
            log_arready                        : out std_logic;
            log_rvalid                         : out std_logic;
            log_rdata                          : out std_logic_vector(127 downto 0);
            log_rresp                          : out std_logic_vector(1 downto 0);
            log_rlast                          : out std_logic
        );
    end component;

    -- the register bus, the platform's side (io_peripheralClk) and the PSU logic's (io_tseClk)
    signal regs_PSEL, regs_PENABLE, regs_PWRITE, regs_PREADY, regs_PSLVERROR : std_logic;
    signal regs_PADDR  : std_logic_vector(15 downto 0);
    signal regs_PWDATA, regs_PRDATA : std_logic_vector(31 downto 0);
    signal regs_in     : apb_in_record;    -- the platform's APB slave, in io_peripheralClk's domain
    signal regs_out    : apb_out_record;
    signal apb_in      : psu_apb_in_record;
    signal apb_out     : psu_apb_out_record;

    signal scope_axi_out : axi_master_out_record;   -- the scope's ring writer, in io_ddrMasters_0_clk's domain
    signal scope_axi_in  : axi_master_in_record;
    -- any reset of the SoC (its own request, the watchdog's) and the memory port's, in io_ddrMasters_0_clk's
    -- domain: the ring writers drop their rings with it (issues.md 12)
    signal soc_reset_request : std_logic;
    signal uart_txd          : std_logic;   -- the SoC's console: to its pin and to the LCD's console
    signal soc_reset_sync    : std_logic_vector(2 downto 0) := (others => '1');
    signal ring_reset        : std_logic := '1';
    attribute async_reg : boolean;
    attribute async_reg of soc_reset_sync : signal is true;
    signal log_axi_out   : axi_master_out_record;   -- the measurement log's ring writer, in io_ddrMasters_0_clk's domain
    signal log_axi_in    : axi_master_in_record;
    signal status       : std_logic_vector(15 downto 0);
    signal eth_reset_n  : std_logic;

    -- the Ethernet frames to send (eth_stream_pkg): from the platform's DMA, to its MAC
    signal dma_tx, mac_tx : eth_stream_record;
    signal dma_tx_tready, mac_tx_tready, eth_tx_reset : std_logic;
    signal eth_tx_status : std_logic_vector(127 downto 0);

    -- the PSU logic's memory accesses (axi_master_pkg): in its clock's domain, in the memory port's, and the AXI
    -- master's port
    signal memory_request, memory_request_ddr   : memory_request_record;
    signal memory_response, memory_response_ddr : memory_response_record;
    signal logic_axi_out : axi_master_out_record;
    signal logic_axi_in  : axi_master_in_record;

    signal pins_in  : psu_pins_in_record;
    signal pins_out : psu_pins_out_record;

    -- The card ADC's mux (SN74LV4051A, efinix_soc_board sheet 13) has the Ti60 card's signals on other inputs: the
    -- PSU logic's positions (ad_subsystem: 0 vdc_out, 1 vac_out, 2 vfilt_out, as the Ti60 design and its scaler)
    -- map to the mux inputs here. The power board's J11 (baseboard netlist): ISOADA3 = DC link (ISODC+ - ISOPGND),
    -- ISOADA2 = output contacts (AC_OUT_1 - AC_OUT_2), ISOADA1 = filter (INDUCTOR_OUTPUT - INU_FILTER_INPUT).
    --   position  0 vdc_out   -> X6 isoada3      4 -> X1 (rail monitor, not fitted: floats)
    --             1 vac_out   -> X4 isoada2      5 -> X2 (not fitted)
    --             2 vfilt_out -> X7 isoada1      6 -> X3 (not fitted)
    --             3           -> X0 GND          7 -> X5 (not fitted)
    type mux_input_array is array (0 to 7) of natural range 0 to 7;
    constant mux_input_of : mux_input_array := (0 => 6, 1 => 4, 2 => 7, 3 => 0, 4 => 1, 5 => 2, 6 => 3, 7 => 5);
    signal card_adc_mux : std_logic_vector(2 downto 0);

begin

    u_platform : tz100_soc_platform
        port map (
            io_systemClk                       => io_systemClk,
            io_memoryClk                       => io_memoryClk,
            io_sysFbClk                        => io_sysFbClk,
            io_memFbClk                        => io_memFbClk,
            io_peripheralClk                   => io_peripheralClk,
            io_ddrMasters_0_clk                => io_ddrMasters_0_clk,
            io_tseClk                          => io_tseClk,
            clk_200m                           => clk_200m,
            clk_200m_cal                       => clk_200m_cal,
            clk_200m_probe                     => clk_200m_probe,
            emmc_ds_IN_HI                      => emmc_ds_IN_HI,
            emmc_ds_IN_LO                      => emmc_ds_IN_LO,
            clk_200m_shift                     => clk_200m_shift,
            tse_emmc_fbClk                     => tse_emmc_fbClk,
            pll_system_locked                  => pll_system_locked,
            pll_peripheral_locked              => pll_peripheral_locked,
            pll_tse_locked                     => pll_tse_locked,
            emmc_pll_locked                    => emmc_pll_locked,
            soc_pll_sys_clk_ext_clk            => soc_pll_sys_clk_ext_clk,
            soc_pll_peri_clk_ext_clk           => soc_pll_peri_clk_ext_clk,
            tse_emmc_pll_ext_clk               => tse_emmc_pll_ext_clk,
            io_peripheralReset                 => io_peripheralReset,
            io_systemReset                     => io_systemReset,
            io_ddrMasters_0_reset              => io_ddrMasters_0_reset,
            io_asyncReset                      => soc_reset_request,
            pll_SHIFT                          => pll_SHIFT,
            pll_SHIFT_SEL                      => pll_SHIFT_SEL,
            pll_SHIFT_ENA                      => pll_SHIFT_ENA,
            jtagCtrl_tck                       => jtagCtrl_tck,
            ut_jtagCtrl_capture                => ut_jtagCtrl_capture,
            ut_jtagCtrl_reset                  => ut_jtagCtrl_reset,
            ut_jtagCtrl_enable                 => ut_jtagCtrl_enable,
            ut_jtagCtrl_shift                  => ut_jtagCtrl_shift,
            ut_jtagCtrl_tdi                    => ut_jtagCtrl_tdi,
            ut_jtagCtrl_update                 => ut_jtagCtrl_update,
            ut_jtagCtrl_tdo                    => ut_jtagCtrl_tdo,
            jtagCtrl_tdo                       => jtagCtrl_tdo,
            jtagCtrl_capture                   => jtagCtrl_capture,
            jtagCtrl_enable                    => jtagCtrl_enable,
            jtagCtrl_reset                     => jtagCtrl_reset,
            jtagCtrl_shift                     => jtagCtrl_shift,
            jtagCtrl_tdi                       => jtagCtrl_tdi,
            jtagCtrl_update                    => jtagCtrl_update,
            cfg_done                           => cfg_done,
            cfg_reset                          => cfg_reset,
            cfg_sel                            => cfg_sel,
            cfg_start                          => cfg_start,
            ddr_inst1_CTRL_BUSY                => ddr_inst1_CTRL_BUSY,
            ddr_inst1_CTRL_CKE                 => ddr_inst1_CTRL_CKE,
            ddr_inst1_CTRL_CMD_Q_ALMOST_FULL   => ddr_inst1_CTRL_CMD_Q_ALMOST_FULL,
            ddr_inst1_CTRL_DP_IDLE             => ddr_inst1_CTRL_DP_IDLE,
            ddr_inst1_CTRL_INT                 => ddr_inst1_CTRL_INT,
            ddr_inst1_CTRL_MEM_RST_VALID       => ddr_inst1_CTRL_MEM_RST_VALID,
            ddr_inst1_CTRL_PORT_BUSY           => ddr_inst1_CTRL_PORT_BUSY,
            ddr_inst1_CTRL_REFRESH             => ddr_inst1_CTRL_REFRESH,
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
            axiAInterrupt                      => axiAInterrupt,
            io_ddrMasters_0_aw_valid           => io_ddrMasters_0_aw_valid,
            io_ddrMasters_0_aw_ready           => io_ddrMasters_0_aw_ready,
            io_ddrMasters_0_aw_payload_addr    => io_ddrMasters_0_aw_payload_addr,
            io_ddrMasters_0_aw_payload_id      => io_ddrMasters_0_aw_payload_id,
            io_ddrMasters_0_aw_payload_region  => io_ddrMasters_0_aw_payload_region,
            io_ddrMasters_0_aw_payload_len     => io_ddrMasters_0_aw_payload_len,
            io_ddrMasters_0_aw_payload_size    => io_ddrMasters_0_aw_payload_size,
            io_ddrMasters_0_aw_payload_burst   => io_ddrMasters_0_aw_payload_burst,
            io_ddrMasters_0_aw_payload_lock    => io_ddrMasters_0_aw_payload_lock,
            io_ddrMasters_0_aw_payload_cache   => io_ddrMasters_0_aw_payload_cache,
            io_ddrMasters_0_aw_payload_qos     => io_ddrMasters_0_aw_payload_qos,
            io_ddrMasters_0_aw_payload_prot    => io_ddrMasters_0_aw_payload_prot,
            io_ddrMasters_0_aw_payload_allStrb => io_ddrMasters_0_aw_payload_allStrb,
            io_ddrMasters_0_w_valid            => io_ddrMasters_0_w_valid,
            io_ddrMasters_0_w_ready            => io_ddrMasters_0_w_ready,
            io_ddrMasters_0_w_payload_data     => io_ddrMasters_0_w_payload_data,
            io_ddrMasters_0_w_payload_strb     => io_ddrMasters_0_w_payload_strb,
            io_ddrMasters_0_w_payload_last     => io_ddrMasters_0_w_payload_last,
            io_ddrMasters_0_b_valid            => io_ddrMasters_0_b_valid,
            io_ddrMasters_0_b_ready            => io_ddrMasters_0_b_ready,
            io_ddrMasters_0_b_payload_id       => io_ddrMasters_0_b_payload_id,
            io_ddrMasters_0_b_payload_resp     => io_ddrMasters_0_b_payload_resp,
            io_ddrMasters_0_ar_valid           => io_ddrMasters_0_ar_valid,
            io_ddrMasters_0_ar_ready           => io_ddrMasters_0_ar_ready,
            io_ddrMasters_0_ar_payload_addr    => io_ddrMasters_0_ar_payload_addr,
            io_ddrMasters_0_ar_payload_id      => io_ddrMasters_0_ar_payload_id,
            io_ddrMasters_0_ar_payload_region  => io_ddrMasters_0_ar_payload_region,
            io_ddrMasters_0_ar_payload_len     => io_ddrMasters_0_ar_payload_len,
            io_ddrMasters_0_ar_payload_size    => io_ddrMasters_0_ar_payload_size,
            io_ddrMasters_0_ar_payload_burst   => io_ddrMasters_0_ar_payload_burst,
            io_ddrMasters_0_ar_payload_lock    => io_ddrMasters_0_ar_payload_lock,
            io_ddrMasters_0_ar_payload_cache   => io_ddrMasters_0_ar_payload_cache,
            io_ddrMasters_0_ar_payload_qos     => io_ddrMasters_0_ar_payload_qos,
            io_ddrMasters_0_ar_payload_prot    => io_ddrMasters_0_ar_payload_prot,
            io_ddrMasters_0_r_valid            => io_ddrMasters_0_r_valid,
            io_ddrMasters_0_r_ready            => io_ddrMasters_0_r_ready,
            io_ddrMasters_0_r_payload_data     => io_ddrMasters_0_r_payload_data,
            io_ddrMasters_0_r_payload_id       => io_ddrMasters_0_r_payload_id,
            io_ddrMasters_0_r_payload_resp     => io_ddrMasters_0_r_payload_resp,
            io_ddrMasters_0_r_payload_last     => io_ddrMasters_0_r_payload_last,
            userInterruptA                     => userInterruptA,
            userInterruptB              => userInterruptB,
            userInterruptC              => userInterruptC,
            userInterruptD              => userInterruptD,
            userInterruptE                     => userInterruptE,
            userInterruptF              => userInterruptF,
            userInterruptG              => userInterruptG,
            userInterruptH              => userInterruptH,
            userInterruptI                     => userInterruptI,
            userInterruptJ              => userInterruptJ,
            userInterruptK              => userInterruptK,
            userInterruptL              => userInterruptL,
            userInterruptM                     => userInterruptM,
            userInterruptN              => userInterruptN,
            userInterruptO              => userInterruptO,
            userInterruptP              => userInterruptP,
            userInterruptQ                     => userInterruptQ,
            userInterruptR              => userInterruptR,
            userInterruptS              => userInterruptS,
            userInterruptT              => userInterruptT,
            userInterruptU                     => userInterruptU,
            userInterruptV              => userInterruptV,
            userInterruptW              => userInterruptW,
            userInterruptX              => userInterruptX,
            system_uart_0_io_rxd               => system_uart_0_io_rxd,
            system_uart_0_io_txd               => uart_txd,
            system_spi_0_io_sclk_write         => system_spi_0_io_sclk_write,
            system_spi_0_io_ss                 => system_spi_0_io_ss,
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
            led0_n                             => led0_n,
            led1_n                             => led1_n,
            rgmii_rxc                          => rgmii_rxc,
            rgmii_rxd_HI                       => rgmii_rxd_HI,
            rgmii_rxd_LO                       => rgmii_rxd_LO,
            rgmii_rx_ctl_HI                    => rgmii_rx_ctl_HI,
            rgmii_rx_ctl_LO                    => rgmii_rx_ctl_LO,
            rgmii_txd_HI                       => rgmii_txd_HI,
            rgmii_txd_LO                       => rgmii_txd_LO,
            rgmii_tx_ctl_HI                    => rgmii_tx_ctl_HI,
            rgmii_tx_ctl_LO                    => rgmii_tx_ctl_LO,
            rgmii_txc_HI                       => rgmii_txc_HI,
            rgmii_txc_LO                       => rgmii_txc_LO,
            phy_mdc                            => phy_mdc,
            phy_mdi                            => phy_mdi,
            phy_mdo                            => phy_mdo,
            phy_mdo_en                         => phy_mdo_en,
            eth_rst_n                          => eth_reset_n,
            eth_int_n                          => eth_int_n,
            emmc_rstn                          => emmc_rstn,
            emmc_clk_HI                        => emmc_clk_HI,
            emmc_clk_LO                        => emmc_clk_LO,
            emmc_cmd_IN_HI                     => emmc_cmd_IN_HI,
            emmc_cmd_IN_LO                     => emmc_cmd_IN_LO,
            emmc_cmd_OUT_HI                    => emmc_cmd_OUT_HI,
            emmc_cmd_OUT_LO                    => emmc_cmd_OUT_LO,
            emmc_cmd_OE                        => emmc_cmd_OE,
            emmc_dat_IN_HI                     => emmc_dat_IN_HI,
            emmc_dat_IN_LO                     => emmc_dat_IN_LO,
            emmc_dat_OUT_HI                    => emmc_dat_OUT_HI,
            emmc_dat_OUT_LO                    => emmc_dat_OUT_LO,
            emmc_dat_OE                        => emmc_dat_OE,
            regs_PSEL      => regs_PSEL,
            regs_PENABLE   => regs_PENABLE,
            regs_PWRITE    => regs_PWRITE,
            regs_PADDR     => regs_PADDR,
            regs_PWDATA    => regs_PWDATA,
            regs_PRDATA    => regs_PRDATA,
            regs_PREADY    => regs_PREADY,
            regs_PSLVERROR => regs_PSLVERROR,
            scope_awvalid   => scope_axi_out.awvalid,
            scope_awaddr    => scope_axi_out.awaddr,
            scope_awlen     => scope_axi_out.awlen,
            scope_awsize    => scope_axi_out.awsize,
            scope_awburst   => scope_axi_out.awburst,
            scope_wvalid    => scope_axi_out.wvalid,
            scope_wdata     => scope_axi_out.wdata,
            scope_wstrb     => scope_axi_out.wstrb,
            scope_wlast     => scope_axi_out.wlast,
            scope_bready    => scope_axi_out.bready,
            scope_arvalid   => scope_axi_out.arvalid,
            scope_araddr    => scope_axi_out.araddr,
            scope_arlen     => scope_axi_out.arlen,
            scope_arsize    => scope_axi_out.arsize,
            scope_arburst   => scope_axi_out.arburst,
            scope_rready    => scope_axi_out.rready,
            scope_awready   => scope_axi_in.awready,
            scope_wready    => scope_axi_in.wready,
            scope_bvalid    => scope_axi_in.bvalid,
            scope_bresp     => scope_axi_in.bresp,
            scope_arready   => scope_axi_in.arready,
            scope_rvalid    => scope_axi_in.rvalid,
            scope_rdata     => scope_axi_in.rdata,
            scope_rresp     => scope_axi_in.rresp,
            scope_rlast     => scope_axi_in.rlast,
            eth_tx_reset    => eth_tx_reset,
            eth_tx_status   => eth_tx_status,
            dma_tx_tvalid   => dma_tx.tvalid,
            dma_tx_tready   => dma_tx_tready,
            dma_tx_tdata    => dma_tx.tdata,
            dma_tx_tkeep    => dma_tx.tkeep,
            dma_tx_tdest    => dma_tx.tdest,
            dma_tx_tlast    => dma_tx.tlast,
            s_eth_tx_tvalid   => mac_tx.tvalid,
            s_eth_tx_tready   => mac_tx_tready,
            s_eth_tx_tdata    => mac_tx.tdata,
            s_eth_tx_tkeep    => mac_tx.tkeep,
            s_eth_tx_tdest    => mac_tx.tdest,
            s_eth_tx_tlast    => mac_tx.tlast,
            logic_awvalid   => logic_axi_out.awvalid,
            logic_awaddr    => logic_axi_out.awaddr,
            logic_awlen     => logic_axi_out.awlen,
            logic_awsize    => logic_axi_out.awsize,
            logic_awburst   => logic_axi_out.awburst,
            logic_wvalid    => logic_axi_out.wvalid,
            logic_wdata     => logic_axi_out.wdata,
            logic_wstrb     => logic_axi_out.wstrb,
            logic_wlast     => logic_axi_out.wlast,
            logic_bready    => logic_axi_out.bready,
            logic_arvalid   => logic_axi_out.arvalid,
            logic_araddr    => logic_axi_out.araddr,
            logic_arlen     => logic_axi_out.arlen,
            logic_arsize    => logic_axi_out.arsize,
            logic_arburst   => logic_axi_out.arburst,
            logic_rready    => logic_axi_out.rready,
            logic_awready   => logic_axi_in.awready,
            logic_wready    => logic_axi_in.wready,
            logic_bvalid    => logic_axi_in.bvalid,
            logic_bresp     => logic_axi_in.bresp,
            logic_arready   => logic_axi_in.arready,
            logic_rvalid    => logic_axi_in.rvalid,
            logic_rdata     => logic_axi_in.rdata,
            logic_rresp     => logic_axi_in.rresp,
            logic_rlast     => logic_axi_in.rlast,
            log_awvalid     => log_axi_out.awvalid,
            log_awaddr      => log_axi_out.awaddr,
            log_awlen       => log_axi_out.awlen,
            log_awsize      => log_axi_out.awsize,
            log_awburst     => log_axi_out.awburst,
            log_wvalid      => log_axi_out.wvalid,
            log_wdata       => log_axi_out.wdata,
            log_wstrb       => log_axi_out.wstrb,
            log_wlast       => log_axi_out.wlast,
            log_bready      => log_axi_out.bready,
            log_arvalid     => log_axi_out.arvalid,
            log_araddr      => log_axi_out.araddr,
            log_arlen       => log_axi_out.arlen,
            log_arsize      => log_axi_out.arsize,
            log_arburst     => log_axi_out.arburst,
            log_rready      => log_axi_out.rready,
            log_awready     => log_axi_in.awready,
            log_wready      => log_axi_in.wready,
            log_bvalid      => log_axi_in.bvalid,
            log_bresp       => log_axi_in.bresp,
            log_arready     => log_axi_in.arready,
            log_rvalid      => log_axi_in.rvalid,
            log_rdata       => log_axi_in.rdata,
            log_rresp       => log_axi_in.rresp,
            log_rlast       => log_axi_in.rlast
        );

    -- the PSU logic's access to the SoC's memory: its requests across to the memory port's clock, and the AXI
    -- master, which lets them into the memory reserved for the FPGA only (the device tree's linux,cma, where
    -- psud's capture ring is)
    u_memory_access_cdc : entity work.memory_access_cdc
        port map (
            user_clock       => io_tseClk
            ,user_request    => memory_request
            ,user_response   => memory_response
            ,memory_clock    => io_ddrMasters_0_clk
            ,memory_request  => memory_request_ddr
            ,memory_response => memory_response_ddr
        );

    u_axi_master : entity work.axi_master
        generic map (g_first_address => x"1f000000", g_last_address => x"3fffffff")
        port map (
            clock            => io_ddrMasters_0_clk
            ,reset           => io_ddrMasters_0_reset
            ,memory_request  => memory_request_ddr
            ,memory_response => memory_response_ddr
            ,axi_out         => logic_axi_out
            ,axi_in          => logic_axi_in
        );

    -- the Ethernet transmit path between the platform's DMA and its MAC
    -- no pause after a frame: the MAC takes the next one when it is done with the last (tseCore's FIFO needed it)
    u_eth_tx_path : entity work.eth_tx_path
        generic map (g_gap_clocks => 0)
        port map (
            clock       => io_tseClk
            ,reset      => eth_tx_reset
            ,dma        => dma_tx
            ,dma_tready => dma_tx_tready
            ,mac        => mac_tx
            ,mac_tready => mac_tx_tready
            ,status     => eth_tx_status
        );
    eth_rst_n <= eth_reset_n;

    -- the register bus across to the PSU logic's clock
    regs_in <= (psel => regs_PSEL, penable => regs_PENABLE, pwrite => regs_PWRITE, paddr => regs_PADDR,
                pwdata => regs_PWDATA);
    regs_PRDATA    <= regs_out.prdata;
    regs_PREADY    <= regs_out.pready;
    regs_PSLVERROR <= regs_out.pslverror;

    u_apb_cdc : entity work.apb_cdc
        port map (
            s_clock  => io_peripheralClk
            ,s_reset => io_peripheralReset
            ,s_in    => regs_in
            ,s_out   => regs_out
            ,m_clock => io_tseClk
            ,m_out   => apb_in
            ,m_in    => apb_out
        );

    status <= x"000" & pll_tse_locked & emmc_pll_locked & eth_reset_n & '0';

    u_psu_core : entity work.psu_core
        -- the scope's ring only in the memory the device tree sets aside (linux,cma)
        generic map (g_ring_first_address => x"1f000000", g_ring_last_address => x"3fffffff")
        port map (
            clock             => io_tseClk
            ,clock_200        => psu_clk_200
            ,apb_in           => apb_in
            ,apb_out          => apb_out
            ,pins_in          => pins_in
            ,pins_out         => pins_out
            ,axi_clock        => io_ddrMasters_0_clk
            ,axi_reset        => ring_reset
            ,scope_axi_out    => scope_axi_out
            ,scope_axi_in     => scope_axi_in
            ,log_axi_out      => log_axi_out
            ,log_axi_in       => log_axi_in
            ,status_in        => status
            ,memory_request   => memory_request
            ,memory_response  => memory_response
        );

    ---------------------------------------------------------------------------------------- the PSU logic's pins
    -- the secondary side's ADC (the card's own) and its mux, the primary side's on the power board
    adc_sclk    <= pins_out.adc.sec.sclk;
    adc_cs_n    <= pins_out.adc.sec.cs_n;
    card_adc_mux <= std_logic_vector(to_unsigned(mux_input_of(to_integer(unsigned(pins_out.adc.sec.mux))), 3));
    adbsel2     <= card_adc_mux(2);
    adbsel1     <= card_adc_mux(1);
    adbsel0     <= card_adc_mux(0);
    clk1_iso    <= pins_out.adc.pri.sclk;
    cs1_iso     <= pins_out.adc.pri.cs_n;
    adasel2_iso <= pins_out.adc.pri.mux(2);
    adasel1_iso <= pins_out.adc.pri.mux(1);
    adasel0_iso <= pins_out.adc.pri.mux(0);
    -- the current modulators: one clock to all three; their data 0 the input bridge's, 1 the output's, 2 the DHB's
    adclk_iso   <= pins_out.adc.sdm_clock;
    inu_adclk   <= pins_out.adc.sdm_clock;
    adclk_dab   <= pins_out.adc.sdm_clock;
    pins_in.adc <= (sec_sdo => adc_sdo, pri_sdo => sdata1_iso, sdm_data => (mdata_iso, mdata_inu, mdata_dab));

    -- the gates: the DHB's legs, the output bridge's (Q5..Q8), the input bridge's (G1..G4)
    dab_pwm_pri_hi_iso <= pins_out.dhb_primary.high;
    dab_pwm_pri_lo_iso <= pins_out.dhb_primary.low;
    dab_pwm_hi_sec     <= pins_out.dhb_secondary.high;
    dab_pwm_lo_sec     <= pins_out.dhb_secondary.low;
    pwm_q5     <= pins_out.output_leg1.high;
    pwm_q6     <= pins_out.output_leg1.low;
    pwm_q7         <= '0';                           -- J3 pin 37: not Q7's on this baseboard
    pwm_q7_flywire <= pins_out.output_leg2.high;     -- Q7 through the flywire
    pwm_q8     <= pins_out.output_leg2.low;
    pwm_g1_iso <= pins_out.input_leg1.high;
    pwm_g2_iso <= pins_out.input_leg1.low;
    pwm_g3_iso <= pins_out.input_leg2.high;
    pwm_g4_iso <= pins_out.input_leg2.low;
    gpio_bypass_rly_iso      <= pins_out.unused_relay;
    gpio_bypass_rly_isolated <= pins_out.precharge_bypass_relay;
    -- the gate driver supplies 1 to 6
    pwm_trans1_iso <= pins_out.gate_power_pwm(1);
    pwm_trans2_iso <= pins_out.gate_power_pwm(2);
    pwm_trans3_iso <= pins_out.gate_power_pwm(3);
    pwm_trans4     <= pins_out.gate_power_pwm(4);
    pwm_trans5     <= pins_out.gate_power_pwm(5);
    pwm_trans6     <= pins_out.gate_power_pwm(6);

    -- the face panel
    lcd_cs_n    <= pins_out.lcd.cs;
    lcd_reset_n <= pins_out.lcd.reset;
    lcd_dc      <= pins_out.lcd.dc;
    lcd_sck     <= pins_out.lcd.sck;
    lcd_mosi    <= pins_out.lcd.mosi;
    lcd_led     <= pins_out.lcd.led;
    t_cs_n      <= pins_out.touch_cs;
    t_clk       <= pins_out.touch_clk;
    t_din       <= pins_out.touch_din;
    pins_in.touch_dout <= t_irq;   -- the touch data on the header's T_IRQ pin (gen_peri.py)

    -- the SoC's reset requests and its system reset across to the memory port's clock, with that port's reset
    io_asyncReset <= soc_reset_request;
    process(io_ddrMasters_0_clk)
    begin
        if rising_edge(io_ddrMasters_0_clk) then
            soc_reset_sync <= soc_reset_sync(1 downto 0) & (soc_reset_request or io_systemReset);
            ring_reset     <= io_ddrMasters_0_reset or soc_reset_sync(2);
        end if;
    end process;

    -- the J3 translators on once the PSU logic has driven its outputs for 10 ms (off while unconfigured: pull-up)
    j3_oe_n <= not pins_out.outputs_enable;

    -- internal reconfiguration (remote_update, in psu_core); its clock is the oscillator's, enabled here
    osc_ena    <= '1';
    cfg_CBSEL  <= pins_out.cfg.cbsel;
    cfg_ENA    <= pins_out.cfg.ena;
    cfg_CONFIG <= pins_out.cfg.config;
    pins_in.cfg.error <= cfg_ERROR;
    -- the SoC's console to its pin and to the LCD (lcd_display's console while it starts)
    system_uart_0_io_txd <= uart_txd;
    pins_in.console_rx   <= uart_txd;
    pins_in.soc_reset    <= soc_reset_request or io_systemReset;

end architecture rtl;
