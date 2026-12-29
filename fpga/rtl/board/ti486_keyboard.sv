// Convert STM32 4B + set-2 frames and answer the AT keyboard controller.
// ps2_device holds host[8] until rd, and rejects writes during that cycle.
// Queue the command response for the *next* cycle, once the flag is clear.
module ti486_keyboard (
    input wire clk, reset,
    input wire rx_valid, input wire [7:0] rx_data,
    input wire [8:0] host, output wire host_clear,
    output wire [7:0] data, output wire valid
);
    reg prefix;
    reg [7:0] scan;
    reg scan_pending;
    reg [23:0] reply;
    reg [1:0] count;
    reg param_pending, set_query;
    assign host_clear = host[8];
    assign data = count != 0 ? reply[7:0] : scan;
    assign valid = !reset && !host[8] && (count != 0 || scan_pending);

    always @(posedge clk) begin
        if (reset) begin
            prefix <= 0;
            scan_pending <= 0;
            count <= 0;
            param_pending <= 0;
            set_query <= 0;
        end else begin
            if (valid && count == 0) scan_pending <= 0;
            if (rx_valid) begin
                prefix <= !prefix && rx_data == 8'h4B;
                if (prefix) begin
                    scan <= rx_data;
                    scan_pending <= 1;
                end
            end
            if (host[8]) begin
                count <= 1;
                reply <= 24'h0000FA;
                param_pending <= 0;
                set_query <= 0;
                if (param_pending) begin
                    if (set_query && host[7:0] == 0) begin
                        reply <= 24'h0002FA;
                        count <= 2;
                    end
                end else case (host[7:0])
                    8'hED, 8'hF3: param_pending <= 1; // LED mask / typematic
                    8'hF0: begin param_pending <= 1; set_query <= 1; end
                    8'hEE: reply <= 24'h0000EE;
                    8'hFF: begin reply <= 24'h00AAFA; count <= 2; end
                    8'hF2: begin reply <= 24'h83ABFA; count <= 3; end
                    default: ; // ACK enable, disable and defaults
                endcase
            end else if (count != 0) begin
                reply <= {8'b0,reply[23:8]};
                count <= count - 1'b1;
            end
        end
    end
endmodule
