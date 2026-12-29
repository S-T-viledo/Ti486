// PS/2 standard 3-button mouse. USB motion arrives as A<button>, 9<xHi>,
// 9<xLo>, 9<yHi>, 9<yLo>. Neither 4B (key) nor D6 (TF) can occur.
// ps2_device clears its FIFO when the controller writes a command.
module ti486_mouse (
    input wire clk, reset, rx_valid,
    input wire [7:0] rx_data,
    input wire [8:0] host,
    input wire tx_empty,
    output wire host_clear, valid,
    output wire [7:0] data
);
    reg [2:0] nibbles, buttons;
    reg [11:0] motion;
    wire start_frame = rx_data[7:3] == 5'b10100;
    wire digit = rx_valid && rx_data[7:4] == 4'h9;
    wire complete = digit && nibbles==1;
    wire [7:0] dx = motion[11:4];
    wire [8:0] dy = -{motion[3],motion[3:0],rx_data[3:0]};
    wire [23:0] packet = {dy[7:0],dx,2'b00,dy[8],dx[7],1'b1,buttons};

    reg [31:0] reply;
    reg [2:0] count;
    reg [1:0] param_kind, resolution;
    reg [7:0] rate;
    reg streaming,remote,scaling;
    reg [23:0] pending;
    reg have;
    assign host_clear = host[8];
    assign valid = !reset && !host[8] && count!=0;
    assign data = reply[7:0];

    always @(posedge clk) begin
        if(reset) begin
            nibbles<=0; buttons<=0; count<=0; param_kind<=0;
            streaming<=0; remote<=0; scaling<=0; resolution<=2; rate<=100;
            pending<=24'h000008; have<=0;
        end else begin
            if(rx_valid) begin
                if(start_frame) begin buttons<=rx_data[2:0]; nibbles<=4; end
                else if(digit && nibbles!=0) begin
                    nibbles<=nibbles-1'b1;
                    motion<={motion[7:0],rx_data[3:0]};
                end else nibbles<=0;
            end
            if(host[8]) begin
                reply<=32'hfa; count<=1; param_kind<=0; have<=0;
                if(param_kind==1) resolution<=host[1:0];
                else if(param_kind==2) rate<=host[7:0];
                else case(host[7:0])
                    8'hff,8'hf6: begin
                        streaming<=0; remote<=0; scaling<=0;
                        resolution<=2; rate<=100; pending<=24'h000008;
                        if(host[7:0]==8'hff) begin reply<=32'h0000aafa; count<=3; end
                    end
                    8'hf2: begin reply<=32'h000000fa; count<=2; end
                    8'hf3: param_kind<=2;
                    8'he8: param_kind<=1;
                    8'he6,8'he7: scaling<=host[0];
                    8'hf4,8'hf5: streaming<=~host[0];
                    8'hf0,8'hea: remote<=host[7:0]==8'hf0;
                    8'he9: begin
                        reply<={rate,6'b0,resolution,1'b0,remote,streaming,scaling,1'b0,
                                buttons[0],buttons[2],buttons[1],8'hfa};
                        count<=4;
                    end
                    8'heb: begin
                        reply<={have ? pending : {16'd0,5'b00001,buttons},8'hfa};
                        count<=4;
                    end
                    default: ;
                endcase
            end else begin
                if(count!=0) begin
                    reply<={8'h00,reply[31:8]}; count<=count-1'b1;
                end else if(have && streaming && !remote && tx_empty) begin
                    reply<={8'h00,pending}; count<=3; have<=0;
                end
                if(complete && (streaming || remote)) begin
                    pending<=packet; have<=1;
                end
            end
        end
    end
endmodule
