`include "ddr3_parameter.vh"
`define Efinity_Debug
module ddr3_example_top #
(
parameter                       RANK_RATIO         = 1,       // # of unique CS outputs per rank
parameter                       CK_RATIO           = `CK_RATIO, 
parameter                       ASYN_AXI_CLK       = `ASYN_AXI_CLK, 
parameter                       RANKS              = `RANKS,
parameter                       CK_WIDTH           = `CK_WIDTH,       // # of CK/CK# outputs to memory   
parameter                       CKE_WIDTH          = `CKE_WIDTH,       // # of cke outputs
parameter                       CS_WIDTH           = `CS_WIDTH,       // # of unique CS outputs
parameter                       BANK_WIDTH         = `BANK_WIDTH,       // # of bank bits
parameter                       ROW_WIDTH          = `ROW_WIDTH,       // DRAM address bus width
parameter                       COL_WIDTH          = `COL_WIDTH,      // column address width
parameter                       DM_WIDTH           = `DM_WIDTH,       // # of DM (data mask)
parameter                       DQS_WIDTH          = `DQS_WIDTH,       // # of DQS (strobe)
parameter                       DQ_WIDTH           = `DQ_WIDTH,      // # of DQ (data)
parameter                       ODT_WIDTH          = `ODT_WIDTH,
parameter                       DQ_CNT_WIDTH       = `DQ_CNT_WIDTH,       // = ceil(log2(DQ_WIDTH))
parameter                       DQS_CNT_WIDTH      = `DQS_CNT_WIDTH,       // = ceil(log2(DQS_WIDTH))  
parameter                       DRAM_WIDTH         = `DRAM_WIDTH,       // # of DQ per DQS   
parameter                       DATA_WIDTH         = `DATA_WIDTH,
parameter                       ADDR_WIDTH         = `ADDR_WIDTH,    
parameter                       AXI_ID_WIDTH       = `AXI_ID_WIDTH,
parameter                       AXI_ADDR_WIDTH     = `AXI_ADDR_WIDTH,
parameter                       AXI_DATA_WIDTH     = `AXI_DATA_WIDTH
)
(

   // Extension board loader

   input lvds_rx_d0_RX_DATA,lvds_rx_d1_RX_DATA,lvds_rx_d2_RX_DATA,lvds_rx_d3_RX_DATA,
   output lvds_rx_d0_RX_ENA,lvds_rx_d1_RX_ENA,lvds_rx_d2_RX_ENA,lvds_rx_d3_RX_ENA,
   input load_strobe_n,load_reset_n,load_uart_rx,
   output load_ready_n,load_uart_tx,
   // Clock and reset ports
   input hdmi_tx_locked, input hdmi_tx_slow_clk, input hdmi_tx_fast_clk,
   output [9:0] tmds_data0_o,tmds_data1_o,tmds_data2_o,tmds_clk_o,
   output tmds_data0_TX_OE,tmds_data1_TX_OE,tmds_data2_TX_OE,tmds_clk_TX_OE,
   output tmds_data0_TX_RST,tmds_data1_TX_RST,tmds_data2_TX_RST,tmds_clk_TX_RST,
   input                              axi_clk,      
   input                              core_clk,     // CORE CLK @ 100MHz
   input                              sdram_clk,    // SDRAM CK @ 400MHz
   input                              rx_cal_clk,   // SDRAM CK @ 400MHz
   input                              tx_cal_clk,   // SDRAM CK @ 400MHz
   input                              tx_cal_clk_90edge,   // SDRAM CK @ 400MHz
   input                              pll_locked,
   input                              user_pll_locked,
  //  input                              peripheralClk,
   //&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&
   output  wire                       system_uart_0_io_txd,
   input                              system_uart_0_io_rxd,   
   input  [3:0]                       soc_gpio_IN,
   output [3:0]                       soc_gpio_OUT,
   output [3:0]                       soc_gpio_OE,
   // Ti60 internal reconfiguration. Board KEY0 is soc_gpio_IN[0], active low.
   (* syn_peri_port = 0 *) input      cfg_ERROR,
   (* syn_peri_port = 0 *) output [1:0] cfg_CBSEL,
   (* syn_peri_port = 0 *) output     cfg_CONFIG,
   (* syn_peri_port = 0 *) output     cfg_ENA,
    // debug core ports
`ifdef  Efinity_Debug  //&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&& 
`ifdef SOFT_JTAG
  input                               io_jtag_tms,
  input                               io_jtag_tdi,
  output  wire                        io_jtag_tdo,
  input                               io_jtag_tck,
`else
  input                               jtag_inst1_CAPTURE ,
  input                               jtag_inst1_DRCK    ,
  input                               jtag_inst1_RESET   ,
  input                               jtag_inst1_RUNTEST ,
  input                               jtag_inst1_SEL     ,
  input                               jtag_inst1_SHIFT   ,
  input                               jtag_inst1_TCK     ,
  input                               jtag_inst1_TDI     ,
  input                               jtag_inst1_TMS     ,
  input                               jtag_inst1_UPDATE  ,
  output                              jtag_inst1_TDO     ,
`endif 

`endif  //&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&&
   // PLL status flags  
   output [2:0]                       pll_shift,  
   output [4:0]                       pll_shift_sel,
   output                             pll_shift_ena,  
   // memory interface ports
   output                             ddr_ck_hi,
   output                             ddr_ck_lo,
   output                             ddr_reset_n,
   output [CKE_WIDTH-1:0]             ddr_cke,     
   output [ROW_WIDTH-1:0]             ddr_addr,
   output [BANK_WIDTH-1:0]            ddr_ba,
   output                             ddr_cas_n,

   output [CS_WIDTH*RANK_RATIO-1:0]   ddr_cs_n,
   output                             ddr_ras_n,
   output                             ddr_we_n,
   
   input  [DQS_WIDTH-1:0]             ddr_dqs_in_hi,
   input  [DQS_WIDTH-1:0]             ddr_dqs_in_lo,
   input  [DQ_WIDTH-1:0]              ddr_dq_in_hi,
   input  [DQ_WIDTH-1:0]              ddr_dq_in_lo,
   
   output [DQS_WIDTH-1:0]             ddr_dqs_oe,
   output [DQS_WIDTH-1:0]             ddr_dqs_oe_n,
   output [DQ_WIDTH-1:0]              ddr_dq_oe,  
   output [DQS_WIDTH-1:0]             ddr_dqs_out_hi,
   output [DQS_WIDTH-1:0]             ddr_dqs_out_lo,
   output [DQ_WIDTH-1:0]              ddr_dq_out_hi,
   output [DQ_WIDTH-1:0]              ddr_dq_out_lo,
   output [DM_WIDTH-1:0]              ddr_dm_hi,
   output [DM_WIDTH-1:0]              ddr_dm_lo,
   output [ODT_WIDTH-1:0]             ddr_odt,

   input                              system_spi_0_io_data_0_IN,
   input                              system_spi_0_io_data_1_IN,
   input                              system_spi_0_io_sclk_IN,
   input                              system_spi_0_io_ss_IN,
   output                             system_spi_0_io_ss,
   output                             system_spi_0_io_ss_OE,
   output                             system_spi_0_io_sclk_write,
   output                             system_spi_0_io_sclk_OE,
   output                             system_spi_0_io_data_0_OUT,
   output                             system_spi_0_io_data_0_OE,
   output                             system_spi_0_io_data_1_OUT,
   output                             system_spi_0_io_data_1_OE

   );
    // PCXT core + DDR3 + UART BIOS loader on the verified board template.
    ti486_board_core u_core (
        .clk_g(core_clk),
        .axi_clk(core_clk),
        .core_clk(core_clk),
        .sdram_clk(sdram_clk),
        .rx_cal_clk(rx_cal_clk),
        .tx_cal_clk(tx_cal_clk),
        .tx_cal_clk_90edge(tx_cal_clk_90edge),
        .s1(1'b1),
        .UART_RXD(system_uart_0_io_rxd),
        .UART_TXD(system_uart_0_io_txd),
        .load_uart_rx(load_uart_rx),
        .load_uart_tx(load_uart_tx),
        .load_strobe_n(load_strobe_n), .load_reset_n(load_reset_n),
        .lvds_rx_data({lvds_rx_d3_RX_DATA,lvds_rx_d2_RX_DATA,lvds_rx_d1_RX_DATA,lvds_rx_d0_RX_DATA}), .load_ready_n(load_ready_n),
        .led(led_w), .vga_color(), .vga_hs(), .vga_vs(), .speaker(), .fdd_req(),
        .hdmi_tx_slow_clk(hdmi_tx_slow_clk), .hdmi_tx_fast_clk(hdmi_tx_fast_clk),
        .pll_shift(pll_shift), .pll_shift_sel(pll_shift_sel), .pll_shift_ena(pll_shift_ena),
        .pll_locked(pll_locked), .user_pll_locked(user_pll_locked), .hdmi_tx_locked(hdmi_tx_locked),
        .tmds_data0_o(tmds_data0_o), .tmds_data1_o(tmds_data1_o), .tmds_data2_o(tmds_data2_o), .tmds_clk_o(tmds_clk_o),
        .MGMT_ADDR(16'd0), .MGMT_WE(1'b0), .MGMT_RE(1'b0), .MGMT_WDATA(16'd0), .MGMT_RDATA(),
        .KBD_DATA(8'd0), .KBD_VALID(1'b0),
        .ddr_ck_hi(ddr_ck_hi), .ddr_ck_lo(ddr_ck_lo), .ddr_reset_n(ddr_reset_n),
        .ddr_cke(ddr_cke), .ddr_addr(ddr_addr), .ddr_ba(ddr_ba),
        .ddr_cas_n(ddr_cas_n), .ddr_cs_n(ddr_cs_n), .ddr_ras_n(ddr_ras_n), .ddr_we_n(ddr_we_n),
        .ddr_dqs_in_hi(ddr_dqs_in_hi), .ddr_dqs_in_lo(ddr_dqs_in_lo),
        .ddr_dq_in_hi(ddr_dq_in_hi), .ddr_dq_in_lo(ddr_dq_in_lo),
        .ddr_dqs_oe(ddr_dqs_oe), .ddr_dqs_oe_n(ddr_dqs_oe_n), .ddr_dq_oe(ddr_dq_oe),
        .ddr_dqs_out_hi(ddr_dqs_out_hi), .ddr_dqs_out_lo(ddr_dqs_out_lo),
        .ddr_dq_out_hi(ddr_dq_out_hi), .ddr_dq_out_lo(ddr_dq_out_lo),
        .ddr_dm_hi(ddr_dm_hi), .ddr_dm_lo(ddr_dm_lo), .ddr_odt(ddr_odt),
        .ds_clk(), .ds_miso(1'b0), .ds_mosi(), .ds_cs(), .ds_clk2(), .ds_miso2(1'b0), .ds_mosi2(), .ds_cs2(),
        .O_sdram_clk(), .O_sdram_cke(), .O_sdram_cs_n(), .O_sdram_cas_n(), .O_sdram_ras_n(), .O_sdram_wen_n(),
        .O_sdram_addr(), .O_sdram_ba(), .O_sdram_dqm(), .tmds_clk_n(), .tmds_clk_p(), .tmds_d_n(), .tmds_d_p()
    );


    assign tmds_data0_TX_OE=1'b1; assign tmds_data1_TX_OE=1'b1; assign tmds_data2_TX_OE=1'b1; assign tmds_clk_TX_OE=1'b1;
    assign tmds_data0_TX_RST=1'b0; assign tmds_data1_TX_RST=1'b0; assign tmds_data2_TX_RST=1'b0; assign tmds_clk_TX_RST=1'b0;
    wire [7:0] led_w; assign soc_gpio_OUT=led_w[3:0]; assign soc_gpio_OE=4'hF;
    assign cfg_CBSEL=2'd0; assign cfg_CONFIG=1'b0; assign cfg_ENA=1'b0;

    // load_ready_n driven by core loader
    assign lvds_rx_d0_RX_ENA=1'b1; assign lvds_rx_d1_RX_ENA=1'b1; assign lvds_rx_d2_RX_ENA=1'b1; assign lvds_rx_d3_RX_ENA=1'b1;
    assign system_spi_0_io_ss=1'b1; assign system_spi_0_io_ss_OE=1'b0;
    assign system_spi_0_io_sclk_write=1'b0; assign system_spi_0_io_sclk_OE=1'b0;
    assign system_spi_0_io_data_0_OUT=1'b0; assign system_spi_0_io_data_0_OE=1'b0;
    assign system_spi_0_io_data_1_OUT=1'b0; assign system_spi_0_io_data_1_OE=1'b0;
    reg [7:0] jtag_dummy;
    always @(posedge core_clk) jtag_dummy <= {jtag_dummy[6:0], jtag_inst1_TDI};
    assign jtag_inst1_TDO = jtag_dummy[7];
endmodule











