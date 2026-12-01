`timescale 1ns/1ps
// PS/2 open-drain link: drives 0 or Z only. All logic runs in the system clock domain.
module ps2_link #(parameter CLK_HZ=100000000)(
    input wire clk,input wire rst,inout wire ps2_clk,inout wire ps2_data,
    input wire tx_start,input wire [7:0] tx_byte,
    output wire tx_busy,output reg tx_done,output reg tx_error,
    output reg rx_valid,output reg [7:0] rx_byte,output reg rx_error
);
    localparam INHIBIT_CYCLES=CLK_HZ/8000, TIMEOUT_CYCLES=CLK_HZ/500;
    localparam T_IDLE=0,T_INHIBIT=1,T_REQUEST=2,T_BITS=3;
    reg [1:0] tx_state;
    reg drive_clk,drive_data;
    assign ps2_clk=drive_clk ? 1'b0:1'bz;
    assign ps2_data=drive_data ? 1'b0:1'bz;
    assign tx_busy=(tx_state!=T_IDLE);
    (* ASYNC_REG="TRUE" *) reg [1:0] clk_sync,data_sync;
    reg [7:0] clk_filter;
    reg clk_clean,clk_previous;
    wire falling=clk_previous && !clk_clean;
    reg [31:0] tx_timer,rx_timer;
    reg [3:0] tx_index,rx_index;
    reg [7:0] tx_hold,rx_hold;
    reg rx_parity;
    always @(posedge clk) begin
        if (rst) begin
            clk_sync<=2'b11; data_sync<=2'b11; clk_filter<=8'hff; clk_clean<=1; clk_previous<=1;
        end else begin
            clk_sync<={clk_sync[0],ps2_clk}; data_sync<={data_sync[0],ps2_data};
            clk_filter<={clk_filter[6:0],clk_sync[1]};
            if (&clk_filter) clk_clean<=1; else if (~|clk_filter) clk_clean<=0;
            clk_previous<=clk_clean;
        end
    end
    always @(posedge clk) begin
        if (rst) begin
            tx_state<=T_IDLE; drive_clk<=0; drive_data<=0; tx_timer<=0;
            tx_index<=0; tx_hold<=0; tx_done<=0; tx_error<=0;
        end else begin
            tx_done<=0; tx_error<=0;
            case(tx_state)
                T_IDLE: if (tx_start) begin
                    tx_hold<=tx_byte; drive_clk<=1; drive_data<=0; tx_timer<=0; tx_state<=T_INHIBIT;
                end
                T_INHIBIT: if (tx_timer==INHIBIT_CYCLES-1) begin
                    drive_data<=1; tx_timer<=0; tx_state<=T_REQUEST;
                end else tx_timer<=tx_timer+1'b1;
                T_REQUEST: if (tx_timer==CLK_HZ/100000-1) begin
                    drive_clk<=0; tx_timer<=0; tx_index<=0; tx_state<=T_BITS;
                end else tx_timer<=tx_timer+1'b1;
                T_BITS: begin
                    if (tx_timer==TIMEOUT_CYCLES-1) begin
                        tx_error<=1; drive_clk<=0; drive_data<=0; tx_state<=T_IDLE;
                    end else begin
                        tx_timer<=tx_timer+1'b1;
                        if (falling) begin
                            tx_timer<=0;
                            if (tx_index<8) drive_data<=!tx_hold[tx_index];
                            else if (tx_index==8) drive_data<=^tx_hold;
                            else if (tx_index==9) drive_data<=0;
                            else begin
                                if (!data_sync[1]) tx_done<=1; else tx_error<=1;
                                drive_data<=0; tx_state<=T_IDLE;
                            end
                            tx_index<=tx_index+1'b1;
                        end
                    end
                end
                default: begin tx_state<=T_IDLE; drive_clk<=0; drive_data<=0; end
            endcase
        end
    end
    always @(posedge clk) begin
        if (rst) begin rx_index<=0; rx_hold<=0; rx_parity<=0; rx_valid<=0; rx_byte<=0; rx_error<=0; rx_timer<=0; end
        else begin
            rx_valid<=0; rx_error<=0;
            if (tx_busy || tx_start) begin rx_index<=0; rx_timer<=0; end
            else if (falling) begin
                rx_timer<=0;
                if (rx_index==0) begin if (!data_sync[1]) rx_index<=1; end
                else if (rx_index<=8) begin rx_hold[rx_index-1'b1]<=data_sync[1]; rx_index<=rx_index+1'b1; end
                else if (rx_index==9) begin rx_parity<=data_sync[1]; rx_index<=10; end
                else begin
                    rx_index<=0;
                    if (data_sync[1] && ((^rx_hold)^rx_parity)) begin rx_byte<=rx_hold; rx_valid<=1; end
                    else rx_error<=1;
                end
            end else if (rx_index!=0) begin
                if (rx_timer==TIMEOUT_CYCLES-1) begin rx_index<=0; rx_timer<=0; rx_error<=1; end
                else rx_timer<=rx_timer+1'b1;
            end
        end
    end
endmodule
