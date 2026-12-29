// 8N1, default 100 MHz / 1 Mbaud. No combinational use of asynchronous RX.
module loader_uart #(parameter DIV=100)(input clk,reset,input rx,output tx,
 output reg [7:0] rx_byte,output reg rx_valid,output reg rx_error,
 input [7:0] tx_byte,input tx_valid,output tx_ready);
 (* async_reg="true" *) reg [1:0] sync;
 localparam COUNTER_BITS=(DIV>1)?$clog2(DIV):1;
 reg [3:0] rb,tb;reg [COUNTER_BITS-1:0] rc,tc;
 reg [7:0] shift;reg receiving;reg [9:0] send;
 assign tx_ready=tb==0;assign tx=tb==0?1'b1:send[0];
 always @(posedge clk) begin
  if(reset) begin sync<=3;rb<=0;tb<=0;rc<=0;tc<=0;shift<=0;receiving<=0;send<=10'h3ff;rx_byte<=0;rx_valid<=0;rx_error<=0;end
  else begin
   sync<={sync[0],rx};rx_valid<=0;rx_error<=0;
   if(!receiving) begin if(!sync[1]) begin receiving<=1;rc<=DIV/2-1;rb<=0;end end
   else if(rc!=0) rc<=rc-1'b1;
   else begin
    rc<=DIV-1;
    if(rb==0) begin if(sync[1]) receiving<=0;else rb<=1;end
    else if(rb<=8) begin shift[rb-1]<=sync[1];rb<=rb+1'b1;end
    else begin receiving<=0;rx_byte<=shift;rx_valid<=sync[1];rx_error<=!sync[1];end
   end
   if(tb==0) begin if(tx_valid) begin send<={1'b1,tx_byte,1'b0};tb<=10;tc<=DIV-1;end end
   else if(tc!=0) tc<=tc-1'b1;
   else begin send<={1'b1,send[9:1]};tb<=tb-1'b1;tc<=DIV-1;end
  end
 end
endmodule

module loader_frames #(parameter TIMEOUT_CYCLES=2000000)(
 input clk,reset,input [7:0] rx_byte,input rx_valid,rx_error,
 output reg [7:0] tx_byte,output tx_valid,input tx_ready,
 output reg cmd_valid,input cmd_ready,output reg [7:0] cmd_type,cmd_seq,
 output [31:0] cmd_addr,cmd_length,cmd_crc,output reg control_error,
 input rsp_valid,output rsp_ready,input [7:0] rsp_type,rsp_seq,rsp_error,input [31:0] rsp_crc
);
 reg [2:0] state;reg [4:0] pos;reg [15:0] crc,len;reg [7:0] typ,seq,crc_lo;
 localparam TIMEOUT_BITS=(TIMEOUT_CYCLES>1)?$clog2(TIMEOUT_CYCLES):1;
 reg [95:0] payload;reg [TIMEOUT_BITS-1:0] timeout;
 assign cmd_addr=payload[31:0];assign cmd_length=payload[63:32];assign cmd_crc=payload[95:64];
 reg [3:0] outpos,outlen;
 reg [7:0] outtype,outseq,outerror;
 reg [31:0] outpayload;
 reg [15:0] outcrc;
 function [15:0] crc16;
  input [15:0] old;input [7:0] data;integer k;reg [15:0] t;
  begin t=old^{data,8'd0};for(k=0;k<8;k=k+1)t=t[15]?(t<<1)^16'h1021:t<<1;crc16=t;end
 endfunction
 assign tx_valid=outpos<outlen;assign rsp_ready=outpos==outlen;
 // UART latches each byte at the handshake. Update CRC one byte at a time,
 // replacing the former eight-byte combinational CRC cascade.
 always @* begin
  case(outpos)
   0:tx_byte=8'ha5;1:tx_byte=8'h5a;
   2:tx_byte=outtype;3:tx_byte=outseq;
   4:tx_byte={5'd0,outlen[2:0]};5:tx_byte=0;
   6:tx_byte=(outtype==8'hff)?outerror:outpayload[7:0];
   7:tx_byte=outpayload[15:8];8:tx_byte=outpayload[23:16];
   9:tx_byte=outpayload[31:24];default:tx_byte=0;
  endcase
  if(outpos==outlen-4'd2)tx_byte=outcrc[7:0];
  else if(outpos==outlen-4'd1)tx_byte=outcrc[15:8];
 end
 always @(posedge clk)begin
  if(reset)begin state<=0;pos<=0;crc<=16'hffff;len<=0;typ<=0;seq<=0;crc_lo<=0;payload<=0;timeout<=0;
   cmd_valid<=0;cmd_type<=0;cmd_seq<=0;control_error<=0;outpos<=0;outlen<=0;
   outtype<=0;outseq<=0;outerror<=0;outpayload<=0;outcrc<=16'hffff;end
  else begin
   control_error<=0;
   if(cmd_valid&&cmd_ready)cmd_valid<=0;
   if(tx_valid&&tx_ready)begin
    outpos<=outpos+1'b1;
    if(outpos>=4'd2 && outpos<outlen-4'd2)outcrc<=crc16(outcrc,tx_byte);
   end
   if(rsp_valid&&rsp_ready)begin
    outtype<=rsp_type;outseq<=rsp_seq;outerror<=rsp_error;outpayload<=rsp_crc;
    outpos<=0;outlen<=(rsp_type==8'h82)?12:(rsp_type==8'hff)?9:8;
    outcrc<=16'hffff;
   end
   if(state!=0)begin
    if(timeout==TIMEOUT_CYCLES-1)begin state<=0;control_error<=1;timeout<=0;end
    else timeout<=timeout+1;
   end
   if(rx_error)begin state<=0;control_error<=1;end
   else if(rx_valid)begin
    timeout<=0;
    case(state)
     0:if(rx_byte==8'ha5)state<=1;
     1:if(rx_byte==8'h5a)begin
      if(cmd_valid)begin state<=0;control_error<=1;end
      else begin state<=2;pos<=0;crc<=16'hffff;payload<=0;end
     end else if(rx_byte!=8'ha5)state<=0;
     2:begin
      crc<=crc16(crc,rx_byte);pos<=pos+1'b1;
      case(pos)
       0:typ<=rx_byte;1:seq<=rx_byte;2:len[7:0]<=rx_byte;
       3:begin
        len[15:8]<=rx_byte;
        if(rx_byte!=0 || !(((typ==1||typ==8'h10)&&len[7:0]==12)||(typ==2&&len[7:0]==0)))begin state<=0;control_error<=1;end
        else state<=len[7:0]==0?4:3;
        pos<=0;
       end
      endcase
     end
     3:begin payload[pos*8 +:8]<=rx_byte;crc<=crc16(crc,rx_byte);pos<=pos+1'b1;if(pos+1==len)state<=4;end
     4:begin crc_lo<=rx_byte;state<=5;end
     5:begin
      state<=0;
      if({rx_byte,crc_lo}!=crc||cmd_valid)control_error<=1;
      else begin cmd_valid<=1;cmd_type<=typ;cmd_seq<=seq;end
     end
     default:state<=0;
    endcase
   end
  end
 end
endmodule
