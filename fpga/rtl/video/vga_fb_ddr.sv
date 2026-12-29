// vga_fb_ddr.sv  (HDMI-domain pixel gen; DDR read via cmd-FIFO + dual-clock line RAM)
// -----------------------------------------------------------------------------
// CLOCKING:
//   clk (core_clk 100MHz): VGA capture + DDR AXI master (shared w/ CPU).
//   clk_pixel (74.25MHz): HDMI raster + up-scale + line buffer read (pixels
//     generated from HDMI cx/cy -> no raster mismatch).
//   CDC: one cmd FIFO (bank+row addr, pixel->clk) and a dual-clock line RAM
//        (written in clk from AXI read beats, read in clk_pixel). Frame-buffer
//        select is a single bit (wr_buf) crossed with 2FF.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps

module vga_fb_ddr #(
    parameter integer IDW  = 4,
    parameter integer ADRW = 28,
    parameter integer DW   = 128,
    parameter [ADRW-1:0] FB_BASE = 28'h2000000,
    parameter integer STRIDE = 1024,
    parameter integer MAXH   = 768,
    parameter integer TESTPAT = 0
) (
    input  wire        clk,
    input  wire        resetn,
    input  wire [7:0]  r, g, b,
    input  wire        de,
    input  wire        vs,
    input  wire        hs,
    input  wire        ce_pixel,

    input  wire        clk_pixel,
    input  wire        clk_5x_pixel,

    output reg  [IDW-1:0]   m_axi_awid,
    output reg  [ADRW-1:0]  m_axi_awaddr,
    output reg  [7:0]       m_axi_awlen,
    output reg  [2:0]       m_axi_awsize,
    output reg  [1:0]       m_axi_awburst,
    output reg              m_axi_awvalid,
    input  wire             m_axi_awready,
    output reg  [DW-1:0]    m_axi_wdata,
    output reg  [DW/8-1:0]  m_axi_wstrb,
    output reg              m_axi_wlast,
    output reg              m_axi_wvalid,
    input  wire             m_axi_wready,
    input  wire [IDW-1:0]   m_axi_bid,
    input  wire [1:0]       m_axi_bresp,
    input  wire             m_axi_bvalid,
    output reg              m_axi_bready,
    output reg  [IDW-1:0]   m_axi_arid,
    output reg  [ADRW-1:0]  m_axi_araddr,
    output reg  [7:0]       m_axi_arlen,
    output reg  [2:0]       m_axi_arsize,
    output reg  [1:0]       m_axi_arburst,
    output reg              m_axi_arvalid,
    input  wire             m_axi_arready,
    input  wire [IDW-1:0]   m_axi_rid,
    input  wire [DW-1:0]    m_axi_rdata,
    input  wire [1:0]       m_axi_rresp,
    input  wire             m_axi_rlast,
    input  wire             m_axi_rvalid,
    output reg              m_axi_rready,

    output wire [9:0] tmds_data0_o, tmds_data1_o, tmds_data2_o, tmds_clk_o,

    output wire scan_en,
    output wire [15:0] scan_addr,
    output wire [3:0] scan_pal,
    input wire [31:0] scan_planes,
    input wire [17:0] scan_rgb,
    output wire [10:0] dbg_w,
    output wire [9:0]  dbg_h
);
    localparam [11:0] MAXHW   = MAXH;
    localparam [11:0] STRIDEW = STRIDE;
    localparam [8:0]  NBEATC  = 9'd90;
    // mode detect: measure de width; mode640 selects 640x480 (mode12h) vs 720x400 text
    reg [10:0] md_maxw, md_curw; reg [9:0] md_lines; reg md_de, md_vs, mode640;
    always @(posedge clk) begin
        if (!resetn) begin md_maxw<=0; md_curw<=0; md_lines<=0; md_de<=0; md_vs<=0; mode640<=0; end
        else if (ce_pixel) begin
            md_de<=de; md_vs<=vs;
            if (de) begin if(!md_de) md_curw<=1; else md_curw<=md_curw+1'b1; end
            if (!de && md_de) begin if(md_curw>md_maxw) md_maxw<=md_curw; md_lines<=md_lines+10'd1; end
            if (vs && !md_vs) begin mode640 <= (md_lines>10'd440); md_maxw<=0; md_curw<=0; md_lines<=0; end
        end
    end
    wire [8:0] nbeat_c = mode640 ? 9'd80 : 9'd90;
    assign dbg_w = mode640 ? 11'd640 : 11'd720; assign dbg_h = mode640 ? 10'd480 : 10'd400;
    // hold off VGA DDR traffic until CPU has finished BIOS streaming + disk boot
    reg [30:0] boot_dly;
    always @(posedge clk) begin if(!resetn) boot_dly<=0; else if(boot_dly<31'd2_000_000_000) boot_dly<=boot_dly+31'd1; end
    wire vga_en = (boot_dly >= 31'd2_000_000_000);  // hold VGA off ~20s during boot (stable baseline)

    // =====================================================================
    // 1. Capture (clk): RGB565 8px -> 128b -> write queue -> AXI write
    // =====================================================================
    reg [10:0] wx; reg [9:0] wy; reg [2:0] pcnt;
    reg [15:0] p0,p1,p2,p3,p4,p5,p6;
    reg wq_push; reg [ADRW-1:0] wq_addr; reg [DW-1:0] wq_data;
    reg vact, hs_cap_r, vs_cap_r, wr_buf;
    wire [15:0] pix16 = {r[7:3], g[7:2], b[7:3]};
    wire [27:0] wr_base = FB_BASE + (wr_buf ? 28'h180000 : 28'h0);

    wire wq_full, wq_empty; wire [ADRW+DW-1:0] wq_rdata; reg wq_read;
    wire [ADRW-1:0] wq_raddr = wq_rdata[ADRW+DW-1:DW];
    wire [DW-1:0]   wq_rdat  = wq_rdata[DW-1:0];
    simple_fifo #(.width(ADRW+DW), .widthu(4)) u_wq (
        .clk(clk), .rst_n(resetn), .sclr(1'b0),
        .rdreq(wq_read), .wrreq(wq_push), .data({wq_addr, wq_data}),
        .empty(wq_empty), .full(wq_full), .q(wq_rdata), .usedw()
    );
    wire wq_can_write = ~wq_full;
    wire wq_can_read  = ~wq_empty;

    always @(posedge clk) begin
        if (!resetn) begin
            wx<=0; wy<=0; pcnt<=0; wq_push<=0;
            p0<=0;p1<=0;p2<=0;p3<=0;p4<=0;p5<=0;p6<=0; wq_addr<=0; wq_data<=0;
            vact<=0; hs_cap_r<=0; vs_cap_r<=0; wr_buf<=0;
        end else begin
            wq_push <= 1'b0;
            if (ce_pixel) begin
                if (vs && !vs_cap_r) begin
                    wx<=0; wy<=0; pcnt<=0; vact<=0; wr_buf <= ~wr_buf;
                end else if (hs && !hs_cap_r) begin
                    wx<=0;
                    if (vact && (wy != MAXHW[9:0]-1)) wy <= wy + 10'd1;
                end else if (de && vga_en && !mode640) begin
                    vact <= 1'b1;
                    if (wy < MAXHW[9:0] && wx < STRIDEW[10:0]) begin
                        case (pcnt)
                            3'd0: p0<=pix16; 3'd1: p1<=pix16; 3'd2: p2<=pix16;
                            3'd3: p3<=pix16; 3'd4: p4<=pix16; 3'd5: p5<=pix16; 3'd6: p6<=pix16;
                            default: if (wq_can_write) begin
                                wq_push <= 1'b1;
                                wq_addr <= wr_base + ((wy*STRIDEW[10:0]) + (wx & 11'h7F8)) * 2;
                                wq_data <= {pix16, p6, p5, p4, p3, p2, p1, p0};
                            end
                        endcase
                        pcnt <= pcnt + 3'd1;
                        wx   <= wx + 11'd1;
                    end
                end
                hs_cap_r<=hs; vs_cap_r<=vs;
            end
        end
    end

    // =====================================================================
    // 2. Dual-clock line buffer (write: clk / read: clk_pixel), 2 banks x 128
    // =====================================================================
    (* syn_ramstyle = "block_ram" *) reg [DW-1:0] linebuf [0:127];

    // =====================================================================
    // 3. Read-row command FIFO (pixel -> clk): {bank, byte_addr}
    // =====================================================================
    reg  rdcmd_push; reg [ADRW-1:0] rdcmd_addr; reg rdcmd_bank;
    wire rdcmd_canw, rdcmd_canr; wire [ADRW:0] rdcmd_rdata; reg rdcmd_pop;
    async_fifo #(.DATA_WIDTH(ADRW+1), .BUFFER_ADDR_WIDTH(2)) u_cmd (
        .reset(!resetn),
        .write_clk(clk_pixel), .write(rdcmd_push), .write_data({rdcmd_bank, rdcmd_addr}), .can_write(rdcmd_canw),
        .read_clk(clk),        .read(rdcmd_pop),  .read_data(rdcmd_rdata),  .can_read(rdcmd_canr),
        .read_available()
    );

    // =====================================================================
    // 4. AXI master (clk): writes (single beat), row reads (burst NBEATC)
    // =====================================================================
    localparam [2:0] S_IDLE=3'd0,S_WAW=3'd1,S_WW=3'd2,S_WB=3'd3,S_RARB=3'd4,S_RDB=3'd5,S_GAP=3'd6,S_PLANAR=3'd7;
    localparam [8:0] CHUNK = 9'd16;         // short read burst; CPU can take the bus in S_GAP
    // A mode 12h row is 80 bytes from each of the four VGA planes.
    // Fetch all four in parallel during horizontal blanking. At the same
    // time, refresh the 16 active attribute/DAC entries (2 cycles latency).
    reg [2:0] st;
    reg [8:0] rd_total, rd_beat, chunk_len, chunk_cnt;
    reg [15:0] plane_addr;
    reg [17:0] colors [0:15];
    wire [8:0] row = rdcmd_rdata[8:0];
    assign scan_addr = plane_addr;
    assign scan_en = st == S_PLANAR;
    assign scan_pal = rd_beat[3:0];
    wire [3:0] palette_slot = rd_beat[3:0]-4'd2;
    // One write port for both modes, so Efinity infers dual-clock BRAM.
    wire [6:0] line_wr_addr = scan_en ? (rd_beat[6:0]-7'd1) : rd_beat[6:0];
    wire line_wr = (scan_en && rd_beat!=0) ||
                   (st==S_RDB && m_axi_rvalid && m_axi_rready);
    always @(posedge clk)
        if(line_wr) linebuf[line_wr_addr] <= scan_en ? {96'd0,scan_planes} : m_axi_rdata;
    reg [ADRW-1:0] rd_base; reg [5:0] gap_cnt;
    always @(posedge clk) begin
        if (!resetn) begin
            st<=S_IDLE; plane_addr<=0;
            m_axi_awid<=0; m_axi_awaddr<=0; m_axi_awlen<=0; m_axi_awsize<=3'd4;
            m_axi_awburst<=2'b01; m_axi_awvalid<=0;
            m_axi_wdata<=0; m_axi_wstrb<=0; m_axi_wlast<=1'b1; m_axi_wvalid<=0; m_axi_bready<=0;
            m_axi_arid<=0; m_axi_araddr<=0; m_axi_arlen<=0; m_axi_arsize<=3'd4;
            m_axi_arburst<=2'b01; m_axi_arvalid<=0; m_axi_rready<=0;
            wq_read<=1'b0; rdcmd_pop<=1'b0;
            rd_total<=0; rd_beat<=0; chunk_len<=0; chunk_cnt<=0; rd_base<=0; gap_cnt<=0;
        end else begin
            wq_read<=1'b0; rdcmd_pop<=1'b0;
            case (st)
            S_IDLE: begin
                m_axi_awvalid<=0; m_axi_wvalid<=0; m_axi_bready<=0;
                m_axi_arvalid<=0; m_axi_rready<=0;
                if (rdcmd_canr && vga_en && rdcmd_rdata[ADRW]) begin
                    rdcmd_pop<=1; rd_beat<=0;
                    plane_addr<={1'b0,row,6'b0}+{3'b0,row,4'b0};
                    st<=S_PLANAR;
                end else if (rdcmd_canr && vga_en) begin
                    rd_base  <= rdcmd_rdata[ADRW-1:0];
                    rd_total <= nbeat_c;
                    rd_beat  <= 9'd0;
                    chunk_cnt<= 9'd0;
                    chunk_len<= (nbeat_c > CHUNK) ? CHUNK : nbeat_c;
                    m_axi_arid<=0; m_axi_araddr<=rdcmd_rdata[ADRW-1:0];
                    m_axi_arlen<=((nbeat_c > CHUNK) ? CHUNK : nbeat_c) - 9'd1;
                    m_axi_arsize<=3'd4; m_axi_arburst<=2'b01; m_axi_arvalid<=1'b1;
                    rdcmd_pop<=1'b1; st<=S_RARB;
                end else if (wq_can_read) begin
                    m_axi_awid<=0; m_axi_awaddr<=wq_raddr; m_axi_awlen<=8'd0;
                    m_axi_awsize<=3'd4; m_axi_awburst<=2'b01; m_axi_awvalid<=1'b1;
                    m_axi_wdata<=wq_rdat; m_axi_wstrb<={DW/8{1'b1}}; m_axi_wlast<=1'b1;
                    wq_read<=1'b1; st<=S_WAW;
                end
            end
            S_PLANAR: begin
                plane_addr<=plane_addr+1'b1;
                rd_beat<=rd_beat+1'b1;
                if(rd_beat>=2 && rd_beat<18) colors[palette_slot]<=scan_rgb;
                if(rd_beat==80) st<=S_IDLE;
            end
            S_WAW: if (m_axi_awready) begin m_axi_awvalid<=1'b0; m_axi_wvalid<=1'b1; st<=S_WW; end
            S_WW:  if (m_axi_wready)  begin m_axi_wvalid<=1'b0; m_axi_bready<=1'b1; st<=S_WB; end
            S_WB:  if (m_axi_bvalid)  begin m_axi_bready<=1'b0; st<=S_IDLE; end
            S_RARB: if (m_axi_arready) begin m_axi_arvalid<=1'b0; m_axi_rready<=1'b1; chunk_cnt<=9'd0; st<=S_RDB; end
            S_RDB: if (m_axi_rvalid && m_axi_rready) begin
                rd_beat   <= rd_beat + 9'd1;
                chunk_cnt <= chunk_cnt + 9'd1;
                if (m_axi_rlast || (chunk_cnt == chunk_len-9'd1)) begin
                    m_axi_rready<=1'b0;
                    if (rd_beat + 9'd1 >= rd_total) begin
                        st<=S_IDLE;
                    end else begin
                        chunk_len <= ((rd_total - (rd_beat+9'd1)) > CHUNK) ? CHUNK : (rd_total - (rd_beat+9'd1));
                        gap_cnt   <= 6'd12;      // idle window: let CPU/UART have the bus
                        st<=S_GAP;
                    end
                end
            end
            S_GAP: begin
                m_axi_arvalid<=0; m_axi_rready<=0;
                if (gap_cnt != 0) gap_cnt <= gap_cnt - 6'd1;
                else begin
                    m_axi_arid<=0;
                    m_axi_araddr <= rd_base + {{(ADRW-13){1'b0}}, rd_beat, 4'b0}; // + beat*16
                    m_axi_arlen <= chunk_len - 9'd1;
                    m_axi_arsize<=3'd4; m_axi_arburst<=2'b01; m_axi_arvalid<=1'b1;
                    chunk_cnt<=9'd0;
                    st<=S_RARB;
                end
            end
            default: st<=S_IDLE;
            endcase
        end
    end

    // =====================================================================
    // 5. HDMI-domain pixel generation (clk_pixel)
    // =====================================================================
    wire [10:0] cx; wire [9:0] cy;

    reg [1:0] wrsync;
    always @(posedge clk_pixel) wrsync <= {wrsync[0], wr_buf};
    wire rd_buf = ~wrsync[1];

    // single-bit mode select crossed to pixel domain
    reg [1:0] m640s; always @(posedge clk_pixel) m640s <= {m640s[0], mode640};
    wire m640 = m640s[1];
    wire [10:0] VW = m640 ? 11'd640 : 11'd720;
    wire [9:0]  VH = m640 ? 10'd480 : 10'd400;

    // nearest-neighbour upscale, standard accumulators (works for any vw/vh)
    reg [11:0] xacc, yacc; reg [10:0] ox; reg [9:0] oy;
    wire [11:0] xacc_n = xacc + {1'b0,VW};
    wire [11:0] yacc_n = yacc + {2'b0,VH};
    wire [11:0] xwrap  = (xacc_n >= 12'd1280) ? (xacc_n - 12'd1280) : xacc_n;
    wire [11:0] ywrap  = (yacc_n >= 12'd720)  ? (yacc_n - 12'd720)  : yacc_n;
    wire [9:0]  oy_next= (yacc_n >= 12'd720) ? ((oy >= VH-1)?VH-1:oy+10'd1) : oy;

    reg lsel, fetch_bank;
    reg [DW-1:0] lw; reg [2:0] lane_d; reg [23:0] rgb_r;

    wire [3:0] color_index = {lw[24+lane_d],lw[16+lane_d],lw[8+lane_d],lw[lane_d]};
    wire [17:0] direct_color = colors[color_index];
    always @(posedge clk_pixel) begin
        if (!resetn) begin
            xacc<=0; yacc<=0; ox<=0; oy<=0; lsel<=0; fetch_bank<=0; rdcmd_push<=0; rdcmd_addr<=0; rdcmd_bank<=0;
            lw<=0; lane_d<=0; rgb_r<=0;
        end else begin
            rdcmd_push<=1'b0;

            // horizontal: ox steps when xacc reaches 1280
            if (cx == 0) begin ox<=0; xacc<=0; end
            else if (cx < 11'd1280) begin
                xacc <= xwrap;
                if (xacc_n >= 12'd1280) begin if (ox < VW-11'd1) ox <= ox + 1'b1; end
            end

            // vertical at line start
            if (cx == 0) begin
                if (cy == 0) begin oy<=0; yacc<=0; end
                else begin yacc <= ywrap; if (yacc_n >= 12'd720) begin if (oy < VH-10'd1) oy<=oy+10'd1; end end
            end

            // request next line's row during h-blank; toggle bank
            if (cx == 11'd1281) begin
                lsel <= ~lsel;
                fetch_bank <= ~lsel;
                if (rdcmd_canw) begin
                    rdcmd_push <= 1'b1;
                    rdcmd_bank <= m640;
                    rdcmd_addr <= m640 ? ((cy>=719) ? 28'd0 : {18'd0,oy_next}) : FB_BASE + (rd_buf ? 28'h180000 : 28'h0) + (oy_next * STRIDEW[10:0]) * 2;
                end
            end

            lw <= linebuf[m640 ? cx[10:4] : ox[9:3]];
            lane_d <= m640 ? ~cx[3:1] : ox[2:0];

            if (m640) rgb_r <= {direct_color[17:12],direct_color[17:16],
                               direct_color[11:6],direct_color[11:10],
                               direct_color[5:0],direct_color[5:4]};
            else if (cx < 11'd1280 && cy < 10'd720) rgb_r <= torgb(sel16(lw,lane_d));
            else rgb_r <= 24'h000000;
        end
    end

    function [15:0] sel16(input [DW-1:0] w, input [2:0] ln);
        case (ln)
            3'd0: sel16=w[15:0];   3'd1: sel16=w[31:16];
            3'd2: sel16=w[47:32];  3'd3: sel16=w[63:48];
            3'd4: sel16=w[79:64];  3'd5: sel16=w[95:80];
            3'd6: sel16=w[111:96]; default: sel16=w[127:112];
        endcase
    endfunction
    function [23:0] torgb(input [15:0] p);
        torgb = {p[15:11],3'b000, p[10:5],2'b00, p[4:0],3'b000};
    endfunction
    function [23:0] cbar(input [10:0] x);
        case (x[9:7])
            3'd0:cbar=24'hFFFFFF; 3'd1:cbar=24'hFFFF00; 3'd2:cbar=24'h00FFFF; 3'd3:cbar=24'h00FF00;
            3'd4:cbar=24'hFF00FF; 3'd5:cbar=24'hFF0000; 3'd6:cbar=24'h0000FF; default:cbar=24'h000000;
        endcase
    endfunction

    wire [23:0] rgb_hdmi = ~rgb_r;

    localparam AUDIO_RATE = 48000;
    reg [15:0] audio_sample_word [1:0];
    initial begin audio_sample_word[0]=0; audio_sample_word[1]=0; end
    hdmi #( .VIDEO_ID_CODE(4), .DVI_OUTPUT(1), .VIDEO_REFRESH_RATE(60.0),
            .IT_CONTENT(1), .AUDIO_RATE(AUDIO_RATE), .AUDIO_BIT_WIDTH(16),
            .START_X(0), .START_Y(0) )
    hdmi_inst ( .clk_pixel_x5(clk_5x_pixel), .clk_pixel(clk_pixel), .clk_audio(clk_pixel),
        .rgb(rgb_hdmi), .reset(~resetn), .audio_sample_word(audio_sample_word),
        .tmds(), .tmds_clock(), .cx(cx), .cy(cy),
        .frame_width(), .frame_height(), .screen_width(), .screen_height(),
        .tmds_data0_o(tmds_data0_o), .tmds_data1_o(tmds_data1_o),
        .tmds_data2_o(tmds_data2_o), .tmds_clk_o(tmds_clk_o) );

endmodule
