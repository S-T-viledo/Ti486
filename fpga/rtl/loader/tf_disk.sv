// IDE <-> STM32. One outstanding sector. Preserve the last FIFO word until
// a CRC-checked write confirmation arrives so ATA cannot complete early.
module tf_disk #(parameter DIV=200, parameter TIMEOUT=200000000,
                 parameter PARALLEL=0, parameter TRACE=0, parameter TRACE_BITS=24)(
    input wire fmc_nwe_n, input wire [3:0] fmc_data,
    output reg serial_fallback,
    input wire [127:0] trace_state,
    input wire clk, rst_n, enable, serial_mode, uart_rx, output wire uart_tx,
    output wire key_valid, output wire [7:0] key_data,
    input wire [31:0] addr, wdata, input wire wr, rd,
    output reg rvalid, output wire [31:0] rdata,
    input wire [31:0] fifo_data, output wire pop, push,
    output reg [31:0] disk_data, output wire failed
);
    localparam IDLE=0, SEND=1, WAIT_SYNC=2, RECV=3, STREAM=4, COMMIT=5, FAIL=6, START=7;
    reg [3:0] state;
    reg [22:0] lba;
    reg [4:0] left;
    reg writing;
    reg [7:0] tag;
    reg [9:0] pos;
    reg [15:0] crc;
    reg [7:0] check_lo;
    reg [27:0] timer;
    reg [7:0] tx;
    wire ready, dv, uart_error, uart_ready;
    wire [7:0] uart_byte;
    wire uart_dv;
    // Requests and all write traffic stay on UART. Op 46h requests
    // a complete D6 reply on the unidirectional low-nibble-first link.
    wire parallel_read = PARALLEL && !writing && !serial_fallback;
    wire listening = parallel_read && (state==WAIT_SYNC || state==RECV);
    wire [3:0] nib;
    wire nv, short_pulse, unexpected;
    lvds_nibble_capture fmc(.clk(clk),.reset_n(rst_n && enable),
        .enabled(1'b1),.space_available(1'b1),.nwe_n(fmc_nwe_n),.data_in(fmc_data),
        .nibble(nib),.nibble_valid(nv),.short_pulse(short_pulse),.unexpected_write(unexpected));
    reg [3:0] low;
    reg half;
    always @(posedge clk) begin
        if(!listening) half<=0;
        else if(nv) begin half<=!half; low<=nib; end
    end
    wire [7:0] rx=parallel_read ? {nib,low} : uart_byte;
    assign dv=parallel_read ? (nv && half) : uart_dv;
    localparam RETRY_UART=4'd8;
    wire [3:0] bad_reply=parallel_read ? RETRY_UART : FAIL;
    wire sending = state==SEND;
    // Diagnostic frames never contain D5. The existing STM32 ignores
    // them outside requests but leaves a copy in its RX ring. Finish a
    // started frame before releasing TX to a newly queued IDE request.
    reg [TRACE_BITS-1:0] interval;
    reg [5:0] remaining;
    reg [135:0] snapshot;
    reg [7:0] seq, check;
    wire tracing = TRACE && remaining!=0;
    wire [7:0] diag_tx = remaining==37 ? 8'hce :
                         remaining==2 ? {4'h5,check[3:0]} :
                         remaining==1 ? {4'h5,check[7:4]} : {4'h4,snapshot[3:0]};
    always @(posedge clk) begin
        if(!rst_n || !enable || !TRACE) begin
            interval<=0; remaining<=0; seq<=0; check<=0;
        end else if(tracing) begin
            if(uart_ready) begin
                remaining<=remaining-1'b1;
                if(remaining<37 && remaining>2) begin
                    if(!remaining[0]) check<=check ^ snapshot[7:0];
                    snapshot<=snapshot>>4;
                end
            end
        end else if(!(&interval)) interval<=interval+1'b1;
        else if(state==IDLE && serial_mode && !wr && uart_ready) begin
            interval<=0; remaining<=37; snapshot<={trace_state,seq};
            seq<=seq+1'b1; check<=0;
        end
    end
    assign ready=uart_ready && !tracing;
    loader_uart #(.DIV(DIV)) link(.clk(clk),.reset(!rst_n || !enable),.rx(uart_rx),.tx(uart_tx),
        .rx_byte(uart_byte),.rx_valid(uart_dv),.rx_error(uart_error),
        .tx_byte(tracing ? diag_tx : tx),.tx_valid(tracing || sending),.tx_ready(uart_ready));
    assign failed = state==FAIL;
    assign rdata = state==IDLE ? 32'd2 : 0;
    // STM32 finishes a key pair before beginning a disk reply. D6 isn't a
    // supported Set 2 key. Never route sector data through the keyboard.
    assign key_data=uart_byte;
    assign key_valid=uart_dv && (parallel_read || state!=RECV) && uart_byte!=8'hd6;

    function automatic [15:0] step(input [15:0] old,input [7:0] b);
        integer i; reg [15:0] c;
        begin
            c=old^{b,8'd0};
            for(i=0;i<8;i=i+1) c=(c<<1)^(c[15]?16'h1021:16'h0);
            step=c;
        end
    endfunction
    // D5, op, tag, sector LE24, optional 512 bytes, CRC LE16.
    wire [9:0] end_tx=writing ? 10'd518 : 10'd6;
    wire [9:0] end_rx=writing ? 10'd2 : 10'd514;
    wire [9:0] offset=pos-10'd6;
    always @* begin
        case(pos)
        0: tx=8'hd5;
        1: tx=writing ? 8'h57 : parallel_read ? 8'h46 : 8'h52;
        2: tx=tag;
        3: tx=lba[7:0];
        4: tx=lba[15:8];
        5: tx={1'b0,lba[22:16]};
        default: tx=fifo_data[offset[1:0]*8 +: 8];
        endcase
        if(pos==end_tx) tx=crc[7:0];
        if(pos==end_tx+1'b1) tx=crc[15:8];
    end
    assign pop=(sending && ready && writing && pos>=6 && pos<517 && offset[1:0]==3)
                || (state==COMMIT && writing);
    reg [31:0] bufmem [0:127];
    reg [23:0] pack_data;
    wire [9:0] data_index=pos-10'd2;
    // D6, echoed tag, status, optional 512 bytes, CRC seeded with request CRC.
    always @(posedge clk) begin
        if(state==RECV && dv && !writing && pos>=2 && pos<514) begin
            pack_data<={rx,pack_data[23:8]};
            if(data_index[1:0]==3) bufmem[data_index[8:2]]<={rx,pack_data};
        end
        disk_data<=bufmem[pos[6:0]];
    end
    assign push=state==STREAM && pos!=0;
    // Never retry writes or expose a partial sector. A failed fast read
    // retries the same LBA with a new tag and stays on UART until reboot.
    always @(posedge clk) begin
        if(!rst_n || !enable) serial_fallback<=0;
        else if(state==RETRY_UART) serial_fallback<=1;
    end
    always @(posedge clk) begin
        if(!rst_n || !enable || !serial_mode) begin
            state<=IDLE; tag<=0; timer<=0; pos<=0; rvalid<=0;
            left<=0; writing<=0; lba<=0;
        end else begin
            rvalid<=rd && addr==8;
            if(state==IDLE) begin
                if(wr && addr==4) lba<=wdata[22:0];
                if(wr && addr==8) left<=wdata[4:0];
                if(wr && addr==12) begin
                    writing<=wdata==3;
                    state<=(wdata==2 || wdata==3) && left!=0 ? START : FAIL;
                end
            end else if(state==START) begin
                tag<=tag+1'b1; pos<=0; timer<=0; crc<=16'hffff; state<=SEND;
            end else if(state==FAIL) begin
                state<=IDLE;
            end else if(state==RETRY_UART) begin
                state<=START;
            end else if(timer==TIMEOUT || (!parallel_read && uart_error && state==RECV) ||
                        (listening && (short_pulse || unexpected))) begin
                state<=bad_reply;
            end else begin
                timer<=timer+1'b1;
                case(state)
                SEND: if(ready) begin
                    if(pos!=0 && pos<end_tx) crc<=step(crc,tx);
                    pos<=pos+1'b1;
                    if(pos==end_tx+1'b1) state<=WAIT_SYNC;
                end
                WAIT_SYNC: if(dv && rx==8'hd6) begin pos<=0; state<=RECV; end
                RECV: if(dv) begin
                    pos<=pos+1'b1;
                    if(pos<end_rx) crc<=step(crc,rx);
                    if(pos==0 && rx!=tag) state<=bad_reply;
                    else if(pos==1 && rx!=0) state<=FAIL;
                    else if(pos==end_rx) check_lo<=rx;
                    else if(pos==end_rx+1'b1) begin
                        pos<=0;
                        if({rx,check_lo}!=crc) state<=bad_reply;
                        else state<=writing ? COMMIT : STREAM;
                    end
                end
                STREAM: begin
                    pos<=pos+1'b1;
                    if(pos==128) state<=COMMIT;
                end
                COMMIT: begin
                    left<=left-1'b1; lba<=lba+1'b1;
                    state<=left==1 ? IDLE : START;
                end
                default: state<=FAIL;
                endcase
            end
        end
    end
endmodule
