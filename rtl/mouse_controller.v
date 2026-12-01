`timescale 1ns/1ps
module mouse_controller #(
    parameter CLK_HZ=100000000,parameter STARTUP_CYCLES=50000000
)(
    input wire clk,input wire rst,inout wire ps2_clk,inout wire ps2_data,
    output reg ready,output reg packet_valid,
    output reg signed [8:0] dx,output reg signed [8:0] dy,
    output reg left_button,output reg right_button,output reg middle_button,
    output reg error_sticky
);
    localparam BOOT=0,SEND=1,WAIT_TX=2,WAIT_ACK=3,WAIT_AA=4,WAIT_ID=5,STREAM=6;
    reg [2:0] state;
    reg [1:0] command_index,packet_index;
    reg [7:0] status,xbyte;
    reg [31:0] timer;
    reg tx_start; reg [7:0] tx_byte;
    wire tx_busy,tx_done,tx_error,rx_valid,rx_error;
    wire [7:0] rx_byte;
    ps2_link #(.CLK_HZ(CLK_HZ)) link(clk,rst,ps2_clk,ps2_data,tx_start,tx_byte,
                                    tx_busy,tx_done,tx_error,rx_valid,rx_byte,rx_error);
    always @(posedge clk) begin
        if (rst) begin
            state<=BOOT; command_index<=0; packet_index<=0; timer<=0; tx_start<=0; tx_byte<=0;
            ready<=0; packet_valid<=0; dx<=0; dy<=0; status<=0; xbyte<=0;
            left_button<=0; right_button<=0; middle_button<=0; error_sticky<=0;
        end else begin
            tx_start<=0; packet_valid<=0;
            if (rx_error || tx_error) error_sticky<=1;
            case(state)
                BOOT: begin
                    ready<=0; packet_index<=0;
                    if (timer==STARTUP_CYCLES-1) begin timer<=0; command_index<=0; state<=SEND; end
                    else timer<=timer+1'b1;
                end
                SEND: if (!tx_busy) begin
                    case(command_index) 0:tx_byte<=8'hff; 1:tx_byte<=8'hea; default:tx_byte<=8'hf4; endcase
                    tx_start<=1; timer<=0; state<=WAIT_TX;
                end
                WAIT_TX: begin
                    if (tx_error) begin timer<=0; state<=BOOT; end
                    else if (tx_done) begin timer<=0; state<=WAIT_ACK; end
                end
                WAIT_ACK: begin
                    if (rx_valid) begin
                        if (rx_byte==8'hfa) begin
                            timer<=0;
                            if (command_index==0) state<=WAIT_AA;
                            else if (command_index==1) begin command_index<=2; state<=SEND; end
                            else begin ready<=1; packet_index<=0; state<=STREAM; end
                        end else if (rx_byte==8'hfe) state<=SEND;
                    end
                    if (timer==CLK_HZ-1) begin timer<=0; state<=BOOT; end else timer<=timer+1'b1;
                end
                WAIT_AA: begin
                    if (rx_valid && rx_byte==8'haa) begin timer<=0; state<=WAIT_ID; end
                    else if (timer==CLK_HZ-1) begin timer<=0; state<=BOOT; end else timer<=timer+1'b1;
                end
                WAIT_ID: begin
                    if (rx_valid) begin
                        // After FF the mouse ID must be 00: 3-byte packets, no wheel extension.
                        if (rx_byte==0) begin command_index<=1; timer<=0; state<=SEND; end
                        else begin error_sticky<=1; timer<=0; state<=BOOT; end
                    end else if (timer==CLK_HZ-1) begin timer<=0; state<=BOOT; end else timer<=timer+1'b1;
                end
                STREAM: begin
                    if (rx_error || (packet_index!=0 && timer==CLK_HZ/100-1)) begin packet_index<=0; timer<=0; end
                    else if (rx_valid) begin
                        timer<=0;
                        case(packet_index)
                            0: if (rx_byte[3]) begin status<=rx_byte; packet_index<=1; end
                            1: begin xbyte<=rx_byte; packet_index<=2; end
                            2: begin
                                left_button<=status[0]; right_button<=status[1]; middle_button<=status[2];
                                dx<=status[6] ? 9'sd0:$signed({status[4],xbyte});
                                dy<=status[7] ? 9'sd0:$signed({status[5],rx_byte});
                                packet_valid<=1; packet_index<=0;
                            end
                            default:packet_index<=0;
                        endcase
                    end else if (packet_index!=0) timer<=timer+1'b1;
                end
                default: begin timer<=0; ready<=0; state<=BOOT; end
            endcase
        end
    end
endmodule
