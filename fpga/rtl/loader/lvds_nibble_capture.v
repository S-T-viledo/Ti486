// Prototype: capture the four settled LVDS bits while FMC_NWE remains low.
// MIN_LOW_CYCLES is a diagnostic, not a substitute for an external timing budget.
module lvds_nibble_capture #(
    parameter CAPTURE_CYCLES = 2,
    parameter MIN_LOW_CYCLES = 9
) (
    input            clk,
    input            reset_n,
    input            enabled,
    input            space_available,
    input            nwe_n,
    input      [3:0] data_in,
    output reg [3:0] nibble,
    output reg       nibble_valid,
    output reg       short_pulse,
    output reg       unexpected_write
);
    (* async_reg="true" *) reg [2:0] nwe_sync;
    reg       in_write;
    reg       captured;
    reg [3:0] candidate;
    reg [3:0] low_cycles;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            nwe_sync       <= 3'b111;
            in_write       <= 1'b0;
            captured       <= 1'b0;
            candidate      <= 4'd0;
            low_cycles     <= 4'd0;
            nibble         <= 4'd0;
            nibble_valid   <= 1'b0;
            short_pulse    <= 1'b0;
            unexpected_write <= 1'b0;
        end else begin
            nwe_sync     <= {nwe_sync[1:0], nwe_n};
            nibble_valid <= 1'b0;

            if (nwe_sync[2:1] == 2'b10) begin
                in_write   <= enabled && space_available && !short_pulse && !unexpected_write;
                captured   <= 1'b0;
                low_cycles <= 4'd0;
                if (!enabled || !space_available || short_pulse || unexpected_write)
                    unexpected_write <= 1'b1;
            end else if (in_write && !nwe_sync[2]) begin
                if (low_cycles != 4'hf)
                    low_cycles <= low_cycles + 1'b1;
                if (low_cycles == CAPTURE_CYCLES && !captured) begin
                    candidate <= data_in;
                    captured  <= 1'b1;
                end
            end

            if (nwe_sync[2:1] == 2'b01) begin
                if (in_write && (!captured || low_cycles < MIN_LOW_CYCLES))
                    short_pulse <= 1'b1;
                else if (in_write) begin
                    nibble       <= candidate;
                    nibble_valid <= 1'b1;
                end
                in_write <= 1'b0;
            end
        end
    end
endmodule
