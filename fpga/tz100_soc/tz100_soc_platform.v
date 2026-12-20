// The Tz100 card's SoC platform: the hard quad-core RISC-V for Linux and what it needs in the fabric. The card's
// top level is tz100_soc_top.vhd, which instantiates this and the power supply's logic (fpga/psu/psu_core.vhd);
// this file is the part made of Efinix's modules, which are Verilog.
//
// Made from Efinix's unified hardware design for the Ti375C529 kit (fpga/efinix_ess/source/top_soc.v), which
// br2-efinix's Linux targets, keeping its bus layout so its device tree and drivers fit unchanged:
//   SoC AXI master (0xe8000000 + ...) -> gAXIS_1to8_switch
//     slot 0  0x0000000  soft logic block (hard_soc): UART0 0xe8010000, SPI0 0xe8030000, GPIO0 0xe8040000,
//                        watchdog 0xe8050000, APB slave 0 0xe8100000 (64 kB, the PSU's registers),
//                        APB slave 2 0xe8300000 (the Ethernet DMA)
//     slot 2  0x1100000  Ethernet MAC (tseCore: efx_tsemac and its checksum offloads)
//     slot 4  0x1300000  eMMC host controller
//     slot 5  0x1400000  eMMC control (system_reg: device and controller resets)
//     slots 1, 3, 6, 7   (the unified design's SD host, accelerator, SDIO): not here, never accessed
//   APB slave 0 (0xe8100000, 64 kB): 0x0000..0x7fff the PSU logic's register bus (out to the top level, which
//               takes it into the PSU logic's 125 MHz domain), 0x8000.. nothing (the scope's DMA was there), the daemon's UIO "psu" maps
//   Ethernet DMA (gDMA), eMMC host ADMA, the scope's ring writer, the logic's AXI master and the measurement log's
//   ring writer -> axi_interconnect_v1_1
//   -> the SoC's DDR master port
//   interrupts: A UART0, B SPI0, C/D GPIO0, E watchdog (hard_soc), Q/R Ethernet DMA (PLIC 17, 18),
//               U eMMC (PLIC 21), as the unified design
//
// Card specifics (PLAN.md): RGMII receive clocked straight from the PHY's RX_CLK pin (no receive PLL, every
// link speed), the PHY adding the transmit delay (rgmii-txid); Ethernet clock from PLL_BL2, eMMC clocks from PLL_BR1; LEDs; J3
// translators held off.
// The ports are the Interface Designer project's (gen_peri.py, gen_ips.py, fix_peri.py) but the PSU logic's pins,
// and the register bus and the scope's records to and from the top level.

module tz100_soc_platform (
    // clocks and resets: PLL_BL0 (system, memory, DDR), PLL_BL1 (peripheral, DDR master), PLL_BL2 (Ethernet),
    // PLL_BR1 (eMMC, from the peripheral clock)
    input           io_systemClk,
    input           io_memoryClk,
    input           io_sysFbClk,
    input           io_memFbClk,
    input           io_peripheralClk,
    input           io_ddrMasters_0_clk,
    input           io_tseClk,
    input           clk_200m,
    input           clk_200m_shift,
    input           clk_200m_cal,
    input           clk_200m_probe,       // the eMMC's data strobe's input registers' clock (our host)
    input           emmc_ds_IN_HI,        // the eMMC's data strobe: input registers as the lines'
    input           emmc_ds_IN_LO,
    input           tse_emmc_fbClk,
    input           pll_system_locked,
    input           pll_peripheral_locked,
    input           pll_tse_locked,
    input           emmc_pll_locked,
    input           soc_pll_sys_clk_ext_clk,
    input           soc_pll_peri_clk_ext_clk,
    input           tse_emmc_pll_ext_clk,
    input           io_peripheralReset,
    input           io_systemReset,
    input           io_ddrMasters_0_reset,
    output          io_asyncReset,
    output [2:0]    pll_SHIFT,
    output [4:0]    pll_SHIFT_SEL,
    output          pll_SHIFT_ENA,
    // the FPGA JTAG TAP (USER1) to the SoC's debug module
    input           jtagCtrl_tck,
    input           ut_jtagCtrl_capture,
    input           ut_jtagCtrl_reset,
    input           ut_jtagCtrl_enable,
    input           ut_jtagCtrl_shift,
    input           ut_jtagCtrl_tdi,
    input           ut_jtagCtrl_update,
    output          ut_jtagCtrl_tdo,
    input           jtagCtrl_tdo,
    output          jtagCtrl_capture,
    output          jtagCtrl_enable,
    output          jtagCtrl_reset,
    output          jtagCtrl_shift,
    output          jtagCtrl_tdi,
    output          jtagCtrl_update,
    // DDR controller configuration (the soft logic block runs it) and status
    input           cfg_done,
    output          cfg_reset,
    output          cfg_sel,
    output          cfg_start,
    input           ddr_inst1_CTRL_BUSY,
    input  [1:0]    ddr_inst1_CTRL_CKE,
    input           ddr_inst1_CTRL_CMD_Q_ALMOST_FULL,
    input           ddr_inst1_CTRL_DP_IDLE,
    input           ddr_inst1_CTRL_INT,
    input           ddr_inst1_CTRL_MEM_RST_VALID,
    input  [1:0]    ddr_inst1_CTRL_PORT_BUSY,
    input           ddr_inst1_CTRL_REFRESH,
    // the SoC's AXI master to the fabric
    input  [31:0]   axiA_awaddr,
    input  [7:0]    axiA_awlen,
    input  [2:0]    axiA_awsize,
    input  [1:0]    axiA_awburst,
    input           axiA_awlock,
    input  [3:0]    axiA_awcache,
    input  [2:0]    axiA_awprot,
    input  [3:0]    axiA_awqos,
    input  [3:0]    axiA_awregion,
    input           axiA_awvalid,
    output          axiA_awready,
    input  [31:0]   axiA_wdata,
    input  [3:0]    axiA_wstrb,
    input           axiA_wvalid,
    input           axiA_wlast,
    output          axiA_wready,
    output [1:0]    axiA_bresp,
    output          axiA_bvalid,
    input           axiA_bready,
    input  [31:0]   axiA_araddr,
    input  [7:0]    axiA_arlen,
    input  [2:0]    axiA_arsize,
    input  [1:0]    axiA_arburst,
    input           axiA_arlock,
    input  [3:0]    axiA_arcache,
    input  [2:0]    axiA_arprot,
    input  [3:0]    axiA_arqos,
    input  [3:0]    axiA_arregion,
    input           axiA_arvalid,
    output          axiA_arready,
    output [31:0]   axiA_rdata,
    output [1:0]    axiA_rresp,
    output          axiA_rlast,
    output          axiA_rvalid,
    input           axiA_rready,
    output          axiAInterrupt,
    // the fabric's AXI master into the SoC's memory port, 128 bit
    output          io_ddrMasters_0_aw_valid,
    input           io_ddrMasters_0_aw_ready,
    output [31:0]   io_ddrMasters_0_aw_payload_addr,
    output [3:0]    io_ddrMasters_0_aw_payload_id,
    output [3:0]    io_ddrMasters_0_aw_payload_region,
    output [7:0]    io_ddrMasters_0_aw_payload_len,
    output [2:0]    io_ddrMasters_0_aw_payload_size,
    output [1:0]    io_ddrMasters_0_aw_payload_burst,
    output          io_ddrMasters_0_aw_payload_lock,
    output [3:0]    io_ddrMasters_0_aw_payload_cache,
    output [3:0]    io_ddrMasters_0_aw_payload_qos,
    output [2:0]    io_ddrMasters_0_aw_payload_prot,
    output          io_ddrMasters_0_aw_payload_allStrb,
    output          io_ddrMasters_0_w_valid,
    input           io_ddrMasters_0_w_ready,
    output [127:0]  io_ddrMasters_0_w_payload_data,
    output [15:0]   io_ddrMasters_0_w_payload_strb,
    output          io_ddrMasters_0_w_payload_last,
    input           io_ddrMasters_0_b_valid,
    output          io_ddrMasters_0_b_ready,
    input  [3:0]    io_ddrMasters_0_b_payload_id,
    input  [1:0]    io_ddrMasters_0_b_payload_resp,
    output          io_ddrMasters_0_ar_valid,
    input           io_ddrMasters_0_ar_ready,
    output [31:0]   io_ddrMasters_0_ar_payload_addr,
    output [3:0]    io_ddrMasters_0_ar_payload_id,
    output [3:0]    io_ddrMasters_0_ar_payload_region,
    output [7:0]    io_ddrMasters_0_ar_payload_len,
    output [2:0]    io_ddrMasters_0_ar_payload_size,
    output [1:0]    io_ddrMasters_0_ar_payload_burst,
    output          io_ddrMasters_0_ar_payload_lock,
    output [3:0]    io_ddrMasters_0_ar_payload_cache,
    output [3:0]    io_ddrMasters_0_ar_payload_qos,
    output [2:0]    io_ddrMasters_0_ar_payload_prot,
    input           io_ddrMasters_0_r_valid,
    output          io_ddrMasters_0_r_ready,
    input  [127:0]  io_ddrMasters_0_r_payload_data,
    input  [3:0]    io_ddrMasters_0_r_payload_id,
    input  [1:0]    io_ddrMasters_0_r_payload_resp,
    input           io_ddrMasters_0_r_payload_last,
    // interrupts into the SoC's PLIC (user interrupt A = PLIC 1 ... X = 24)
    output          userInterruptA,
    output          userInterruptB,
    output          userInterruptC,
    output          userInterruptD,
    output          userInterruptE,
    output          userInterruptF,
    output          userInterruptG,
    output          userInterruptH,
    output          userInterruptI,
    output          userInterruptJ,
    output          userInterruptK,
    output          userInterruptL,
    output          userInterruptM,
    output          userInterruptN,
    output          userInterruptO,
    output          userInterruptP,
    output          userInterruptQ,
    output          userInterruptR,
    output          userInterruptS,
    output          userInterruptT,
    output          userInterruptU,
    output          userInterruptV,
    output          userInterruptW,
    output          userInterruptX,
    // console, configuration flash, LEDs, J3 translator enable
    input           system_uart_0_io_rxd,
    output          system_uart_0_io_txd,
    output          system_spi_0_io_sclk_write,
    output [0:0]    system_spi_0_io_ss,
    input           system_spi_0_io_data_0_read,
    output          system_spi_0_io_data_0_write,
    output          system_spi_0_io_data_0_writeEnable,
    input           system_spi_0_io_data_1_read,
    output          system_spi_0_io_data_1_write,
    output          system_spi_0_io_data_1_writeEnable,
    input           system_spi_0_io_data_2_read,
    output          system_spi_0_io_data_2_write,
    output          system_spi_0_io_data_2_writeEnable,
    input           system_spi_0_io_data_3_read,
    output          system_spi_0_io_data_3_write,
    output          system_spi_0_io_data_3_writeEnable,
    output          led0_n,
    output          led1_n,
    // Ethernet: RGMII, MDIO and reset of the RTL8211FDI
    input           rgmii_rxc,
    input  [3:0]    rgmii_rxd_HI,
    input  [3:0]    rgmii_rxd_LO,
    input           rgmii_rx_ctl_HI,
    input           rgmii_rx_ctl_LO,
    output [3:0]    rgmii_txd_HI,
    output [3:0]    rgmii_txd_LO,
    output          rgmii_tx_ctl_HI,
    output          rgmii_tx_ctl_LO,
    output          rgmii_txc_HI,
    output          rgmii_txc_LO,
    output          phy_mdc,
    input           phy_mdi,
    output          phy_mdo,
    output          phy_mdo_en,
    output          eth_rst_n,
    input           eth_int_n,
    // eMMC
    output          emmc_rstn,
    output          emmc_clk_HI,
    output          emmc_clk_LO,
    input           emmc_cmd_IN_HI,
    input           emmc_cmd_IN_LO,
    output          emmc_cmd_OUT_HI,
    output          emmc_cmd_OUT_LO,
    output          emmc_cmd_OE,
    input  [7:0]    emmc_dat_IN_HI,
    input  [7:0]    emmc_dat_IN_LO,
    output [7:0]    emmc_dat_OUT_HI,
    output [7:0]    emmc_dat_OUT_LO,
    output [7:0]    emmc_dat_OE,
    // to the PSU logic (the VHDL top level, tz100_soc_top.vhd): the SoC's APB slave 0 below 0x8000, the register
    // bus, in io_peripheralClk's domain
    output          regs_PSEL,
    output          regs_PENABLE,
    output          regs_PWRITE,
    output [15:0]   regs_PADDR,
    output [31:0]   regs_PWDATA,
    input  [31:0]   regs_PRDATA,
    input           regs_PREADY,
    input           regs_PSLVERROR,
    // the scope's AXI master (its ring writer) into the memory port, through the interconnect, in
    // io_ddrMasters_0_clk's domain
    input           scope_awvalid,
    input  [31:0]   scope_awaddr,
    input  [7:0]    scope_awlen,
    input  [2:0]    scope_awsize,
    input  [1:0]    scope_awburst,
    input           scope_wvalid,
    input  [127:0]  scope_wdata,
    input  [15:0]   scope_wstrb,
    input           scope_wlast,
    input           scope_bready,
    input           scope_arvalid,
    input  [31:0]   scope_araddr,
    input  [7:0]    scope_arlen,
    input  [2:0]    scope_arsize,
    input  [1:0]    scope_arburst,
    input           scope_rready,
    output          scope_awready,
    output          scope_wready,
    output          scope_bvalid,
    output [1:0]    scope_bresp,
    output          scope_arready,
    output          scope_rvalid,
    output [127:0]  scope_rdata,
    output [1:0]    scope_rresp,
    output          scope_rlast,
    // the Ethernet frames to send, in io_tseClk's domain: from the DMA out to the transmit path, from it to the MAC
    output          eth_tx_reset,
    output          dma_tx_tvalid,
    input           dma_tx_tready,
    output [7:0]    dma_tx_tdata,
    output [0:0]    dma_tx_tkeep,
    output [3:0]    dma_tx_tdest,
    output          dma_tx_tlast,
    input           s_eth_tx_tvalid,
    output          s_eth_tx_tready,
    input  [7:0]    s_eth_tx_tdata,
    input  [0:0]    s_eth_tx_tkeep,
    input  [3:0]    s_eth_tx_tdest,
    input           s_eth_tx_tlast,
    // the top level's AXI master into the memory port (through the interconnect, in io_ddrMasters_0_clk's
    // domain): single beats of 128 bits
    input           logic_awvalid,
    input  [31:0]   logic_awaddr,
    input  [7:0]    logic_awlen,
    input  [2:0]    logic_awsize,
    input  [1:0]    logic_awburst,
    input           logic_wvalid,
    input  [127:0]  logic_wdata,
    input  [15:0]   logic_wstrb,
    input           logic_wlast,
    input           logic_bready,
    input           logic_arvalid,
    input  [31:0]   logic_araddr,
    input  [7:0]    logic_arlen,
    input  [2:0]    logic_arsize,
    input  [1:0]    logic_arburst,
    input           logic_rready,
    output          logic_awready,
    output          logic_wready,
    output          logic_bvalid,
    output [1:0]    logic_bresp,
    output          logic_arready,
    output          logic_rvalid,
    output [127:0]  logic_rdata,
    output [1:0]    logic_rresp,
    output          logic_rlast,
    // the measurement log's AXI master (psu_core's measurement_logger, its ring writer) into the memory port,
    // through the interconnect, in io_ddrMasters_0_clk's domain
    input           log_awvalid,
    input  [31:0]   log_awaddr,
    input  [7:0]    log_awlen,
    input  [2:0]    log_awsize,
    input  [1:0]    log_awburst,
    input           log_wvalid,
    input  [127:0]  log_wdata,
    input  [15:0]   log_wstrb,
    input           log_wlast,
    input           log_bready,
    input           log_arvalid,
    input  [31:0]   log_araddr,
    input  [7:0]    log_arlen,
    input  [2:0]    log_arsize,
    input  [1:0]    log_arburst,
    input           log_rready,
    output          log_awready,
    output          log_wready,
    output          log_bvalid,
    output [1:0]    log_bresp,
    output          log_arready,
    output          log_rvalid,
    output [127:0]  log_rdata,
    output [1:0]    log_rresp,
    output          log_rlast
);

localparam FAMILY = "TITANIUM";   // Topaz has Titanium's fabric (the FIFO and RAM primitives)

// SoC AXI switch slots (gAXIS_1to8_switch, Efinix's address table)
localparam AXIS_DEV  = 8;
localparam SLB       = 0;
localparam TSE       = 2;
localparam S_EMMC_HC = 4;
localparam S_REG_SYS = 5;
localparam S_EMMC_OWN = 6;  // the eMMC host of our own (fpga/source/emmc_host), 0xe9500000
// DDR master interconnect ports
localparam AXIM_DEV  = 5;
localparam MTSE      = 0;
localparam M_EMMC_HC = 1;
localparam M_SCOPE   = 2;
localparam M_LOGIC   = 3;   // the top level's AXI master (fpga/source/axi_master)
localparam M_LOG     = 4;   // the measurement log's ring writer (fpga/source/measurements/measurement_logger)
localparam ADMA_DATA_WIDTH = 128;

// ---------------------------------------------------------------------------------------------- resets
wire io_asyncReset_soc;
wire watchdog_reset;
assign io_asyncReset = io_asyncReset_soc | watchdog_reset;

// ---------------------------------------------------------------------------------------------- SoC AXI switch
wire [(AXIS_DEV*32)-1:0]  gAXIS_m_awaddr;
wire [(AXIS_DEV*8)-1:0]   gAXIS_m_awlen;
wire [(AXIS_DEV*3)-1:0]   gAXIS_m_awsize;
wire [(AXIS_DEV*2)-1:0]   gAXIS_m_awburst;
wire [(AXIS_DEV*2)-1:0]   gAXIS_m_awlock;
wire [(AXIS_DEV*4)-1:0]   gAXIS_m_awcache;
wire [(AXIS_DEV*3)-1:0]   gAXIS_m_awprot;
wire [(AXIS_DEV*4)-1:0]   gAXIS_m_awqos;
wire [(AXIS_DEV*4)-1:0]   gAXIS_m_awregion;
wire [AXIS_DEV-1:0]       gAXIS_m_awvalid;
wire [AXIS_DEV-1:0]       gAXIS_m_awready;
wire [(AXIS_DEV*32)-1:0]  gAXIS_m_wdata;
wire [(AXIS_DEV*4)-1:0]   gAXIS_m_wstrb;
wire [AXIS_DEV-1:0]       gAXIS_m_wvalid;
wire [AXIS_DEV-1:0]       gAXIS_m_wlast;
wire [AXIS_DEV-1:0]       gAXIS_m_wready;
wire [(AXIS_DEV*2)-1:0]   gAXIS_m_bresp;
wire [AXIS_DEV-1:0]       gAXIS_m_bvalid;
wire [AXIS_DEV-1:0]       gAXIS_m_bready;
wire [(AXIS_DEV*32)-1:0]  gAXIS_m_araddr;
wire [(AXIS_DEV*8)-1:0]   gAXIS_m_arlen;
wire [(AXIS_DEV*3)-1:0]   gAXIS_m_arsize;
wire [(AXIS_DEV*2)-1:0]   gAXIS_m_arburst;
wire [(AXIS_DEV*2)-1:0]   gAXIS_m_arlock;
wire [(AXIS_DEV*4)-1:0]   gAXIS_m_arcache;
wire [(AXIS_DEV*3)-1:0]   gAXIS_m_arprot;
wire [(AXIS_DEV*4)-1:0]   gAXIS_m_arqos;
wire [(AXIS_DEV*4)-1:0]   gAXIS_m_arregion;
wire [AXIS_DEV-1:0]       gAXIS_m_arvalid;
wire [AXIS_DEV-1:0]       gAXIS_m_arready;
wire [(AXIS_DEV*32)-1:0]  gAXIS_m_rdata;
wire [(AXIS_DEV*2)-1:0]   gAXIS_m_rresp;
wire [AXIS_DEV-1:0]       gAXIS_m_rlast;
wire [AXIS_DEV-1:0]       gAXIS_m_rvalid;
wire [AXIS_DEV-1:0]       gAXIS_m_rready;

gAXIS_1to8_switch u_AXIS_1to8_switch (
    .rst_n          ( ~io_peripheralReset ),
    .clk            ( io_peripheralClk ),
    .m_axi_awvalid  ( gAXIS_m_awvalid ),
    .m_axi_awready  ( gAXIS_m_awready ),
    .m_axi_awid     ( ),
    .m_axi_awaddr   ( gAXIS_m_awaddr ),
    .m_axi_awburst  ( gAXIS_m_awburst ),
    .m_axi_awlen    ( gAXIS_m_awlen ),
    .m_axi_awsize   ( gAXIS_m_awsize ),
    .m_axi_awcache  ( gAXIS_m_awcache ),
    .m_axi_awqos    ( gAXIS_m_awqos ),
    .m_axi_awprot   ( gAXIS_m_awprot ),
    .m_axi_awuser   ( ),
    .m_axi_awlock   ( gAXIS_m_awlock ),
    .m_axi_awregion ( gAXIS_m_awregion ),
    .m_axi_wvalid   ( gAXIS_m_wvalid ),
    .m_axi_wready   ( gAXIS_m_wready ),
    .m_axi_wdata    ( gAXIS_m_wdata ),
    .m_axi_wstrb    ( gAXIS_m_wstrb ),
    .m_axi_wlast    ( gAXIS_m_wlast ),
    .m_axi_wuser    ( ),
    .m_axi_bready   ( gAXIS_m_bready ),
    .m_axi_bvalid   ( gAXIS_m_bvalid ),
    .m_axi_bresp    ( gAXIS_m_bresp ),
    .m_axi_buser    ( {AXIS_DEV{3'h0}} ),
    .m_axi_bid      ( {AXIS_DEV{8'h0}} ),
    .m_axi_arvalid  ( gAXIS_m_arvalid ),
    .m_axi_arready  ( gAXIS_m_arready ),
    .m_axi_arid     ( ),
    .m_axi_araddr   ( gAXIS_m_araddr ),
    .m_axi_arburst  ( gAXIS_m_arburst ),
    .m_axi_arlen    ( gAXIS_m_arlen ),
    .m_axi_arsize   ( gAXIS_m_arsize ),
    .m_axi_arlock   ( gAXIS_m_arlock ),
    .m_axi_arprot   ( gAXIS_m_arprot ),
    .m_axi_arcache  ( gAXIS_m_arcache ),
    .m_axi_arqos    ( gAXIS_m_arqos ),
    .m_axi_aruser   ( ),
    .m_axi_arregion ( gAXIS_m_arregion ),
    .m_axi_ruser    ( {AXIS_DEV{3'h0}} ),
    .m_axi_rvalid   ( gAXIS_m_rvalid ),
    .m_axi_rready   ( gAXIS_m_rready ),
    .m_axi_rid      ( {AXIS_DEV{8'h0}} ),
    .m_axi_rdata    ( gAXIS_m_rdata ),
    .m_axi_rresp    ( gAXIS_m_rresp ),
    .m_axi_rlast    ( gAXIS_m_rlast ),
    .s_axi_awvalid  ( axiA_awvalid ),
    .s_axi_awready  ( axiA_awready ),
    .s_axi_awaddr   ( {7'h00, axiA_awaddr[24:0]} ),
    .s_axi_awid     ( 8'h00 ),
    .s_axi_awburst  ( axiA_awburst ),
    .s_axi_awlen    ( axiA_awlen ),
    .s_axi_awsize   ( axiA_awsize ),
    .s_axi_awprot   ( axiA_awprot ),
    .s_axi_awlock   ( {1'b0, axiA_awlock} ),
    .s_axi_awcache  ( axiA_awcache ),
    .s_axi_awqos    ( axiA_awqos ),
    .s_axi_awuser   ( 3'h0 ),
    .s_axi_wvalid   ( axiA_wvalid ),
    .s_axi_wready   ( axiA_wready ),
    .s_axi_wid      ( 8'h00 ),
    .s_axi_wdata    ( axiA_wdata ),
    .s_axi_wlast    ( axiA_wlast ),
    .s_axi_wstrb    ( axiA_wstrb ),
    .s_axi_wuser    ( 3'h0 ),
    .s_axi_bvalid   ( axiA_bvalid ),
    .s_axi_bready   ( axiA_bready ),
    .s_axi_bresp    ( axiA_bresp ),
    .s_axi_bid      ( ),
    .s_axi_buser    ( ),
    .s_axi_arvalid  ( axiA_arvalid ),
    .s_axi_arready  ( axiA_arready ),
    .s_axi_araddr   ( {7'h00, axiA_araddr[24:0]} ),
    .s_axi_arid     ( 8'h00 ),
    .s_axi_arburst  ( axiA_arburst ),
    .s_axi_arlen    ( axiA_arlen ),
    .s_axi_arsize   ( axiA_arsize ),
    .s_axi_arprot   ( axiA_arprot ),
    .s_axi_arlock   ( {1'b0, axiA_arlock} ),
    .s_axi_arcache  ( axiA_arcache ),
    .s_axi_arqos    ( axiA_arqos ),
    .s_axi_aruser   ( 3'h0 ),
    .s_axi_rready   ( axiA_rready ),
    .s_axi_rvalid   ( axiA_rvalid ),
    .s_axi_rdata    ( axiA_rdata ),
    .s_axi_rresp    ( axiA_rresp ),
    .s_axi_rlast    ( axiA_rlast ),
    .s_axi_rid      ( ),
    .s_axi_ruser    ( )
);

// slots with nothing behind them (the unified design's SD host, accelerator, SDIO): never accessed
genvar u;
generate
    for (u = 0; u < AXIS_DEV; u = u + 1) begin : g_unused_slot
        if (u != SLB && u != TSE && u != S_EMMC_HC && u != S_REG_SYS && u != S_EMMC_OWN) begin
            assign gAXIS_m_awready[u]         = 1'b0;
            assign gAXIS_m_wready[u]          = 1'b0;
            assign gAXIS_m_bvalid[u]          = 1'b0;
            assign gAXIS_m_bresp[u*2 +: 2]    = 2'b11;
            assign gAXIS_m_arready[u]         = 1'b0;
            assign gAXIS_m_rvalid[u]          = 1'b0;
            assign gAXIS_m_rdata[u*32 +: 32]  = 32'h0;
            assign gAXIS_m_rresp[u*2 +: 2]    = 2'b11;
            assign gAXIS_m_rlast[u]           = 1'b1;
        end
    end
endgenerate

// ---------------------------------------------------------------------------------------------- DDR master side
wire [(AXIM_DEV*32)-1:0]  gAXIM_s_awaddr;
wire [(AXIM_DEV*8)-1:0]   gAXIM_s_awlen;
wire [(AXIM_DEV*3)-1:0]   gAXIM_s_awsize;
wire [(AXIM_DEV*2)-1:0]   gAXIM_s_awburst;
wire [(AXIM_DEV*2)-1:0]   gAXIM_s_awlock;
wire [(AXIM_DEV*4)-1:0]   gAXIM_s_awcache;
wire [(AXIM_DEV*4)-1:0]   gAXIM_s_awprot;
wire [(AXIM_DEV*4)-1:0]   gAXIM_s_awqos;
wire [(AXIM_DEV*4)-1:0]   gAXIM_s_awregion;
wire [AXIM_DEV-1:0]       gAXIM_s_awvalid;
wire [AXIM_DEV-1:0]       gAXIM_s_awready;
wire [(AXIM_DEV*128)-1:0] gAXIM_s_wdata;
wire [(AXIM_DEV*16)-1:0]  gAXIM_s_wstrb;
wire [AXIM_DEV-1:0]       gAXIM_s_wvalid;
wire [AXIM_DEV-1:0]       gAXIM_s_wlast;
wire [AXIM_DEV-1:0]       gAXIM_s_wready;
wire [(AXIM_DEV*2)-1:0]   gAXIM_s_bresp;
wire [AXIM_DEV-1:0]       gAXIM_s_bvalid;
wire [AXIM_DEV-1:0]       gAXIM_s_bready;
wire [(AXIM_DEV*32)-1:0]  gAXIM_s_araddr;
wire [(AXIM_DEV*8)-1:0]   gAXIM_s_arlen;
wire [(AXIM_DEV*3)-1:0]   gAXIM_s_arsize;
wire [(AXIM_DEV*2)-1:0]   gAXIM_s_arburst;
wire [(AXIM_DEV*2)-1:0]   gAXIM_s_arlock;
wire [(AXIM_DEV*4)-1:0]   gAXIM_s_arcache;
wire [(AXIM_DEV*4)-1:0]   gAXIM_s_arprot;
wire [(AXIM_DEV*4)-1:0]   gAXIM_s_arqos;
wire [(AXIM_DEV*4)-1:0]   gAXIM_s_arregion;
wire [AXIM_DEV-1:0]       gAXIM_s_arvalid;
wire [AXIM_DEV-1:0]       gAXIM_s_arready;
wire [(AXIM_DEV*128)-1:0] gAXIM_s_rdata;
wire [(AXIM_DEV*2)-1:0]   gAXIM_s_rresp;
wire [AXIM_DEV-1:0]       gAXIM_s_rlast;
wire [AXIM_DEV-1:0]       gAXIM_s_rvalid;
wire [AXIM_DEV-1:0]       gAXIM_s_rready;

wire [AXIM_DEV-1:0]       axi_inter_m_awvalid;
wire [AXIM_DEV-1:0]       axi_inter_m_awready;
wire [32*AXIM_DEV-1:0]    axi_inter_m_awaddr;
wire [8*AXIM_DEV-1:0]     axi_inter_m_awlen;
wire [AXIM_DEV-1:0]       axi_inter_m_arvalid;
wire [AXIM_DEV-1:0]       axi_inter_m_arready;
wire [32*AXIM_DEV-1:0]    axi_inter_m_araddr;
wire [8*AXIM_DEV-1:0]     axi_inter_m_arlen;
wire [AXIM_DEV-1:0]       axi_inter_m_bvalid;
wire [AXIM_DEV-1:0]       axi_inter_m_bready;
wire [2*AXIM_DEV-1:0]     axi_inter_m_bresp;
wire [AXIM_DEV-1:0]       axi_inter_m_wvalid;
wire [AXIM_DEV-1:0]       axi_inter_m_wready;
wire [128*AXIM_DEV-1:0]   axi_inter_m_wdata;
wire [128*AXIM_DEV-1:0]   axi_inter_m_wstrb;
wire [AXIM_DEV-1:0]       axi_inter_m_wlast;
wire [AXIM_DEV-1:0]       axi_inter_m_rvalid;
wire [AXIM_DEV-1:0]       axi_inter_m_rready;
wire [128*AXIM_DEV-1:0]   axi_inter_m_rdata;
wire [2*AXIM_DEV-1:0]     axi_inter_m_rresp;
wire [AXIM_DEV-1:0]       axi_inter_m_rlast;

assign io_ddrMasters_0_aw_payload_qos     = 4'h0;
assign io_ddrMasters_0_aw_payload_region  = 4'h0;
assign io_ddrMasters_0_aw_payload_cache   = 4'hf;
assign io_ddrMasters_0_ar_payload_qos     = 4'h0;
assign io_ddrMasters_0_ar_payload_region  = 4'h0;
assign io_ddrMasters_0_ar_payload_cache   = 4'hf;
assign io_ddrMasters_0_aw_payload_allStrb = 1'b0;

axi_interconnect_v1_1 #(
    .S_COUNT                 ( AXIM_DEV ),
    .S_BUFFER_EN             ( {AXIM_DEV{1'b1}} ),
    .AXI_DW                  ( 128 ),
    .FAMILY                  ( FAMILY ),
    .RD_QUEUE_FIFO_RAM_STYLE ( "block_ram" ),
    .S_AXI_CMD_REG_EN        ( 1 ),
    .RD_QUEUE_FIFO_DEPTH     ( 512 )
) u_axi_interconnect_Master (
    .clk            ( io_ddrMasters_0_clk ),
    .rstn           ( ~io_ddrMasters_0_reset ),
    .s_axi_awaddr   ( axi_inter_m_awaddr ),
    .s_axi_awlen    ( axi_inter_m_awlen ),
    .s_axi_awvalid  ( axi_inter_m_awvalid ),
    .s_axi_awready  ( axi_inter_m_awready ),
    .s_axi_wdata    ( axi_inter_m_wdata ),
    .s_axi_wstrb    ( axi_inter_m_wstrb ),
    .s_axi_wlast    ( axi_inter_m_wlast ),
    .s_axi_wvalid   ( axi_inter_m_wvalid ),
    .s_axi_wready   ( axi_inter_m_wready ),
    .s_axi_bresp    ( axi_inter_m_bresp ),
    .s_axi_bvalid   ( axi_inter_m_bvalid ),
    .s_axi_bready   ( axi_inter_m_bready ),
    .s_axi_araddr   ( axi_inter_m_araddr ),
    .s_axi_arlen    ( axi_inter_m_arlen ),
    .s_axi_arvalid  ( axi_inter_m_arvalid ),
    .s_axi_arready  ( axi_inter_m_arready ),
    .s_axi_rdata    ( axi_inter_m_rdata ),
    .s_axi_rresp    ( axi_inter_m_rresp ),
    .s_axi_rlast    ( axi_inter_m_rlast ),
    .s_axi_rvalid   ( axi_inter_m_rvalid ),
    .s_axi_rready   ( axi_inter_m_rready ),
    .m_axi_awid     ( io_ddrMasters_0_aw_payload_id ),
    .m_axi_awaddr   ( io_ddrMasters_0_aw_payload_addr ),
    .m_axi_awlen    ( io_ddrMasters_0_aw_payload_len ),
    .m_axi_awsize   ( io_ddrMasters_0_aw_payload_size ),
    .m_axi_awburst  ( io_ddrMasters_0_aw_payload_burst ),
    .m_axi_awlock   ( io_ddrMasters_0_aw_payload_lock ),
    .m_axi_awprot   ( io_ddrMasters_0_aw_payload_prot ),
    .m_axi_awvalid  ( io_ddrMasters_0_aw_valid ),
    .m_axi_awready  ( io_ddrMasters_0_aw_ready ),
    .m_axi_wdata    ( io_ddrMasters_0_w_payload_data ),
    .m_axi_wstrb    ( io_ddrMasters_0_w_payload_strb ),
    .m_axi_wlast    ( io_ddrMasters_0_w_payload_last ),
    .m_axi_wvalid   ( io_ddrMasters_0_w_valid ),
    .m_axi_wready   ( io_ddrMasters_0_w_ready ),
    .m_axi_bresp    ( io_ddrMasters_0_b_payload_resp ),
    .m_axi_bvalid   ( io_ddrMasters_0_b_valid ),
    .m_axi_bready   ( io_ddrMasters_0_b_ready ),
    .m_axi_arid     ( io_ddrMasters_0_ar_payload_id ),
    .m_axi_araddr   ( io_ddrMasters_0_ar_payload_addr ),
    .m_axi_arlen    ( io_ddrMasters_0_ar_payload_len ),
    .m_axi_arsize   ( io_ddrMasters_0_ar_payload_size ),
    .m_axi_arburst  ( io_ddrMasters_0_ar_payload_burst ),
    .m_axi_arlock   ( io_ddrMasters_0_ar_payload_lock ),
    .m_axi_arprot   ( io_ddrMasters_0_ar_payload_prot ),
    .m_axi_arvalid  ( io_ddrMasters_0_ar_valid ),
    .m_axi_arready  ( io_ddrMasters_0_ar_ready ),
    .m_axi_rdata    ( io_ddrMasters_0_r_payload_data ),
    .m_axi_rresp    ( io_ddrMasters_0_r_payload_resp ),
    .m_axi_rlast    ( io_ddrMasters_0_r_payload_last ),
    .m_axi_rvalid   ( io_ddrMasters_0_r_valid ),
    .m_axi_rready   ( io_ddrMasters_0_r_ready )
);

axi4_id_seq #(
    .AXI_DATA_WIDTH ( 128 ),
    .AXI_ADDR_WIDTH ( 32 ),
    .AXI_ID_WIDTH   ( 4 ),
    .S_COUNT        ( AXIM_DEV )
) u_axi4_id_seq (
    .axi_clk        ( io_ddrMasters_0_clk ),
    .axi_rstn       ( ~io_ddrMasters_0_reset ),
    .s_axi_awaddr   ( gAXIM_s_awaddr ),
    .s_axi_awid     ( {4'h4, 4'h3, 4'h2, 4'h1, 4'h0} ),
    .s_axi_awlen    ( gAXIM_s_awlen ),
    .s_axi_awvalid  ( gAXIM_s_awvalid ),
    .s_axi_awready  ( gAXIM_s_awready ),
    .s_axi_araddr   ( gAXIM_s_araddr ),
    .s_axi_arid     ( {4'h4, 4'h3, 4'h2, 4'h1, 4'h0} ),
    .s_axi_arlen    ( gAXIM_s_arlen ),
    .s_axi_arvalid  ( gAXIM_s_arvalid ),
    .s_axi_arready  ( gAXIM_s_arready ),
    .s_axi_bresp    ( gAXIM_s_bresp ),
    .s_axi_bid      ( ),
    .s_axi_bvalid   ( gAXIM_s_bvalid ),
    .s_axi_bready   ( gAXIM_s_bready ),
    .s_axi_wdata    ( gAXIM_s_wdata ),
    .s_axi_wlast    ( gAXIM_s_wlast ),
    .s_axi_wvalid   ( gAXIM_s_wvalid ),
    .s_axi_wready   ( gAXIM_s_wready ),
    .s_axi_wstrb    ( gAXIM_s_wstrb ),
    .s_axi_rid      ( ),
    .s_axi_rdata    ( gAXIM_s_rdata ),
    .s_axi_rresp    ( gAXIM_s_rresp ),
    .s_axi_rlast    ( gAXIM_s_rlast ),
    .s_axi_rvalid   ( gAXIM_s_rvalid ),
    .s_axi_rready   ( gAXIM_s_rready ),
    .m_axi_awaddr   ( axi_inter_m_awaddr ),
    .m_axi_awlen    ( axi_inter_m_awlen ),
    .m_axi_awvalid  ( axi_inter_m_awvalid ),
    .m_axi_awready  ( axi_inter_m_awready ),
    .m_axi_araddr   ( axi_inter_m_araddr ),
    .m_axi_arlen    ( axi_inter_m_arlen ),
    .m_axi_arvalid  ( axi_inter_m_arvalid ),
    .m_axi_arready  ( axi_inter_m_arready ),
    .m_axi_bresp    ( axi_inter_m_bresp ),
    .m_axi_bready   ( axi_inter_m_bready ),
    .m_axi_bvalid   ( axi_inter_m_bvalid ),
    .m_axi_wdata    ( axi_inter_m_wdata ),
    .m_axi_wlast    ( axi_inter_m_wlast ),
    .m_axi_wstrb    ( axi_inter_m_wstrb ),
    .m_axi_wvalid   ( axi_inter_m_wvalid ),
    .m_axi_wready   ( axi_inter_m_wready ),
    .m_axi_rdata    ( axi_inter_m_rdata ),
    .m_axi_rresp    ( axi_inter_m_rresp ),
    .m_axi_rlast    ( axi_inter_m_rlast ),
    .m_axi_rvalid   ( axi_inter_m_rvalid ),
    .m_axi_rready   ( axi_inter_m_rready )
);

// ---------------------------------------------------------------------------------------------- Ethernet
wire        phy_sw_rst;
wire        mac_ext_rst;
wire        dma_rx_rst;
wire        dma_tx_rst;
wire        dma_tx_descriptorUpdate;
wire [1:0]  dma_interrupts;
wire [2:0]  eth_speed;
// the transmit DMA's stream, before the checksum inserter
wire        m_eth_rx_tvalid;
wire        m_eth_rx_tready;
wire [7:0]  m_eth_rx_tdata;
wire [0:0]  m_eth_rx_tstrb;
wire        m_eth_rx_tlast;

wire [31:0] tse_dma_PADDR;
wire        tse_dma_PSEL;
wire        tse_dma_PENABLE;
wire        tse_dma_PREADY;
wire        tse_dma_PWRITE;
wire [31:0] tse_dma_PWDATA;
wire [31:0] tse_dma_PRDATA;
wire        tse_dma_PSLVERROR;

assign eth_rst_n = ~phy_sw_rst;

tseCore #(
    .FAMILY ( FAMILY )
) u_tseCore (
    .io_peripheralClk        ( io_peripheralClk ),
    .io_peripheralReset      ( io_peripheralReset ),
    .io_tseClk               ( io_tseClk ),
    .pll_locked              ( pll_tse_locked & pll_peripheral_locked ),
    .phy_sw_rst              ( phy_sw_rst ),
    .mac_ext_rst             ( mac_ext_rst ),
    .dma_rx_rst              ( dma_rx_rst ),
    .dma_tx_rst              ( dma_tx_rst ),
    .rx_hw_cs_en             ( ),
    .tx_hw_cs_en             ( ),
    .dma_tx_descriptorUpdate ( dma_tx_descriptorUpdate ),
    .dma_interrupts          ( ),                 // declared in tseCore, never driven: the DMA drives them
    .eth_speed               ( eth_speed ),
    .rgmii_txd_HI            ( rgmii_txd_HI ),
    .rgmii_txd_LO            ( rgmii_txd_LO ),
    .rgmii_tx_ctl_HI         ( rgmii_tx_ctl_HI ),
    .rgmii_tx_ctl_LO         ( rgmii_tx_ctl_LO ),
    .rgmii_txc_HI            ( rgmii_txc_HI ),
    .rgmii_txc_LO            ( rgmii_txc_LO ),
    .rgmii_rxd_HI            ( rgmii_rxd_HI ),
    .rgmii_rxd_LO            ( rgmii_rxd_LO ),
    .rgmii_rx_ctl_HI         ( rgmii_rx_ctl_HI ),
    .rgmii_rx_ctl_LO         ( rgmii_rx_ctl_LO ),
    .rgmii_rxc               ( rgmii_rxc ),
    .phy_mdi                 ( phy_mdi ),
    .phy_mdo                 ( phy_mdo ),
    .phy_mdo_en              ( phy_mdo_en ),
    .phy_mdc                 ( phy_mdc ),
    .s_axi_awaddr            ( gAXIS_m_awaddr[TSE*32 +: 32] ),
    .s_axi_awvalid           ( gAXIS_m_awvalid[TSE] ),
    .s_axi_awready           ( gAXIS_m_awready[TSE] ),
    .s_axi_wdata             ( gAXIS_m_wdata[TSE*32 +: 32] ),
    .s_axi_wstrb             ( gAXIS_m_wstrb[TSE*4 +: 4] ),
    .s_axi_wlast             ( ),
    .s_axi_wvalid            ( gAXIS_m_wvalid[TSE] ),
    .s_axi_wready            ( gAXIS_m_wready[TSE] ),
    .s_axi_bresp             ( gAXIS_m_bresp[TSE*2 +: 2] ),
    .s_axi_bvalid            ( gAXIS_m_bvalid[TSE] ),
    .s_axi_bready            ( gAXIS_m_bready[TSE] ),
    .s_axi_araddr            ( gAXIS_m_araddr[TSE*32 +: 32] ),
    .s_axi_arvalid           ( gAXIS_m_arvalid[TSE] ),
    .s_axi_arready           ( gAXIS_m_arready[TSE] ),
    .s_axi_rresp             ( gAXIS_m_rresp[TSE*2 +: 2] ),
    .s_axi_rdata             ( gAXIS_m_rdata[TSE*32 +: 32] ),
    .s_axi_rlast             ( gAXIS_m_rlast[TSE] ),
    .s_axi_rvalid            ( gAXIS_m_rvalid[TSE] ),
    .s_axi_rready            ( gAXIS_m_rready[TSE] ),
    .s_eth_tx_tvalid         ( s_eth_tx_tvalid ),
    .s_eth_tx_tready         ( s_eth_tx_tready ),
    .s_eth_tx_tdata          ( s_eth_tx_tdata ),
    .s_eth_tx_tkeep          ( s_eth_tx_tkeep ),
    .s_eth_tx_tdest          ( s_eth_tx_tdest ),
    .s_eth_tx_tlast          ( s_eth_tx_tlast ),
    .m_eth_rx_tvalid         ( m_eth_rx_tvalid ),
    .m_eth_rx_tready         ( m_eth_rx_tready ),
    .m_eth_rx_tdata          ( m_eth_rx_tdata ),
    .m_eth_rx_tstrb          ( m_eth_rx_tstrb ),
    .m_eth_rx_tlast          ( m_eth_rx_tlast )
);

// the MAC's scatter-gather DMA: channel 0 receive (stream in, PHY clock), channel 1 transmit (io_tseClk)
gDMA u_gDMA (
    .clk                   ( io_ddrMasters_0_clk ),
    .reset                 ( io_ddrMasters_0_reset ),
    .ctrl_clk              ( io_peripheralClk ),
    .ctrl_reset            ( io_peripheralReset ),
    .ctrl_PADDR            ( tse_dma_PADDR[13:0] ),
    .ctrl_PREADY           ( tse_dma_PREADY ),
    .ctrl_PENABLE          ( tse_dma_PENABLE ),
    .ctrl_PSEL             ( tse_dma_PSEL ),
    .ctrl_PWRITE           ( tse_dma_PWRITE ),
    .ctrl_PWDATA           ( tse_dma_PWDATA ),
    .ctrl_PRDATA           ( tse_dma_PRDATA ),
    .ctrl_PSLVERROR        ( tse_dma_PSLVERROR ),
    .ctrl_interrupts       ( dma_interrupts ),
    .read_arvalid          ( gAXIM_s_arvalid[MTSE] ),
    .read_araddr           ( gAXIM_s_araddr[MTSE*32 +: 32] ),
    .read_arready          ( gAXIM_s_arready[MTSE] ),
    .read_arregion         ( gAXIM_s_arregion[MTSE*4 +: 4] ),
    .read_arlen            ( gAXIM_s_arlen[MTSE*8 +: 8] ),
    .read_arsize           ( gAXIM_s_arsize[MTSE*3 +: 3] ),
    .read_arburst          ( gAXIM_s_arburst[MTSE*2 +: 2] ),
    .read_arlock           ( gAXIM_s_arlock[MTSE*2] ),
    .read_arcache          ( gAXIM_s_arcache[MTSE*4 +: 4] ),
    .read_arqos            ( gAXIM_s_arqos[MTSE*4 +: 4] ),
    .read_arprot           ( gAXIM_s_arprot[MTSE*4 +: 3] ),
    .read_rready           ( gAXIM_s_rready[MTSE] ),
    .read_rvalid           ( gAXIM_s_rvalid[MTSE] ),
    .read_rdata            ( gAXIM_s_rdata[MTSE*128 +: 128] ),
    .read_rlast            ( gAXIM_s_rlast[MTSE] ),
    .read_rresp            ( gAXIM_s_rresp[MTSE*2 +: 2] ),
    .write_awvalid         ( gAXIM_s_awvalid[MTSE] ),
    .write_awready         ( gAXIM_s_awready[MTSE] ),
    .write_awaddr          ( gAXIM_s_awaddr[MTSE*32 +: 32] ),
    .write_awregion        ( gAXIM_s_awregion[MTSE*4 +: 4] ),
    .write_awlen           ( gAXIM_s_awlen[MTSE*8 +: 8] ),
    .write_awsize          ( gAXIM_s_awsize[MTSE*3 +: 3] ),
    .write_awburst         ( gAXIM_s_awburst[MTSE*2 +: 2] ),
    .write_awlock          ( gAXIM_s_awlock[MTSE*2] ),
    .write_awcache         ( gAXIM_s_awcache[MTSE*4 +: 4] ),
    .write_awqos           ( gAXIM_s_awqos[MTSE*4 +: 4] ),
    .write_awprot          ( gAXIM_s_awprot[MTSE*4 +: 3] ),
    .write_wvalid          ( gAXIM_s_wvalid[MTSE] ),
    .write_wready          ( gAXIM_s_wready[MTSE] ),
    .write_wdata           ( gAXIM_s_wdata[MTSE*128 +: 128] ),
    .write_wstrb           ( gAXIM_s_wstrb[MTSE*16 +: 16] ),
    .write_wlast           ( gAXIM_s_wlast[MTSE] ),
    .write_bvalid          ( gAXIM_s_bvalid[MTSE] ),
    .write_bready          ( gAXIM_s_bready[MTSE] ),
    .write_bresp           ( gAXIM_s_bresp[MTSE*2 +: 2] ),
    .dat1_o_clk            ( io_tseClk ),
    .dat1_o_reset          ( mac_ext_rst | dma_tx_rst ),
    .dat1_o_tvalid         ( dma_tx_tvalid ),
    .dat1_o_tready         ( dma_tx_tready ),
    .dat1_o_tdata          ( dma_tx_tdata ),
    .dat1_o_tkeep          ( dma_tx_tkeep ),
    .dat1_o_tdest          ( dma_tx_tdest ),
    .dat1_o_tlast          ( dma_tx_tlast ),
    .dat0_i_clk            ( rgmii_rxc ),
    .dat0_i_reset          ( mac_ext_rst | dma_rx_rst ),
    .dat0_i_tvalid         ( m_eth_rx_tvalid ),
    .dat0_i_tready         ( m_eth_rx_tready ),
    .dat0_i_tdata          ( m_eth_rx_tdata ),
    .dat0_i_tkeep          ( 1'b1 ),
    .dat0_i_tdest          ( 4'h0 ),
    .dat0_i_tlast          ( m_eth_rx_tlast ),
    .io_1_descriptorUpdate ( ),
    .io_0_descriptorUpdate ( dma_tx_descriptorUpdate )
);

// Transmit checksums (ti60_ac_inout_psu's inserter): store and forward between the DMA and the MAC, it fills in the
// IPv4 header checksum and the TCP / UDP / ICMP checksum of every frame, so Linux leaves them to the hardware
// (NETIF_F_IP_CSUM, the efinix_tse patch). tseCore's own checksum engine (register 0x214) stays off: on the card it
// got about 4 % of the frames wrong.
// The transmit path between the DMA and the MAC (TCP segmentation, the checksums, the pause after each frame) is the
// top level's (fpga/source/ethernet/eth_tx_path.vhd): the DMA's frames go out to it, the MAC's come back.
assign eth_tx_reset = mac_ext_rst | dma_tx_rst;

// ---------------------------------------------------------------------------------------------- the logic's AXI master
// The top level's master (fpga/source/axi_master) as the DDR interconnect's fourth.
assign gAXIM_s_awvalid[M_LOGIC] = logic_awvalid;
assign gAXIM_s_awaddr[M_LOGIC*32 +: 32] = logic_awaddr;
assign gAXIM_s_awlen[M_LOGIC*8 +: 8] = logic_awlen;
assign gAXIM_s_awsize[M_LOGIC*3 +: 3] = logic_awsize;
assign gAXIM_s_awburst[M_LOGIC*2 +: 2] = logic_awburst;
assign gAXIM_s_wvalid[M_LOGIC] = logic_wvalid;
assign gAXIM_s_wdata[M_LOGIC*128 +: 128] = logic_wdata;
assign gAXIM_s_wstrb[M_LOGIC*16 +: 16] = logic_wstrb;
assign gAXIM_s_wlast[M_LOGIC] = logic_wlast;
assign gAXIM_s_bready[M_LOGIC] = logic_bready;
assign gAXIM_s_arvalid[M_LOGIC] = logic_arvalid;
assign gAXIM_s_araddr[M_LOGIC*32 +: 32] = logic_araddr;
assign gAXIM_s_arlen[M_LOGIC*8 +: 8] = logic_arlen;
assign gAXIM_s_arsize[M_LOGIC*3 +: 3] = logic_arsize;
assign gAXIM_s_arburst[M_LOGIC*2 +: 2] = logic_arburst;
assign gAXIM_s_rready[M_LOGIC] = logic_rready;
assign logic_awready = gAXIM_s_awready[M_LOGIC];
assign logic_wready = gAXIM_s_wready[M_LOGIC];
assign logic_bvalid = gAXIM_s_bvalid[M_LOGIC];
assign logic_bresp = gAXIM_s_bresp[M_LOGIC*2 +: 2];
assign logic_arready = gAXIM_s_arready[M_LOGIC];
assign logic_rvalid = gAXIM_s_rvalid[M_LOGIC];
assign logic_rdata = gAXIM_s_rdata[M_LOGIC*128 +: 128];
assign logic_rresp = gAXIM_s_rresp[M_LOGIC*2 +: 2];
assign logic_rlast = gAXIM_s_rlast[M_LOGIC];
assign gAXIM_s_awlock[M_LOGIC*2 +: 2]   = 2'b00;
assign gAXIM_s_awcache[M_LOGIC*4 +: 4] = 4'h0;
assign gAXIM_s_awprot[M_LOGIC*4 +: 4] = 4'h0;
assign gAXIM_s_awqos[M_LOGIC*4 +: 4] = 4'h0;
assign gAXIM_s_awregion[M_LOGIC*4 +: 4] = 4'h0;
assign gAXIM_s_arlock[M_LOGIC*2 +: 2]   = 2'b00;
assign gAXIM_s_arcache[M_LOGIC*4 +: 4] = 4'h0;
assign gAXIM_s_arprot[M_LOGIC*4 +: 4] = 4'h0;
assign gAXIM_s_arqos[M_LOGIC*4 +: 4] = 4'h0;
assign gAXIM_s_arregion[M_LOGIC*4 +: 4] = 4'h0;

// ---------------------------------------------------------------------------------------------- the measurement log's AXI master
// psu_core's measurement log writes its ring through the interconnect's fifth port.
assign gAXIM_s_awvalid[M_LOG] = log_awvalid;
assign gAXIM_s_awaddr[M_LOG*32 +: 32] = log_awaddr;
assign gAXIM_s_awlen[M_LOG*8 +: 8] = log_awlen;
assign gAXIM_s_awsize[M_LOG*3 +: 3] = log_awsize;
assign gAXIM_s_awburst[M_LOG*2 +: 2] = log_awburst;
assign gAXIM_s_wvalid[M_LOG] = log_wvalid;
assign gAXIM_s_wdata[M_LOG*128 +: 128] = log_wdata;
assign gAXIM_s_wstrb[M_LOG*16 +: 16] = log_wstrb;
assign gAXIM_s_wlast[M_LOG] = log_wlast;
assign gAXIM_s_bready[M_LOG] = log_bready;
assign gAXIM_s_arvalid[M_LOG] = log_arvalid;
assign gAXIM_s_araddr[M_LOG*32 +: 32] = log_araddr;
assign gAXIM_s_arlen[M_LOG*8 +: 8] = log_arlen;
assign gAXIM_s_arsize[M_LOG*3 +: 3] = log_arsize;
assign gAXIM_s_arburst[M_LOG*2 +: 2] = log_arburst;
assign gAXIM_s_rready[M_LOG] = log_rready;
assign log_awready = gAXIM_s_awready[M_LOG];
assign log_wready = gAXIM_s_wready[M_LOG];
assign log_bvalid = gAXIM_s_bvalid[M_LOG];
assign log_bresp = gAXIM_s_bresp[M_LOG*2 +: 2];
assign log_arready = gAXIM_s_arready[M_LOG];
assign log_rvalid = gAXIM_s_rvalid[M_LOG];
assign log_rdata = gAXIM_s_rdata[M_LOG*128 +: 128];
assign log_rresp = gAXIM_s_rresp[M_LOG*2 +: 2];
assign log_rlast = gAXIM_s_rlast[M_LOG];
assign gAXIM_s_awlock[M_LOG*2 +: 2]   = 2'b00;
assign gAXIM_s_awcache[M_LOG*4 +: 4] = 4'h0;
assign gAXIM_s_awprot[M_LOG*4 +: 4] = 4'h0;
assign gAXIM_s_awqos[M_LOG*4 +: 4] = 4'h0;
assign gAXIM_s_awregion[M_LOG*4 +: 4] = 4'h0;
assign gAXIM_s_arlock[M_LOG*2 +: 2]   = 2'b00;
assign gAXIM_s_arcache[M_LOG*4 +: 4] = 4'h0;
assign gAXIM_s_arprot[M_LOG*4 +: 4] = 4'h0;
assign gAXIM_s_arqos[M_LOG*4 +: 4] = 4'h0;
assign gAXIM_s_arregion[M_LOG*4 +: 4] = 4'h0;

// ---------------------------------------------------------------------------------------------- eMMC
wire emmc_dev_rst;
wire emmc_ip_rst;
wire emmc_dat_oe_w;
wire emmc_int;
reg  emmc_rst_sync;

emmc_system_reg u_emmc_system_reg (
    .s_axi_aclk     ( io_peripheralClk ),
    .s_axi_aresetn  ( ~io_peripheralReset ),
    .s_axi_awaddr   ( gAXIS_m_awaddr[S_REG_SYS*32 +: 32] ),
    .s_axi_awready  ( gAXIS_m_awready[S_REG_SYS] ),
    .s_axi_awvalid  ( gAXIS_m_awvalid[S_REG_SYS] ),
    .s_axi_wstrb    ( gAXIS_m_wstrb[S_REG_SYS*4 +: 4] ),
    .s_axi_wdata    ( gAXIS_m_wdata[S_REG_SYS*32 +: 32] ),
    .s_axi_wready   ( gAXIS_m_wready[S_REG_SYS] ),
    .s_axi_wvalid   ( gAXIS_m_wvalid[S_REG_SYS] ),
    .s_axi_bresp    ( gAXIS_m_bresp[S_REG_SYS*2 +: 2] ),
    .s_axi_bvalid   ( gAXIS_m_bvalid[S_REG_SYS] ),
    .s_axi_araddr   ( gAXIS_m_araddr[S_REG_SYS*32 +: 32] ),
    .s_axi_bready   ( gAXIS_m_bready[S_REG_SYS] ),
    .s_axi_arready  ( gAXIS_m_arready[S_REG_SYS] ),
    .s_axi_arvalid  ( gAXIS_m_arvalid[S_REG_SYS] ),
    .s_axi_rresp    ( gAXIS_m_rresp[S_REG_SYS*2 +: 2] ),
    .s_axi_rdata    ( gAXIS_m_rdata[S_REG_SYS*32 +: 32] ),
    .s_axi_rvalid   ( gAXIS_m_rvalid[S_REG_SYS] ),
    .s_axi_rlast    ( gAXIS_m_rlast[S_REG_SYS] ),
    .s_axi_rready   ( gAXIS_m_rready[S_REG_SYS] ),
    .emmc_dev_rst_o ( emmc_dev_rst ),
    .emmc_ip_rst_o  ( emmc_ip_rst )
);

assign emmc_rstn   = ~emmc_dev_rst;

always @(posedge clk_200m)
    emmc_rst_sync <= io_peripheralReset | emmc_ip_rst | ~emmc_pll_locked;

// Efinix's host's pins, PLL phase and memory port: to the card and the interconnect while it has them (below)
wire efx_emmc_clk_HI, efx_emmc_clk_LO, efx_emmc_cmd_OUT_HI, efx_emmc_cmd_OUT_LO, efx_emmc_cmd_OE;
wire [7:0] efx_emmc_dat_OUT_HI, efx_emmc_dat_OUT_LO;
wire [2:0] efx_pll_SHIFT;
wire [4:0] efx_pll_SHIFT_SEL;
wire efx_pll_SHIFT_ENA;
wire efx_m_awvalid;
wire [31:0] efx_m_awaddr;
wire [7:0] efx_m_awlen;
wire [1:0] efx_m_awburst;
wire [2:0] efx_m_awsize;
wire [3:0] efx_m_awcache;
wire [1:0] efx_m_awlock;
wire [2:0] efx_m_awprot;
wire [127:0] efx_m_wdata;
wire [15:0] efx_m_wstrb;
wire efx_m_wlast;
wire efx_m_wvalid;
wire efx_m_bready;
wire efx_m_arvalid;
wire [31:0] efx_m_araddr;
wire [7:0] efx_m_arlen;
wire [2:0] efx_m_arsize;
wire [1:0] efx_m_arburst;
wire [2:0] efx_m_arprot;
wire [1:0] efx_m_arlock;
wire [3:0] efx_m_arcache;
wire efx_m_rready;
wire efx_m_awready;
wire efx_m_wready;
wire [1:0] efx_m_bresp;
wire efx_m_bvalid;
wire efx_m_arready;
wire efx_m_rvalid;
wire [127:0] efx_m_rdata;
wire efx_m_rlast;
wire [1:0] efx_m_rresp;

emmc_host_controller #(
    .ADMA_DATA_WIDTH ( ADMA_DATA_WIDTH ),
    .BASE_CLK_FREQ   ( 200 )
) u_emmc_host_controller (
    .emmc_base_clk     ( clk_200m ),
    .emmc_base_clk_cal ( clk_200m_cal ),
    .pll_SHIFT         ( efx_pll_SHIFT ),
    .pll_SHIFT_SEL     ( efx_pll_SHIFT_SEL ),
    .pll_SHIFT_ENA     ( efx_pll_SHIFT_ENA ),
    .emmc_rst          ( emmc_rst_sync ),
    .emmc_int          ( emmc_int ),
    .emmc_clk_HI       ( efx_emmc_clk_HI ),
    .emmc_clk_LO       ( efx_emmc_clk_LO ),
    .emmc_cmd_IN_HI    ( emmc_cmd_IN_HI ),
    .emmc_cmd_IN_LO    ( emmc_cmd_IN_LO ),
    .emmc_cmd_OUT_HI   ( efx_emmc_cmd_OUT_HI ),
    .emmc_cmd_OUT_LO   ( efx_emmc_cmd_OUT_LO ),
    .emmc_cmd_OE       ( efx_emmc_cmd_OE ),
    .emmc_dat_IN_HI    ( emmc_dat_IN_HI ),
    .emmc_dat_IN_LO    ( emmc_dat_IN_LO ),
    .emmc_dat_OUT_HI   ( efx_emmc_dat_OUT_HI ),
    .emmc_dat_OUT_LO   ( efx_emmc_dat_OUT_LO ),
    .emmc_dat_OE       ( emmc_dat_oe_w ),
    .s_axi_aclk        ( io_peripheralClk ),
    .s_axi_awaddr      ( gAXIS_m_awaddr[S_EMMC_HC*32 +: 10] ),
    .s_axi_awready     ( gAXIS_m_awready[S_EMMC_HC] ),
    .s_axi_awvalid     ( gAXIS_m_awvalid[S_EMMC_HC] ),
    .s_axi_wstrb       ( gAXIS_m_wstrb[S_EMMC_HC*4 +: 4] ),
    .s_axi_wdata       ( gAXIS_m_wdata[S_EMMC_HC*32 +: 32] ),
    .s_axi_wready      ( gAXIS_m_wready[S_EMMC_HC] ),
    .s_axi_wvalid      ( gAXIS_m_wvalid[S_EMMC_HC] ),
    .s_axi_bresp       ( gAXIS_m_bresp[S_EMMC_HC*2 +: 2] ),
    .s_axi_bvalid      ( gAXIS_m_bvalid[S_EMMC_HC] ),
    .s_axi_araddr      ( gAXIS_m_araddr[S_EMMC_HC*32 +: 10] ),
    .s_axi_bready      ( gAXIS_m_bready[S_EMMC_HC] ),
    .s_axi_arready     ( gAXIS_m_arready[S_EMMC_HC] ),
    .s_axi_arvalid     ( gAXIS_m_arvalid[S_EMMC_HC] ),
    .s_axi_rresp       ( gAXIS_m_rresp[S_EMMC_HC*2 +: 2] ),
    .s_axi_rdata       ( gAXIS_m_rdata[S_EMMC_HC*32 +: 32] ),
    .s_axi_rvalid      ( gAXIS_m_rvalid[S_EMMC_HC] ),
    .s_axi_rlast       ( gAXIS_m_rlast[S_EMMC_HC] ),
    .s_axi_rready      ( gAXIS_m_rready[S_EMMC_HC] ),
    .m_axi_clk         ( io_ddrMasters_0_clk ),
    .m_axi_awvalid     ( efx_m_awvalid ),
    .m_axi_awaddr      ( efx_m_awaddr ),
    .m_axi_awlen       ( efx_m_awlen ),
    .m_axi_awready     ( efx_m_awready ),
    .m_axi_awburst     ( efx_m_awburst ),
    .m_axi_awsize      ( efx_m_awsize ),
    .m_axi_awcache     ( efx_m_awcache ),
    .m_axi_awlock      ( efx_m_awlock ),
    .m_axi_awprot      ( efx_m_awprot ),
    .m_axi_wdata       ( efx_m_wdata ),
    .m_axi_wstrb       ( efx_m_wstrb ),
    .m_axi_wlast       ( efx_m_wlast ),
    .m_axi_wvalid      ( efx_m_wvalid ),
    .m_axi_wready      ( efx_m_wready ),
    .m_axi_bresp       ( efx_m_bresp ),
    .m_axi_bvalid      ( efx_m_bvalid ),
    .m_axi_bready      ( efx_m_bready ),
    .m_axi_arvalid     ( efx_m_arvalid ),
    .m_axi_araddr      ( efx_m_araddr ),
    .m_axi_arlen       ( efx_m_arlen ),
    .m_axi_arsize      ( efx_m_arsize ),
    .m_axi_arburst     ( efx_m_arburst ),
    .m_axi_arprot      ( efx_m_arprot ),
    .m_axi_arlock      ( efx_m_arlock ),
    .m_axi_arcache     ( efx_m_arcache ),
    .m_axi_arready     ( efx_m_arready ),
    .m_axi_rvalid      ( efx_m_rvalid ),
    .m_axi_rdata       ( efx_m_rdata ),
    .m_axi_rlast       ( efx_m_rlast ),
    .m_axi_rresp       ( efx_m_rresp ),
    .m_axi_rready      ( efx_m_rready )
);
// the master interconnect takes address, length and data only; the other fields of its inputs are unused
assign gAXIM_s_awprot[M_EMMC_HC*4 + 3] = 1'b0;
assign gAXIM_s_arprot[M_EMMC_HC*4 + 3] = 1'b0;

// ---------------------------------------------------------------------------------------------- the eMMC host of our own
// fpga/source/emmc_host (EMMC_HOST_PLAN.md): SDHCI's registers on slot 6, beside Efinix's controller. The card's
// pins, the eMMC PLL's phase shift and the DDR master port M_EMMC_HC are Efinix's after reset and ours when our
// host's vendor register says so (own_pins); a driver takes them when the other host is at rest.
wire        own_pins;
wire        own_int;
wire        own_clk_HI, own_clk_LO, own_cmd_OUT_HI, own_cmd_OUT_LO, own_cmd_OE;
wire [7:0]  own_dat_OUT_HI, own_dat_OUT_LO, own_dat_OE;
wire [2:0]  own_pll_SHIFT;
wire [4:0]  own_pll_SHIFT_SEL;
wire        own_pll_SHIFT_ENA;
wire        own_m_awvalid, own_m_awready, own_m_wvalid, own_m_wready, own_m_wlast, own_m_bvalid, own_m_bready;
wire        own_m_arvalid, own_m_arready, own_m_rvalid, own_m_rready, own_m_rlast;
wire [31:0] own_m_awaddr, own_m_araddr;
wire [7:0]  own_m_awlen, own_m_arlen;
wire [2:0]  own_m_awsize, own_m_arsize;
wire [1:0]  own_m_awburst, own_m_arburst, own_m_bresp, own_m_rresp;
wire [127:0] own_m_wdata, own_m_rdata;
wire [15:0] own_m_wstrb;

emmc_host_soc u_emmc_host_own (
    .clock           ( clk_200m ),
    .reset           ( io_peripheralReset ),   // the pins back to Efinix's controller at every reset of the system
    .s_axi_aclk      ( io_peripheralClk ),
    .s_axi_awaddr    ( gAXIS_m_awaddr[S_EMMC_OWN*32 +: 10] ),
    .s_axi_awvalid   ( gAXIS_m_awvalid[S_EMMC_OWN] ),
    .s_axi_awready   ( gAXIS_m_awready[S_EMMC_OWN] ),
    .s_axi_wdata     ( gAXIS_m_wdata[S_EMMC_OWN*32 +: 32] ),
    .s_axi_wstrb     ( gAXIS_m_wstrb[S_EMMC_OWN*4 +: 4] ),
    .s_axi_wvalid    ( gAXIS_m_wvalid[S_EMMC_OWN] ),
    .s_axi_wready    ( gAXIS_m_wready[S_EMMC_OWN] ),
    .s_axi_bresp     ( gAXIS_m_bresp[S_EMMC_OWN*2 +: 2] ),
    .s_axi_bvalid    ( gAXIS_m_bvalid[S_EMMC_OWN] ),
    .s_axi_bready    ( gAXIS_m_bready[S_EMMC_OWN] ),
    .s_axi_araddr    ( gAXIS_m_araddr[S_EMMC_OWN*32 +: 10] ),
    .s_axi_arvalid   ( gAXIS_m_arvalid[S_EMMC_OWN] ),
    .s_axi_arready   ( gAXIS_m_arready[S_EMMC_OWN] ),
    .s_axi_rdata     ( gAXIS_m_rdata[S_EMMC_OWN*32 +: 32] ),
    .s_axi_rresp     ( gAXIS_m_rresp[S_EMMC_OWN*2 +: 2] ),
    .s_axi_rvalid    ( gAXIS_m_rvalid[S_EMMC_OWN] ),
    .s_axi_rlast     ( gAXIS_m_rlast[S_EMMC_OWN] ),
    .s_axi_rready    ( gAXIS_m_rready[S_EMMC_OWN] ),
    .interrupt       ( own_int ),
    .owns_pins       ( own_pins ),
    .m_axi_clk       ( io_ddrMasters_0_clk ),
    .m_axi_awvalid   ( own_m_awvalid ),
    .m_axi_awready   ( own_m_awready ),
    .m_axi_awaddr    ( own_m_awaddr ),
    .m_axi_awlen     ( own_m_awlen ),
    .m_axi_awsize    ( own_m_awsize ),
    .m_axi_awburst   ( own_m_awburst ),
    .m_axi_wvalid    ( own_m_wvalid ),
    .m_axi_wready    ( own_m_wready ),
    .m_axi_wdata     ( own_m_wdata ),
    .m_axi_wstrb     ( own_m_wstrb ),
    .m_axi_wlast     ( own_m_wlast ),
    .m_axi_bvalid    ( own_m_bvalid ),
    .m_axi_bready    ( own_m_bready ),
    .m_axi_bresp     ( own_m_bresp ),
    .m_axi_arvalid   ( own_m_arvalid ),
    .m_axi_arready   ( own_m_arready ),
    .m_axi_araddr    ( own_m_araddr ),
    .m_axi_arlen     ( own_m_arlen ),
    .m_axi_arsize    ( own_m_arsize ),
    .m_axi_arburst   ( own_m_arburst ),
    .m_axi_rvalid    ( own_m_rvalid ),
    .m_axi_rready    ( own_m_rready ),
    .m_axi_rdata     ( own_m_rdata ),
    .m_axi_rresp     ( own_m_rresp ),
    .m_axi_rlast     ( own_m_rlast ),
    .emmc_rstn       ( ),                    // the eMMC's reset stays the control register's (slot 5)
    .emmc_clk_HI     ( own_clk_HI ),
    .emmc_clk_LO     ( own_clk_LO ),
    .emmc_cmd_OUT_HI ( own_cmd_OUT_HI ),
    .emmc_cmd_OUT_LO ( own_cmd_OUT_LO ),
    .emmc_cmd_OE     ( own_cmd_OE ),
    .emmc_cmd_IN_HI  ( emmc_cmd_IN_HI ),
    .emmc_cmd_IN_LO  ( emmc_cmd_IN_LO ),
    .emmc_dat_OUT_HI ( own_dat_OUT_HI ),
    .emmc_dat_OUT_LO ( own_dat_OUT_LO ),
    .emmc_dat_OE     ( own_dat_OE ),
    .emmc_dat_IN_HI  ( emmc_dat_IN_HI ),
    .emmc_dat_IN_LO  ( emmc_dat_IN_LO ),
    .rx_clock        ( clk_200m_cal ),
    .probe_clock     ( clk_200m_probe ),
    .emmc_ds_IN_HI   ( emmc_ds_IN_HI ),
    .emmc_ds_IN_LO   ( emmc_ds_IN_LO ),
    .pll_SHIFT       ( own_pll_SHIFT ),
    .pll_SHIFT_SEL   ( own_pll_SHIFT_SEL ),
    .pll_SHIFT_ENA   ( own_pll_SHIFT_ENA )
);

// the pins, the PLL's phase shift and the receive clock's select: of the host that has them
assign emmc_clk_HI     = own_pins ? own_clk_HI     : efx_emmc_clk_HI;
assign emmc_clk_LO     = own_pins ? own_clk_LO     : efx_emmc_clk_LO;
assign emmc_cmd_OUT_HI = own_pins ? own_cmd_OUT_HI : efx_emmc_cmd_OUT_HI;
assign emmc_cmd_OUT_LO = own_pins ? own_cmd_OUT_LO : efx_emmc_cmd_OUT_LO;
assign emmc_cmd_OE     = own_pins ? own_cmd_OE     : efx_emmc_cmd_OE;
assign emmc_dat_OUT_HI = own_pins ? own_dat_OUT_HI : efx_emmc_dat_OUT_HI;
assign emmc_dat_OUT_LO = own_pins ? own_dat_OUT_LO : efx_emmc_dat_OUT_LO;
assign emmc_dat_OE     = own_pins ? own_dat_OE     : {8{emmc_dat_oe_w}};
assign pll_SHIFT       = own_pins ? own_pll_SHIFT     : efx_pll_SHIFT;
assign pll_SHIFT_SEL   = own_pins ? own_pll_SHIFT_SEL : efx_pll_SHIFT_SEL;
assign pll_SHIFT_ENA   = own_pins ? own_pll_SHIFT_ENA : efx_pll_SHIFT_ENA;

// the memory port: the bursts of the host that has it; the other sees nothing answer
assign gAXIM_s_awvalid[M_EMMC_HC]          = own_pins ? own_m_awvalid : efx_m_awvalid;
assign gAXIM_s_awaddr[M_EMMC_HC*32 +: 32]  = own_pins ? own_m_awaddr  : efx_m_awaddr;
assign gAXIM_s_awlen[M_EMMC_HC*8 +: 8]     = own_pins ? own_m_awlen   : efx_m_awlen;
assign gAXIM_s_awburst[M_EMMC_HC*2 +: 2]   = own_pins ? own_m_awburst : efx_m_awburst;
assign gAXIM_s_awsize[M_EMMC_HC*3 +: 3]    = own_pins ? own_m_awsize  : efx_m_awsize;
assign gAXIM_s_awcache[M_EMMC_HC*4 +: 4]   = own_pins ? 4'h0 : efx_m_awcache;
assign gAXIM_s_awlock[M_EMMC_HC*2 +: 2]    = own_pins ? 2'b00 : efx_m_awlock;
assign gAXIM_s_awprot[M_EMMC_HC*4 +: 3]    = own_pins ? 3'b000 : efx_m_awprot;
assign gAXIM_s_wdata[M_EMMC_HC*128 +: 128] = own_pins ? own_m_wdata   : efx_m_wdata;
assign gAXIM_s_wstrb[M_EMMC_HC*16 +: 16]   = own_pins ? own_m_wstrb   : efx_m_wstrb;
assign gAXIM_s_wlast[M_EMMC_HC]            = own_pins ? own_m_wlast   : efx_m_wlast;
assign gAXIM_s_wvalid[M_EMMC_HC]           = own_pins ? own_m_wvalid  : efx_m_wvalid;
assign gAXIM_s_bready[M_EMMC_HC]           = own_pins ? own_m_bready  : efx_m_bready;
assign gAXIM_s_arvalid[M_EMMC_HC]          = own_pins ? own_m_arvalid : efx_m_arvalid;
assign gAXIM_s_araddr[M_EMMC_HC*32 +: 32]  = own_pins ? own_m_araddr  : efx_m_araddr;
assign gAXIM_s_arlen[M_EMMC_HC*8 +: 8]     = own_pins ? own_m_arlen   : efx_m_arlen;
assign gAXIM_s_arsize[M_EMMC_HC*3 +: 3]    = own_pins ? own_m_arsize  : efx_m_arsize;
assign gAXIM_s_arburst[M_EMMC_HC*2 +: 2]   = own_pins ? own_m_arburst : efx_m_arburst;
assign gAXIM_s_arprot[M_EMMC_HC*4 +: 3]    = own_pins ? 3'b000 : efx_m_arprot;
assign gAXIM_s_arlock[M_EMMC_HC*2 +: 2]    = own_pins ? 2'b00 : efx_m_arlock;
assign gAXIM_s_arcache[M_EMMC_HC*4 +: 4]   = own_pins ? 4'h0 : efx_m_arcache;
assign gAXIM_s_rready[M_EMMC_HC]           = own_pins ? own_m_rready  : efx_m_rready;
assign efx_m_awready = ~own_pins & gAXIM_s_awready[M_EMMC_HC];
assign efx_m_wready  = ~own_pins & gAXIM_s_wready[M_EMMC_HC];
assign efx_m_bvalid  = ~own_pins & gAXIM_s_bvalid[M_EMMC_HC];
assign efx_m_bresp   = gAXIM_s_bresp[M_EMMC_HC*2 +: 2];
assign efx_m_arready = ~own_pins & gAXIM_s_arready[M_EMMC_HC];
assign efx_m_rvalid  = ~own_pins & gAXIM_s_rvalid[M_EMMC_HC];
assign efx_m_rdata   = gAXIM_s_rdata[M_EMMC_HC*128 +: 128];
assign efx_m_rlast   = gAXIM_s_rlast[M_EMMC_HC];
assign efx_m_rresp   = gAXIM_s_rresp[M_EMMC_HC*2 +: 2];
assign own_m_awready = own_pins & gAXIM_s_awready[M_EMMC_HC];
assign own_m_wready  = own_pins & gAXIM_s_wready[M_EMMC_HC];
assign own_m_bvalid  = own_pins & gAXIM_s_bvalid[M_EMMC_HC];
assign own_m_bresp   = gAXIM_s_bresp[M_EMMC_HC*2 +: 2];
assign own_m_arready = own_pins & gAXIM_s_arready[M_EMMC_HC];
assign own_m_rvalid  = own_pins & gAXIM_s_rvalid[M_EMMC_HC];
assign own_m_rdata   = gAXIM_s_rdata[M_EMMC_HC*128 +: 128];
assign own_m_rlast   = gAXIM_s_rlast[M_EMMC_HC];
assign own_m_rresp   = gAXIM_s_rresp[M_EMMC_HC*2 +: 2];
assign gAXIM_s_awprot[MTSE*4 + 3]      = 1'b0;
assign gAXIM_s_arprot[MTSE*4 + 3]      = 1'b0;
assign gAXIM_s_awlock[MTSE*2 + 1]      = 1'b0;
assign gAXIM_s_arlock[MTSE*2 + 1]      = 1'b0;

// ---------------------------------------------------------------------------------------------- soft logic block
wire [3:0]  spi_ss;
wire [3:0]  gpio_write;
wire [3:0]  gpio_write_enable;
wire        axiAInterrupt_slb;
wire [31:0] psu_apb_PADDR;
wire        psu_apb_PSEL;
wire        psu_apb_PENABLE;
wire        psu_apb_PWRITE;
wire [31:0] psu_apb_PWDATA;
wire [31:0] psu_apb_PRDATA;
wire        psu_apb_PREADY;
wire        psu_apb_PSLVERROR;

assign system_spi_0_io_ss[0] = spi_ss[0];
assign axiAInterrupt         = axiAInterrupt_slb;

hard_soc u_hard_soc (
    .io_peripheralClk                   ( io_peripheralClk ),
    .io_peripheralReset                 ( io_peripheralReset ),
    .io_asyncReset                      ( io_asyncReset_soc ),
    .io_gpio_sw_n                       ( 1'b1 ),
    .pll_peripheral_locked              ( pll_peripheral_locked ),
    .pll_system_locked                  ( pll_system_locked ),
    .jtagCtrl_capture                   ( jtagCtrl_capture ),
    .jtagCtrl_enable                    ( jtagCtrl_enable ),
    .jtagCtrl_reset                     ( jtagCtrl_reset ),
    .jtagCtrl_shift                     ( jtagCtrl_shift ),
    .jtagCtrl_tdi                       ( jtagCtrl_tdi ),
    .jtagCtrl_tdo                       ( jtagCtrl_tdo ),
    .jtagCtrl_update                    ( jtagCtrl_update ),
    .ut_jtagCtrl_capture                ( ut_jtagCtrl_capture ),
    .ut_jtagCtrl_enable                 ( ut_jtagCtrl_enable ),
    .ut_jtagCtrl_reset                  ( ut_jtagCtrl_reset ),
    .ut_jtagCtrl_shift                  ( ut_jtagCtrl_shift ),
    .ut_jtagCtrl_tdi                    ( ut_jtagCtrl_tdi ),
    .ut_jtagCtrl_tdo                    ( ut_jtagCtrl_tdo ),
    .ut_jtagCtrl_update                 ( ut_jtagCtrl_update ),
    .system_spi_0_io_data_0_read        ( system_spi_0_io_data_0_read ),
    .system_spi_0_io_data_0_write       ( system_spi_0_io_data_0_write ),
    .system_spi_0_io_data_0_writeEnable ( system_spi_0_io_data_0_writeEnable ),
    .system_spi_0_io_data_1_read        ( system_spi_0_io_data_1_read ),
    .system_spi_0_io_data_1_write       ( system_spi_0_io_data_1_write ),
    .system_spi_0_io_data_1_writeEnable ( system_spi_0_io_data_1_writeEnable ),
    .system_spi_0_io_data_2_read        ( system_spi_0_io_data_2_read ),
    .system_spi_0_io_data_2_write       ( system_spi_0_io_data_2_write ),
    .system_spi_0_io_data_2_writeEnable ( system_spi_0_io_data_2_writeEnable ),
    .system_spi_0_io_data_3_read        ( system_spi_0_io_data_3_read ),
    .system_spi_0_io_data_3_write       ( system_spi_0_io_data_3_write ),
    .system_spi_0_io_data_3_writeEnable ( system_spi_0_io_data_3_writeEnable ),
    .system_spi_0_io_sclk_write         ( system_spi_0_io_sclk_write ),
    .system_spi_0_io_ss                 ( spi_ss ),
    .system_uart_0_io_rxd               ( system_uart_0_io_rxd ),
    .system_uart_0_io_txd               ( system_uart_0_io_txd ),
    .system_gpio_0_io_read              ( gpio_write ),
    .system_gpio_0_io_write             ( gpio_write ),
    .system_gpio_0_io_writeEnable       ( gpio_write_enable ),
    .cfg_done                           ( cfg_done ),
    .cfg_start                          ( cfg_start ),
    .cfg_sel                            ( cfg_sel ),
    .cfg_reset                          ( cfg_reset ),
    .axiAInterrupt                      ( axiAInterrupt_slb ),
    .axiA_awaddr                        ( gAXIS_m_awaddr[SLB*32 +: 32] ),
    .axiA_awlen                         ( gAXIS_m_awlen[SLB*8 +: 8] ),
    .axiA_awsize                        ( gAXIS_m_awsize[SLB*3 +: 3] ),
    .axiA_awburst                       ( gAXIS_m_awburst[SLB*2 +: 2] ),
    .axiA_awlock                        ( gAXIS_m_awlock[SLB*2] ),
    .axiA_awcache                       ( gAXIS_m_awcache[SLB*4 +: 4] ),
    .axiA_awprot                        ( gAXIS_m_awprot[SLB*3 +: 3] ),
    .axiA_awqos                         ( gAXIS_m_awqos[SLB*4 +: 4] ),
    .axiA_awregion                      ( gAXIS_m_awregion[SLB*4 +: 4] ),
    .axiA_awvalid                       ( gAXIS_m_awvalid[SLB] ),
    .axiA_awready                       ( gAXIS_m_awready[SLB] ),
    .axiA_wdata                         ( gAXIS_m_wdata[SLB*32 +: 32] ),
    .axiA_wstrb                         ( gAXIS_m_wstrb[SLB*4 +: 4] ),
    .axiA_wvalid                        ( gAXIS_m_wvalid[SLB] ),
    .axiA_wlast                         ( gAXIS_m_wlast[SLB] ),
    .axiA_wready                        ( gAXIS_m_wready[SLB] ),
    .axiA_bresp                         ( gAXIS_m_bresp[SLB*2 +: 2] ),
    .axiA_bvalid                        ( gAXIS_m_bvalid[SLB] ),
    .axiA_bready                        ( gAXIS_m_bready[SLB] ),
    .axiA_araddr                        ( gAXIS_m_araddr[SLB*32 +: 32] ),
    .axiA_arlen                         ( gAXIS_m_arlen[SLB*8 +: 8] ),
    .axiA_arsize                        ( gAXIS_m_arsize[SLB*3 +: 3] ),
    .axiA_arburst                       ( gAXIS_m_arburst[SLB*2 +: 2] ),
    .axiA_arlock                        ( gAXIS_m_arlock[SLB*2] ),
    .axiA_arcache                       ( gAXIS_m_arcache[SLB*4 +: 4] ),
    .axiA_arprot                        ( gAXIS_m_arprot[SLB*3 +: 3] ),
    .axiA_arqos                         ( gAXIS_m_arqos[SLB*4 +: 4] ),
    .axiA_arregion                      ( gAXIS_m_arregion[SLB*4 +: 4] ),
    .axiA_arvalid                       ( gAXIS_m_arvalid[SLB] ),
    .axiA_arready                       ( gAXIS_m_arready[SLB] ),
    .axiA_rdata                         ( gAXIS_m_rdata[SLB*32 +: 32] ),
    .axiA_rresp                         ( gAXIS_m_rresp[SLB*2 +: 2] ),
    .axiA_rlast                         ( gAXIS_m_rlast[SLB] ),
    .axiA_rvalid                        ( gAXIS_m_rvalid[SLB] ),
    .axiA_rready                        ( gAXIS_m_rready[SLB] ),
    .userInterruptA                     ( userInterruptA ),
    .userInterruptB                     ( userInterruptB ),
    .userInterruptC                     ( userInterruptC ),
    .userInterruptD                     ( userInterruptD ),
    .userInterruptE                     ( userInterruptE ),
    // APB slave 0: the PSU's register bus and the scope's DMA
    .io_apbSlave_0_PADDR                ( psu_apb_PADDR ),
    .io_apbSlave_0_PENABLE              ( psu_apb_PENABLE ),
    .io_apbSlave_0_PRDATA               ( psu_apb_PRDATA ),
    .io_apbSlave_0_PREADY               ( psu_apb_PREADY ),
    .io_apbSlave_0_PSEL                 ( psu_apb_PSEL ),
    .io_apbSlave_0_PSLVERROR            ( psu_apb_PSLVERROR ),
    .io_apbSlave_0_PWDATA               ( psu_apb_PWDATA ),
    .io_apbSlave_0_PWRITE               ( psu_apb_PWRITE ),
    // APB slave 2: the Ethernet DMA's registers
    .io_apbSlave_2_PADDR                ( tse_dma_PADDR ),
    .io_apbSlave_2_PENABLE              ( tse_dma_PENABLE ),
    .io_apbSlave_2_PRDATA               ( tse_dma_PRDATA ),
    .io_apbSlave_2_PREADY               ( tse_dma_PREADY ),
    .io_apbSlave_2_PSEL                 ( tse_dma_PSEL ),
    .io_apbSlave_2_PSLVERROR            ( tse_dma_PSLVERROR ),
    .io_apbSlave_2_PWDATA               ( tse_dma_PWDATA ),
    .io_apbSlave_2_PWRITE               ( tse_dma_PWRITE ),
    .system_watchdog_hardPanic_reset    ( watchdog_reset )
);

// ---------------------------------------------------------------------------------------------- interrupts
assign userInterruptF = 1'b0;
assign userInterruptG = 1'b0;
assign userInterruptH = 1'b0;
assign userInterruptI = 1'b0;
assign userInterruptJ = 1'b0;
assign userInterruptK = 1'b0;
assign userInterruptL = 1'b0;
assign userInterruptM = 1'b0;
assign userInterruptN = 1'b0;
assign userInterruptO = 1'b0;
assign userInterruptP = 1'b0;
assign userInterruptQ = dma_interrupts[0];
assign userInterruptR = dma_interrupts[1];
assign userInterruptS = 1'b0;
assign userInterruptT = 1'b0;
assign userInterruptU = emmc_int;
assign userInterruptV = own_int;      // the eMMC host of our own
assign userInterruptW = 1'b0;
assign userInterruptX = 1'b0;

// ---------------------------------------------------------------------------------------------- the PSU logic
// APB slave 0: its lower half the register bus (the VHDL top level takes it across to the PSU logic's clock); the
// upper half, where the scope's DMA was, reads 0 and takes writes without effect
wire        to_dma = psu_apb_PADDR[15];
assign psu_apb_PRDATA    = to_dma ? 32'd0 : regs_PRDATA;
assign psu_apb_PREADY    = to_dma ? 1'b1  : regs_PREADY;
assign psu_apb_PSLVERROR = to_dma ? 1'b0  : regs_PSLVERROR;
assign regs_PSEL    = psu_apb_PSEL & ~to_dma;
assign regs_PENABLE = psu_apb_PENABLE;
assign regs_PWRITE  = psu_apb_PWRITE;
assign regs_PADDR   = {1'b0, psu_apb_PADDR[14:0]};
assign regs_PWDATA  = psu_apb_PWDATA;

// the scope's ring writer (fpga/source/axi_master/ring_writer.vhd, in the top level) as the DDR interconnect's
// master M_SCOPE: it writes the capture ring itself (there was an Efinix DMA here, fed by a stream, until
// 2026-12-05)
assign gAXIM_s_awvalid[M_SCOPE] = scope_awvalid;
assign gAXIM_s_awaddr[M_SCOPE*32 +: 32] = scope_awaddr;
assign gAXIM_s_awlen[M_SCOPE*8 +: 8] = scope_awlen;
assign gAXIM_s_awsize[M_SCOPE*3 +: 3] = scope_awsize;
assign gAXIM_s_awburst[M_SCOPE*2 +: 2] = scope_awburst;
assign gAXIM_s_wvalid[M_SCOPE] = scope_wvalid;
assign gAXIM_s_wdata[M_SCOPE*128 +: 128] = scope_wdata;
assign gAXIM_s_wstrb[M_SCOPE*16 +: 16] = scope_wstrb;
assign gAXIM_s_wlast[M_SCOPE] = scope_wlast;
assign gAXIM_s_bready[M_SCOPE] = scope_bready;
assign gAXIM_s_arvalid[M_SCOPE] = scope_arvalid;
assign gAXIM_s_araddr[M_SCOPE*32 +: 32] = scope_araddr;
assign gAXIM_s_arlen[M_SCOPE*8 +: 8] = scope_arlen;
assign gAXIM_s_arsize[M_SCOPE*3 +: 3] = scope_arsize;
assign gAXIM_s_arburst[M_SCOPE*2 +: 2] = scope_arburst;
assign gAXIM_s_rready[M_SCOPE] = scope_rready;
assign scope_awready = gAXIM_s_awready[M_SCOPE];
assign scope_wready = gAXIM_s_wready[M_SCOPE];
assign scope_bvalid = gAXIM_s_bvalid[M_SCOPE];
assign scope_bresp = gAXIM_s_bresp[M_SCOPE*2 +: 2];
assign scope_arready = gAXIM_s_arready[M_SCOPE];
assign scope_rvalid = gAXIM_s_rvalid[M_SCOPE];
assign scope_rdata = gAXIM_s_rdata[M_SCOPE*128 +: 128];
assign scope_rresp = gAXIM_s_rresp[M_SCOPE*2 +: 2];
assign scope_rlast = gAXIM_s_rlast[M_SCOPE];
assign gAXIM_s_awlock[M_SCOPE*2 +: 2]   = 2'b00;
assign gAXIM_s_awcache[M_SCOPE*4 +: 4] = 4'h0;
assign gAXIM_s_awprot[M_SCOPE*4 +: 4] = 4'h0;
assign gAXIM_s_awqos[M_SCOPE*4 +: 4] = 4'h0;
assign gAXIM_s_awregion[M_SCOPE*4 +: 4] = 4'h0;
assign gAXIM_s_arlock[M_SCOPE*2 +: 2]   = 2'b00;
assign gAXIM_s_arcache[M_SCOPE*4 +: 4] = 4'h0;
assign gAXIM_s_arprot[M_SCOPE*4 +: 4] = 4'h0;
assign gAXIM_s_arqos[M_SCOPE*4 +: 4] = 4'h0;
assign gAXIM_s_arregion[M_SCOPE*4 +: 4] = 4'h0;

// LED0 blinks at 1.5 Hz from the peripheral clock (configured, PLL_BL1 running); LED1 is GPIO0 bit 0
reg [26:0] blink_counter = 27'd0;
always @(posedge io_peripheralClk)
    blink_counter <= blink_counter + 1'b1;
assign led0_n = blink_counter[26];
assign led1_n = ~(gpio_write[0] & gpio_write_enable[0]);

endmodule
