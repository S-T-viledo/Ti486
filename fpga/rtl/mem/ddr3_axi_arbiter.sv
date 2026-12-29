// ddr3_axi_arbiter.sv
// -----------------------------------------------------------------------------
// Two AXI4 masters -> one AXI4 slave (Ti60 ddr3_top s_axi).
// Transaction-granular arbitration: a grant is held for a whole transaction
// (AW/W/B or AR/R), then round-robin/fair switch when the bus is idle. Master 0
// (CPU main memory) is preferred; master 1 (VGA frame store) fills idle slots.
// Both masters are assumed to have at most one outstanding transaction at a time
// (true for ddr3_mainmem_backend and vga_plane backend).
//
// Widths fixed to the project values: ID=4, ADDR=28, DATA=128.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps

module ddr3_axi_arbiter #(
    parameter integer IDW  = 4,
    parameter integer ADRW = 28,
    parameter integer DW   = 128
) (
    input  wire           clk,
    input  wire           resetn,

    // ---- Master 0 (CPU main memory) ----
    input  wire [IDW-1:0]   m0_awid,
    input  wire [ADRW-1:0]  m0_awaddr,
    input  wire [7:0]       m0_awlen,
    input  wire [2:0]       m0_awsize,
    input  wire [1:0]       m0_awburst,
    input  wire             m0_awvalid,
    output wire             m0_awready,
    input  wire [DW-1:0]    m0_wdata,
    input  wire [DW/8-1:0]  m0_wstrb,
    input  wire             m0_wlast,
    input  wire             m0_wvalid,
    output wire             m0_wready,
    output wire [IDW-1:0]   m0_bid,
    output wire [1:0]       m0_bresp,
    output wire             m0_bvalid,
    input  wire             m0_bready,
    input  wire [IDW-1:0]   m0_arid,
    input  wire [ADRW-1:0]  m0_araddr,
    input  wire [7:0]       m0_arlen,
    input  wire [2:0]       m0_arsize,
    input  wire [1:0]       m0_arburst,
    input  wire             m0_arvalid,
    output wire             m0_arready,
    output wire [IDW-1:0]   m0_rid,
    output wire [DW-1:0]    m0_rdata,
    output wire [1:0]       m0_rresp,
    output wire             m0_rlast,
    output wire             m0_rvalid,
    input  wire             m0_rready,

    // ---- Master 1 (VGA frame store) ----
    input  wire [IDW-1:0]   m1_awid,
    input  wire [ADRW-1:0]  m1_awaddr,
    input  wire [7:0]       m1_awlen,
    input  wire [2:0]       m1_awsize,
    input  wire [1:0]       m1_awburst,
    input  wire             m1_awvalid,
    output wire             m1_awready,
    input  wire [DW-1:0]    m1_wdata,
    input  wire [DW/8-1:0]  m1_wstrb,
    input  wire             m1_wlast,
    input  wire             m1_wvalid,
    output wire             m1_wready,
    output wire [IDW-1:0]   m1_bid,
    output wire [1:0]       m1_bresp,
    output wire             m1_bvalid,
    input  wire             m1_bready,
    input  wire [IDW-1:0]   m1_arid,
    input  wire [ADRW-1:0]  m1_araddr,
    input  wire [7:0]       m1_arlen,
    input  wire [2:0]       m1_arsize,
    input  wire [1:0]       m1_arburst,
    input  wire             m1_arvalid,
    output wire             m1_arready,
    output wire [IDW-1:0]   m1_rid,
    output wire [DW-1:0]    m1_rdata,
    output wire [1:0]       m1_rresp,
    output wire             m1_rlast,
    output wire             m1_rvalid,
    input  wire             m1_rready,

    // ---- Slave (ddr3_top s_axi) ----
    output wire [IDW-1:0]   s_awid,
    output wire [ADRW-1:0]  s_awaddr,
    output wire [7:0]       s_awlen,
    output wire [2:0]       s_awsize,
    output wire [1:0]       s_awburst,
    output wire             s_awvalid,
    input  wire             s_awready,
    output wire [DW-1:0]    s_wdata,
    output wire [DW/8-1:0]  s_wstrb,
    output wire             s_wlast,
    output wire             s_wvalid,
    input  wire             s_wready,
    input  wire [IDW-1:0]   s_bid,
    input  wire [1:0]       s_bresp,
    input  wire             s_bvalid,
    output wire             s_bready,
    output wire [IDW-1:0]   s_arid,
    output wire [ADRW-1:0]  s_araddr,
    output wire [7:0]       s_arlen,
    output wire [2:0]       s_arsize,
    output wire [1:0]       s_arburst,
    output wire             s_arvalid,
    input  wire             s_arready,
    input  wire [IDW-1:0]   s_rid,
    input  wire [DW-1:0]    s_rdata,
    input  wire [1:0]       s_rresp,
    input  wire             s_rlast,
    input  wire             s_rvalid,
    output wire             s_rready
);

    reg  g;            // 0 -> master0, 1 -> master1
    reg  out_w, out_r; // outstanding write / read for current grant
    reg  [8:0] rbeat_cnt;  // beats received in current read burst

    wire g_awvalid = g ? m1_awvalid : m0_awvalid;
    wire g_arvalid = g ? m1_arvalid : m0_arvalid;
    wire g_wvalid  = g ? m1_wvalid  : m0_wvalid;

    // ---- grant update ----
    // Switch only at a transaction boundary.  The key robustness fix: release the
    // read grant for m0 on the first R beat regardless of rlast.  m0 (486 main
    // memory backend) only issues single-beat reads (arlen=0); the Ti60 DDR3 IP
    // may not assert rlast for a single beat, and relying on it left out_r stuck
    // forever (the arbiter then never returned the bus to the CPU -- writes still
    // completed because out_w is cleared by bvalid, which is why boot reached
    // boot_done=1 while every CPU read hung after the first one).
    always @(posedge clk) begin
        if (!resetn) begin
            g <= 1'b0; out_w <= 1'b0; out_r <= 1'b0; rbeat_cnt <= 9'd0;
        end else begin
            if (s_awvalid && s_awready) out_w <= 1'b1;
            if (s_bvalid  && s_bready ) out_w <= 1'b0;
            if (s_arvalid && s_arready) begin out_r <= 1'b1; rbeat_cnt <= 9'd0; end
            // Release the read grant when the last beat is seen.  Robust to the
            // Ti60 DDR3 IP not always asserting rlast: also count beats vs arlen.
            if (s_rvalid && s_rready) begin
                if (s_rlast || (rbeat_cnt == {1'b0, s_arlen})) out_r <= 1'b0;
                else rbeat_cnt <= rbeat_cnt + 9'd1;
            end

            // switch only at a transaction boundary when the current master is idle
            if (!out_w && !out_r && !g_awvalid && !g_arvalid) begin
                if (g == 1'b0) begin
                    if (m1_awvalid || m1_arvalid) g <= 1'b1;
                end else begin
                    if (m0_awvalid || m0_arvalid) g <= 1'b0;
                end
            end
        end
    end

    // ---- write address / data / response mux ----
    assign s_awid    = g ? m1_awid    : m0_awid;
    assign s_awaddr  = g ? m1_awaddr  : m0_awaddr;
    assign s_awlen   = g ? m1_awlen   : m0_awlen;
    assign s_awsize  = g ? m1_awsize  : m0_awsize;
    assign s_awburst = g ? m1_awburst : m0_awburst;
    assign s_awvalid = g ? m1_awvalid : m0_awvalid;
    assign m0_awready = (!g) ? s_awready : 1'b0;
    assign m1_awready = ( g) ? s_awready : 1'b0;

    assign s_wdata  = g ? m1_wdata  : m0_wdata;
    assign s_wstrb  = g ? m1_wstrb  : m0_wstrb;
    assign s_wlast  = g ? m1_wlast  : m0_wlast;
    assign s_wvalid = g ? m1_wvalid : m0_wvalid;
    assign m0_wready = (!g) ? s_wready : 1'b0;
    assign m1_wready = ( g) ? s_wready : 1'b0;

    assign m0_bid    = g ? {IDW{1'b0}} : s_bid;
    assign m0_bresp  = g ? 2'b00       : s_bresp;
    assign m0_bvalid = (!g) ? s_bvalid : 1'b0;
    assign m1_bid    = g ? s_bid    : {IDW{1'b0}};
    assign m1_bresp  = g ? s_bresp  : 2'b00;
    assign m1_bvalid = ( g) ? s_bvalid : 1'b0;
    assign s_bready  = g ? m1_bready : m0_bready;

    // ---- read address / data mux ----
    assign s_arid    = g ? m1_arid    : m0_arid;
    assign s_araddr  = g ? m1_araddr  : m0_araddr;
    assign s_arlen   = g ? m1_arlen   : m0_arlen;
    assign s_arsize  = g ? m1_arsize  : m0_arsize;
    assign s_arburst = g ? m1_arburst : m0_arburst;
    assign s_arvalid = g ? m1_arvalid : m0_arvalid;
    assign m0_arready = (!g) ? s_arready : 1'b0;
    assign m1_arready = ( g) ? s_arready : 1'b0;

    assign m0_rid    = g ? {IDW{1'b0}} : s_rid;
    assign m0_rdata  = g ? {DW{1'b0}}  : s_rdata;
    assign m0_rresp  = g ? 2'b00       : s_rresp;
    assign m0_rlast  = g ? 1'b0        : s_rlast;
    assign m0_rvalid = (!g) ? s_rvalid : 1'b0;
    assign m1_rid    = g ? s_rid    : {IDW{1'b0}};
    assign m1_rdata  = g ? s_rdata  : {DW{1'b0}};
    assign m1_rresp  = g ? s_rresp  : 2'b00;
    assign m1_rlast  = g ? s_rlast  : 1'b0;
    assign m1_rvalid = ( g) ? s_rvalid : 1'b0;
    assign s_rready  = g ? m1_rready : m0_rready;

endmodule
