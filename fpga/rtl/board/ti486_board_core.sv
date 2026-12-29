/*
 * PCXT_MiSTer ported to Tang FPGA
 *
 * nand2mario, April 2025
 */

module ti486_board_core (
    input clk_g,
    input axi_clk,
    input core_clk,
    input sdram_clk,
    input rx_cal_clk,
    input tx_cal_clk,
    input tx_cal_clk_90edge,                    // crystal clock

    input s1,

	input UART_RXD,
	output UART_TXD,
    input  load_uart_rx,     // STM32 link (BIOS/floppy/kbd), from extension board
    output load_uart_tx,
    input  load_strobe_n, input load_reset_n, input [3:0] lvds_rx_data, output load_ready_n,

    output [7:0] led,

    // P0 observation ports (keep video/audio/interrupt logic from being pruned)
    output [3:0] vga_color,
    output       vga_hs,
    output       vga_vs,
    input        hdmi_tx_slow_clk,
    input        hdmi_tx_fast_clk,
    input        pll_locked,
    input        user_pll_locked,
    input        hdmi_tx_locked,
    output [9:0] tmds_data0_o,
    output [9:0] tmds_data1_o,
    output [9:0] tmds_data2_o,
    output [9:0] tmds_clk_o,
    output       speaker,
    output [1:0] fdd_req,
    output [2:0] pll_shift,
    output [4:0] pll_shift_sel,
    output       pll_shift_ena,

    // P0 external management / keyboard inputs (prevent floppy/PS2 pruning)
    input [15:0] MGMT_ADDR,
    input        MGMT_WE,
    input        MGMT_RE,
    input [15:0] MGMT_WDATA,
    output [15:0] MGMT_RDATA,
    input [7:0]  KBD_DATA,
    input        KBD_VALID,

    // DDR3 physical interface (MT41J128M16JT-125, 16-bit)
    output        ddr_ck_hi,
    output        ddr_ck_lo,
    output        ddr_reset_n,
    output [0:0]  ddr_cke,
    output [13:0] ddr_addr,
    output [2:0]  ddr_ba,
    output        ddr_cas_n,
    output [0:0]  ddr_cs_n,
    output        ddr_ras_n,
    output        ddr_we_n,
    input  [1:0]  ddr_dqs_in_hi,
    input  [1:0]  ddr_dqs_in_lo,
    input  [15:0] ddr_dq_in_hi,
    input  [15:0] ddr_dq_in_lo,
    output [1:0]  ddr_dqs_oe,
    output [1:0]  ddr_dqs_oe_n,
    output [15:0] ddr_dq_oe,
    output [1:0]  ddr_dqs_out_hi,
    output [1:0]  ddr_dqs_out_lo,
    output [15:0] ddr_dq_out_hi,
    output [15:0] ddr_dq_out_lo,
    output [1:0]  ddr_dm_hi,
    output [1:0]  ddr_dm_lo,
    output [0:0]  ddr_odt,

    // dualshock controller
    output ds_clk,
    input ds_miso,
    output ds_mosi,
    output ds_cs,
    output ds_clk2,
    input ds_miso2,
    output ds_mosi2,
    output ds_cs2,

`ifdef VERILATOR
    input [7:0] kbd_data,           // PS2 keyboard data
    input kbd_req,                  // PS2 new data byte toggle
`endif

	// SDRAM
    output O_sdram_clk,
    output O_sdram_cke,
    output O_sdram_cs_n,            // chip select
    output O_sdram_cas_n,           // columns address select
    output O_sdram_ras_n,           // row address select
    output O_sdram_wen_n,           // write enable
    output [12:0] O_sdram_addr,     // multiplexed address bus
    output [1:0] O_sdram_ba,        // two banks
    output [1:0] O_sdram_dqm,

    // HDMI TX
   output       tmds_clk_n,
   output       tmds_clk_p,
   output [2:0] tmds_d_n,
   output [2:0] tmds_d_p
);

//////////////////////////////////////////////////////////////////
// Ti486 board core: 486 SoC (system_ti486) + Ti60 DDR3 controller.
// Reuses the proven DDR3 reset/calibration sequence from the PCXT port.
//////////////////////////////////////////////////////////////////
    wire clk_sys = core_clk;          // 486 SoC main clock (same domain as AXI)
    // UART ownership passes from the geometry receiver to the BIOS loader,
    // then to runtime TF/keyboard traffic. Keep the BIOS FIFO idle until ACK.
    wire img_loaded;
    wire uart_rx = img_loaded ? load_uart_rx : 1'b1;
    wire load_uart_tx_o;
    wire [95:0] ldr_pad0;
    wire base_reset = ~ddr_cal_done_i; // hold CPU until DDR3 calibrated

    // ---- DDR3 startup reset (proven Game/PCXT design; simple, stable) ----
    localparam [19:0] DDR_CNT_INIT = 20'd300000;
    reg  [19:0] ddr_rst_cnt = 20'd0;
    wire        ddr_rst_pll_ok = pll_locked & user_pll_locked;
    always @(posedge core_clk or negedge ddr_rst_pll_ok) begin
        if (!ddr_rst_pll_ok)                  ddr_rst_cnt <= 20'd0;
        else if (ddr_rst_cnt != DDR_CNT_INIT) ddr_rst_cnt <= ddr_rst_cnt + 20'd1;
    end
    wire ddr_rstn = (ddr_rst_cnt == DDR_CNT_INIT);
    wire [6:0] ddr_init_state;
    wire       ddr_cal_done_i;

    // After ~12s (boot has written BIOS), lock the CPU/SoC in reset so m0 is idle
    // and the m1 backend read of 0xF0000 is free of concurrent-access artifacts.
    reg [31:0] lock_cnt = 32'd0; reg lock = 1'b0;
    always @(posedge core_clk) if (ddr_cal_done_i && !lock) begin
        if (lock_cnt >= 32'd1_200_000_000) lock <= 1'b1; else lock_cnt <= lock_cnt + 1'b1;
    end
    wire reset = base_reset;   // (lock disabled; boot must run to capture first write)

    // ---- 486 SoC inputs (constants for now) ----
    wire [27:0] clock_rate      = 28'd100_000_000;
    wire        clk_sdram_x2    = core_clk;   // unused by DDR3 backend
    wire [1:0]  floppy_wp       = 2'b00;
    wire        refresh_allowed = 1'b1;
    wire [7:0]  kbd_data;
    wire        kbd_data_valid;
    wire        rx_done_o, rx_idle_o; wire [7:0] rx_data_o; wire boot_done_o;
    wire kbd_host_data_clear;
    wire [8:0] kbd_host_data;
    ti486_keyboard u_keyboard (
        .clk(core_clk), .reset(!boot_done_o || reset),
        .rx_valid(rx_done_o && rx_idle_o), .rx_data(rx_data_o),
        .host(kbd_host_data), .host_clear(kbd_host_data_clear),
        .data(kbd_data), .valid(kbd_data_valid)
    );
    wire [7:0] mouse_data;
    wire mouse_data_valid, mouse_host_cmd_clear, mouse_tx_empty;
    wire [8:0] mouse_host_cmd;
    ti486_mouse u_mouse (
        .clk(core_clk), .reset(!boot_done_o || reset),
        .rx_valid(rx_done_o && rx_idle_o), .rx_data(rx_data_o),
        .host(mouse_host_cmd), .host_clear(mouse_host_cmd_clear),
        .tx_empty(mouse_tx_empty), .data(mouse_data), .valid(mouse_data_valid)
    );
    wire [5:0]  bootcfg         = 6'd0;
    wire        uma_ram         = 1'b0;
    wire        clk_vga         = core_clk;   // TODO: real pixel clock later
    wire [27:0] clock_rate_vga  = 28'd25_175_000;
    wire        video_f60       = 1'b0;
    wire        video_fb_en     = 1'b0;
    wire        video_lores     = 1'b0;
    wire        video_border    = 1'b0;
    wire        clk_audio       = core_clk;
    wire        sound_fm_mode   = 1'b1;
    wire        sound_cms_en    = 1'b0;

    // ---- 486 SoC outputs ----
    wire [1:0]  fdd_request;
    wire [2:0]  ide0_request, ide1_request;
    wire        sd_clk, sd_cmd;
    wire [3:0]  sd_dat;

    wire [7:0]  dbg_uart_byte, syscfg;
    wire        dbg_uart_we;
    wire        video_ce, video_blank_n, video_hsync, video_vsync;
    wire [7:0]  video_r, video_g, video_b, video_pal_a;
    wire [17:0] video_pal_d;
    wire        video_pal_we;
    wire [19:0] video_start_addr;
    wire [8:0]  video_width, video_stride;
    wire [10:0] video_height;
    wire [3:0]  video_flags;
    wire        video_off, speaker_out;
    wire [15:0] sample_sb_l, sample_sb_r, sample_opl_l, sample_opl_r;
    wire [4:0]  vol_l, vol_r, vol_cd_l, vol_cd_r, vol_midi_l, vol_midi_r, vol_line_l, vol_line_r, vol_en;
    wire [1:0]  vol_spk;
    wire [2:0]  debug_boot_stage;
    wire        debug_sd_error, debug_bios_loaded, debug_vga_bios_sig_bad,
                debug_vga_bios_sig_checked, debug_first_instruction;

    // ---- AXI4 (486 SoC master <-> ddr3_top slave) ----
    wire [3:0]   m_axi_awid,  m_axi_arid,  m_axi_bid,  m_axi_rid;
    wire [27:0]  m_axi_awaddr, m_axi_araddr;
    wire [7:0]   m_axi_awlen,  m_axi_arlen;
    wire [2:0]   m_axi_awsize, m_axi_arsize;
    wire [1:0]   m_axi_awburst, m_axi_arburst;
    wire         m_axi_awvalid, m_axi_wlast, m_axi_wvalid, m_axi_bready;
    wire         m_axi_arvalid, m_axi_rready;
    wire [127:0] m_axi_wdata, m_axi_rdata;
    wire [15:0]  m_axi_wstrb;
    wire [1:0]   m_axi_bresp, m_axi_rresp;
    wire         m_axi_awready, m_axi_wready, m_axi_bvalid;
    wire         m_axi_arready, m_axi_rlast, m_axi_rvalid;

    // ---- AXI4 read master from the SoC's DDR-backed IDE disk reader (-> m1 read) ----
    wire [3:0]   d_axi_arid,  d_axi_rid;
    wire [27:0]  d_axi_araddr;
    wire [7:0]   d_axi_arlen;
    wire [2:0]   d_axi_arsize;
    wire [1:0]   d_axi_arburst;
    wire         d_axi_arvalid, d_axi_arready;
    wire [127:0] d_axi_rdata;
    wire [1:0]   d_axi_rresp;
    wire         d_axi_rlast, d_axi_rvalid, d_axi_rready;

    wire scan_en;
    wire [15:0] scan_addr;
    wire [3:0] scan_pal;
    wire [31:0] scan_planes;
    wire [17:0] scan_rgb;
    system_ti486 #(.SYS_FREQ(100_000_000)) u_soc (.*);

    // ------------------------------------------------------------------
    // Ti60 DDR3 controller (AXI4 slave)
    // ------------------------------------------------------------------
    ddr3_top u_ddr3 (
        .axi_clk(axi_clk),
        .core_clk(core_clk),
        .sdram_clk(sdram_clk),
        .rx_cal_clk(rx_cal_clk),
        .tx_cal_clk(tx_cal_clk),
        .tx_cal_clk_90edge(tx_cal_clk_90edge),
        .rstn(ddr_rstn),
        .pll_shift(pll_shift), .pll_shift_sel(pll_shift_sel), .pll_shift_ena(pll_shift_ena),
        .ddr_ck_hi(ddr_ck_hi), .ddr_ck_lo(ddr_ck_lo), .ddr_reset_n(ddr_reset_n),
        .ddr_cke(ddr_cke), .ddr_addr(ddr_addr), .ddr_ba(ddr_ba), .ddr_cas_n(ddr_cas_n),
        .ddr_cs_n(ddr_cs_n), .ddr_ras_n(ddr_ras_n), .ddr_we_n(ddr_we_n),
        .ddr_dqs_in_hi(ddr_dqs_in_hi), .ddr_dqs_in_lo(ddr_dqs_in_lo),
        .ddr_dq_in_hi(ddr_dq_in_hi), .ddr_dq_in_lo(ddr_dq_in_lo),
        .ddr_dqs_oe(ddr_dqs_oe), .ddr_dqs_oe_n(ddr_dqs_oe_n), .ddr_dq_oe(ddr_dq_oe),
        .ddr_dqs_out_hi(ddr_dqs_out_hi), .ddr_dqs_out_lo(ddr_dqs_out_lo),
        .ddr_dq_out_hi(ddr_dq_out_hi), .ddr_dq_out_lo(ddr_dq_out_lo),
        .ddr_dm_hi(ddr_dm_hi), .ddr_dm_lo(ddr_dm_lo), .ddr_odt(ddr_odt),
        .app_sr_req(1'b0), .app_sr_active(), .app_ref_req(1'b0), .app_ref_ack(),
        .app_zq_req(1'b0), .app_zq_ack(),
        .s_axi_awid(sax_awid), .s_axi_awaddr(sax_awaddr), .s_axi_awlen(sax_awlen),
        .s_axi_awsize(sax_awsize), .s_axi_awburst(sax_awburst), .s_axi_awlock(1'b0),
        .s_axi_awcache(4'd0), .s_axi_awprot(3'd0), .s_axi_awqos(4'd0),
        .s_axi_awvalid(sax_awvalid), .s_axi_awready(sax_awready),
        .s_axi_wdata(sax_wdata), .s_axi_wstrb(sax_wstrb), .s_axi_wlast(sax_wlast),
        .s_axi_wvalid(sax_wvalid), .s_axi_wready(sax_wready),
        .s_axi_bready(sax_bready), .s_axi_bid(sax_bid), .s_axi_bresp(sax_bresp), .s_axi_bvalid(sax_bvalid),
        .s_axi_arid(sax_arid), .s_axi_araddr(sax_araddr), .s_axi_arlen(sax_arlen),
        .s_axi_arsize(sax_arsize), .s_axi_arburst(sax_arburst), .s_axi_arlock(1'b0),
        .s_axi_arcache(4'd0), .s_axi_arprot(3'd0), .s_axi_arqos(4'd0),
        .s_axi_arvalid(sax_arvalid), .s_axi_arready(sax_arready), .s_axi_rready(sax_rready),
        .s_axi_rid(sax_rid), .s_axi_rdata(sax_rdata), .s_axi_rresp(sax_rresp),
        .s_axi_rlast(sax_rlast), .s_axi_rvalid(sax_rvalid),
        .wrlvl_dq_check(), .rd_level_dqs_check(), .rdlvl_shift(), .wrlvl_shift(),
        .init_cur_state(ddr_init_state), .idelay_ld(), .mpr_rdlvl_dly(), .ddr_debug_port(),
        .cal_done(ddr_cal_done_i)
    );

    // ---- board outputs (video not yet wired: drive idle) ----
    // ---- TEMP: sink ALL SoC outputs so the 486 logic is retained for resource check ----
    wire soc_alive = ^debug_boot_stage;
    assign led = {4'b0000, debug_boot_stage, soc_alive};
    assign vga_color      = 4'h0;
    assign vga_hs         = 1'b0;
    assign vga_vs         = 1'b0;
    assign speaker        = 1'b0;
    assign fdd_req        = 2'b00;

    assign tmds_clk_n     = 1'b1;
    assign tmds_clk_p     = 1'b0;
    assign tmds_d_n       = 3'b111;
    assign tmds_d_p       = 3'b000;

    wire ldr_tx; wire ldr_rx_g = img_loaded ? 1'b1 : load_uart_rx;   // loader owns UART only during image load
assign load_uart_tx = boot_done_o ? load_uart_tx_o : ldr_tx;
    assign ds_clk = 1'b0; assign ds_mosi = 1'b0; assign ds_cs = 1'b0;
    assign ds_clk2 = 1'b0; assign ds_mosi2 = 1'b0; assign ds_cs2 = 1'b0;
    assign O_sdram_clk = 1'b0; assign O_sdram_cke = 1'b0; assign O_sdram_cs_n = 1'b1;
    assign O_sdram_cas_n = 1'b1; assign O_sdram_ras_n = 1'b1; assign O_sdram_wen_n = 1'b1;
    assign O_sdram_addr = 13'd0; assign O_sdram_ba = 2'd0; assign O_sdram_dqm = 2'd0;
    assign MGMT_RDATA = 16'd0;

    // ================= DDR3 AXI arbiter (m0 CPU mainmem, m1 vga2hdmi) =========
    wire [3:0]  sax_awid, sax_arid, sax_bid, sax_rid;
    wire [27:0] sax_awaddr, sax_araddr;
    wire [7:0]  sax_awlen, sax_arlen;
    wire [2:0]  sax_awsize, sax_arsize;
    wire [1:0]  sax_awburst, sax_arburst;
    wire        sax_awvalid, sax_awready, sax_wlast, sax_wvalid, sax_wready;
    wire [127:0] sax_wdata, sax_rdata;
    wire [15:0] sax_wstrb;
    wire [1:0]  sax_bresp, sax_rresp;
    wire        sax_bvalid, sax_bready, sax_arvalid, sax_arready, sax_rlast, sax_rvalid, sax_rready;

    wire [3:0]  fb_awid, fb_arid, fb_bid, fb_rid;
    wire [27:0] fb_awaddr, fb_araddr;
    wire [7:0]  fb_awlen, fb_arlen;
    wire [2:0]  fb_awsize, fb_arsize;
    wire [1:0]  fb_awburst, fb_arburst;
    wire [7:0]  dbg_wb, dbg_pf, dbg_act; wire [1:0] dbg_fi = {debug_bios_loaded, debug_first_instruction};
    wire [31:0] debug_eip; wire [15:0] debug_cs; wire [15:0] debug_io_addr; wire debug_io_rd; wire [7:0] debug_pit; wire [15:0] debug_rdcnt, debug_wrcnt, debug_wrq, debug_sdwr; wire [63:0] debug_rdbus; wire [31:0] debug_sd_addr; wire debug_sd_we; wire [31:0] debug_sd_wdata; wire [15:0] debug_io_wa; wire debug_io_we; wire [31:0] debug_io_wd; wire cpu_step_en; wire debug_vga_we; wire [16:0] debug_vga_addr; wire [7:0] debug_vga_data; wire [10:0] dbg_fb_w; wire [9:0] dbg_fb_h; reg pit_prev; reg [7:0] p61_tog;
    always @(posedge core_clk) begin if(debug_pit[4]!=pit_prev) p61_tog<=p61_tog+8'd1; pit_prev<=debug_pit[4]; end reg [31:0] eip_prev; reg [7:0] eip_chg;
    always @(posedge core_clk) begin eip_prev<=debug_eip; if (debug_eip!=eip_prev) eip_chg<=eip_chg+8'd1; end
    wire        fb_awvalid, fb_awready, fb_wlast, fb_wvalid, fb_wready;
    wire [127:0] fb_wdata, fb_rdata;
    wire [15:0] fb_wstrb;
    wire [1:0]  fb_bresp, fb_rresp;
    wire        fb_bvalid, fb_bready, fb_arvalid, fb_arready, fb_rlast, fb_rvalid, fb_rready;
    ddr3_axi_arbiter u_axi_arb (
        .clk(core_clk), .resetn(ddr_cal_done_i),
        .m0_awid(m_axi_awid), .m0_awaddr(m_axi_awaddr), .m0_awlen(m_axi_awlen), .m0_awsize(m_axi_awsize),
        .m0_awburst(m_axi_awburst), .m0_awvalid(m_axi_awvalid), .m0_awready(m_axi_awready),
        .m0_wdata(m_axi_wdata), .m0_wstrb(m_axi_wstrb), .m0_wlast(m_axi_wlast), .m0_wvalid(m_axi_wvalid), .m0_wready(m_axi_wready),
        .m0_bid(m_axi_bid), .m0_bresp(m_axi_bresp), .m0_bvalid(m_axi_bvalid), .m0_bready(m_axi_bready),
        .m0_arid(m_axi_arid), .m0_araddr(m_axi_araddr), .m0_arlen(m_axi_arlen), .m0_arsize(m_axi_arsize),
        .m0_arburst(m_axi_arburst), .m0_arvalid(m_axi_arvalid), .m0_arready(m_axi_arready),
        .m0_rid(m_axi_rid), .m0_rdata(m_axi_rdata), .m0_rresp(m_axi_rresp), .m0_rlast(m_axi_rlast), .m0_rvalid(m_axi_rvalid), .m0_rready(m_axi_rready),
        .m1_awid(fb_awid), .m1_awaddr(fb_awaddr), .m1_awlen(fb_awlen), .m1_awsize(fb_awsize),
        .m1_awburst(fb_awburst), .m1_awvalid(fb_awvalid), .m1_awready(fb_awready),
        .m1_wdata(fb_wdata), .m1_wstrb(fb_wstrb), .m1_wlast(fb_wlast), .m1_wvalid(fb_wvalid), .m1_wready(fb_wready),
        .m1_bid(fb_bid), .m1_bresp(fb_bresp), .m1_bvalid(fb_bvalid), .m1_bready(fb_bready),
        .m1_arid(fb_arid), .m1_araddr(fb_araddr), .m1_arlen(fb_arlen), .m1_arsize(fb_arsize),
        .m1_arburst(fb_arburst), .m1_arvalid(fb_arvalid), .m1_arready(fb_arready),
        .m1_rid(fb_rid), .m1_rdata(fb_rdata), .m1_rresp(fb_rresp), .m1_rlast(fb_rlast), .m1_rvalid(fb_rvalid), .m1_rready(fb_rready),
        .s_awid(sax_awid), .s_awaddr(sax_awaddr), .s_awlen(sax_awlen), .s_awsize(sax_awsize),
        .s_awburst(sax_awburst), .s_awvalid(sax_awvalid), .s_awready(sax_awready),
        .s_wdata(sax_wdata), .s_wstrb(sax_wstrb), .s_wlast(sax_wlast), .s_wvalid(sax_wvalid), .s_wready(sax_wready),
        .s_bid(sax_bid), .s_bresp(sax_bresp), .s_bvalid(sax_bvalid), .s_bready(sax_bready),
        .s_arid(sax_arid), .s_araddr(sax_araddr), .s_arlen(sax_arlen), .s_arsize(sax_arsize),
        .s_arburst(sax_arburst), .s_arvalid(sax_arvalid), .s_arready(sax_arready),
        .s_rid(sax_rid), .s_rdata(sax_rdata), .s_rresp(sax_rresp), .s_rlast(sax_rlast), .s_rvalid(sax_rvalid), .s_rready(sax_rready)
    );
    // ------------------------------------------------------------------
    // Video: COLOR VGA with the display framebuffer in DDR3 (shared with CPU
    // main memory via ddr3_axi_arbiter master m1). Replaces the 1-bit BRAM
    // framebuffer; 640x480 (and 720x400) are upscaled to 960x720 inside 720p.
    // ------------------------------------------------------------------
    assign cpu_step_en = 1'b1;

    vga_fb_ddr #(.FB_BASE(28'h2000000), .TESTPAT(1'b0)) u_video (
        .clk(core_clk), .resetn(ddr_cal_done_i),
        .r(video_r), .g(video_g), .b(video_b),
        .de(video_blank_n), .vs(video_vsync), .hs(video_hsync), .ce_pixel(video_ce),
        .clk_pixel(hdmi_tx_slow_clk), .clk_5x_pixel(hdmi_tx_fast_clk),
        .m_axi_awid(fb_awid), .m_axi_awaddr(fb_awaddr), .m_axi_awlen(fb_awlen), .m_axi_awsize(fb_awsize),
        .m_axi_awburst(fb_awburst), .m_axi_awvalid(fb_awvalid), .m_axi_awready(fb_awready),
        .m_axi_wdata(fb_wdata), .m_axi_wstrb(fb_wstrb), .m_axi_wlast(fb_wlast), .m_axi_wvalid(fb_wvalid), .m_axi_wready(fb_wready),
        .m_axi_bid(fb_bid), .m_axi_bresp(fb_bresp), .m_axi_bvalid(fb_bvalid), .m_axi_bready(fb_bready),
        .m_axi_arid(fb_arid), .m_axi_araddr(fb_araddr), .m_axi_arlen(fb_arlen), .m_axi_arsize(fb_arsize),
        .m_axi_arburst(fb_arburst), .m_axi_arvalid(fb_arvalid), .m_axi_arready(fb_arready),
        .m_axi_rid(fb_rid), .m_axi_rdata(fb_rdata), .m_axi_rresp(fb_rresp), .m_axi_rlast(fb_rlast), .m_axi_rvalid(fb_rvalid), .m_axi_rready(fb_rready),
        .tmds_data0_o(tmds_data0_o), .tmds_data1_o(tmds_data1_o), .tmds_data2_o(tmds_data2_o), .tmds_clk_o(tmds_clk_o),
        .scan_en(scan_en), .scan_addr(scan_addr), .scan_pal(scan_pal),
        .scan_planes(scan_planes), .scan_rgb(scan_rgb),
        .dbg_w(), .dbg_h()
    );
    // TF build: only the CRC-checked geometry travels before BIOS.
    // The same USART is handed to the IDE/keyboard after BIOS completes.
    wire [7:0] rb,tb,typ,seq;
    wire rv,re,tv,tr,cv,rr;
    wire [31:0] sectors,cylinders,magic;
    reg [2:0] load_rst;
    always @(posedge core_clk) load_rst<=ddr_cal_done_i ? {load_rst[1:0],load_reset_n} : 0;
    wire config_reset=!ddr_cal_done_i || !load_rst[2];
    wire accept=cv && typ==8'h10 && magic==32'h54465257 && sectors!=0;
    reg [95:0] geometry;
    assign ldr_pad0=geometry;
    assign img_loaded=geometry[95:64]==32'h54465257;
    assign load_ready_n=1'b1;
    always @(posedge core_clk) begin
        if(config_reset) geometry<=0;
        else if(accept) geometry<={magic,cylinders,sectors};
    end
    loader_uart #(.DIV(200)) cfg_uart(.clk(core_clk),.reset(config_reset),.rx(ldr_rx_g),.tx(ldr_tx),
        .rx_byte(rb),.rx_valid(rv),.rx_error(re),.tx_byte(tb),.tx_valid(tv),.tx_ready(tr));
    loader_frames cfg_frames(.clk(core_clk),.reset(config_reset),
        .rx_byte(rb),.rx_valid(rv),.rx_error(re),.tx_byte(tb),.tx_valid(tv),.tx_ready(tr),
        .cmd_valid(cv),.cmd_ready(1'b1),.cmd_type(typ),.cmd_seq(seq),.cmd_addr(sectors),
        .cmd_length(cylinders),.cmd_crc(magic),.control_error(),
        .rsp_valid(accept),.rsp_ready(rr),.rsp_type(8'h81),.rsp_seq(seq),.rsp_error(8'd0),.rsp_crc(32'd0));
    assign d_axi_arready=0; assign d_axi_rid=0; assign d_axi_rdata=0;
    assign d_axi_rresp=0; assign d_axi_rlast=0; assign d_axi_rvalid=0;
    assign UART_TXD = 1'b1;
endmodule
