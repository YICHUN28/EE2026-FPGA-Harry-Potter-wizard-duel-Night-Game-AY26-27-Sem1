`timescale 1ns/1ps
module spi_byte_tx #(parameter HALF_CYCLES=10)(
    input wire clk,input wire rst,input wire start,input wire [7:0] data,input wire data_mode,
    output reg busy,output reg done,output reg cs_n,output reg sck,output reg mosi,output reg dc
);
    reg [7:0] shift;reg [2:0] bit_index;reg [15:0] count;
    always @(posedge clk)begin
        if(rst)begin busy<=0;done<=0;cs_n<=1;sck<=0;mosi<=0;dc<=0;shift<=0;bit_index<=7;count<=0;end
        else begin
            done<=0;
            if(!busy)begin
                if(start)begin busy<=1;cs_n<=0;sck<=0;dc<=data_mode;mosi<=data[7];shift<=data;bit_index<=7;count<=0;end
            end else if(count==HALF_CYCLES-1)begin
                count<=0;
                if(!sck)sck<=1;
                else begin
                    sck<=0;
                    if(bit_index==0)begin busy<=0;done<=1;cs_n<=1;end
                    else begin bit_index<=bit_index-1'b1;shift<={shift[6:0],1'b0};mosi<=shift[6];end
                end
            end else count<=count+1'b1;
        end
    end
endmodule

// SSD1331, 96x64 RGB565. Power-up: logic on -> init / clear -> VCCEN -> 100 ms -> display on (AF).
module oled_rgb #(
    parameter POWER_DELAY_CYCLES=10000000,parameter LOGIC_DELAY_CYCLES=100000,
    parameter RESET_DELAY_CYCLES=2000,parameter SPI_HALF_CYCLES=10,
    // pixel_color is valid PIXEL_LATENCY clocks after pixel_index changes
    // (0 = combinational renderer, 4 = pipelined oled_ui).
    parameter PIXEL_LATENCY=0
)(
    input wire clk,input wire rst,input wire enable,
    output reg [12:0] pixel_index,input wire [15:0] pixel_color,
    output reg ready,output reg frame_done,
    output wire cs_n,output wire sck,output wire mosi,output wire dc,
    output reg res_n,output reg vccen,output reg pmoden
);
    localparam SLEEP=0,LOGIC_WAIT=1,RESET_LOW=2,RESET_HIGH=3,INIT_SEND=4,INIT_WAIT=5,
               CLEAR_WAIT=6,POWER_WAIT=7,ON_SEND=8,ON_WAIT=9,
               FRAME_BEGIN=10,CMD_SEND=11,CMD_WAIT=12,PIX_FETCH=13,
               HIGH_SEND=14,HIGH_WAIT=15,LOW_SEND=16,LOW_WAIT=17,
               OFF_SEND=18,OFF_WAIT=19,OFF_DELAY=20;
    reg [4:0] state;reg [31:0] timer;reg [5:0] init_index;reg [2:0] cmd_index;
    reg [15:0] color_hold;reg spi_start,spi_mode;reg [7:0] spi_data;
    reg [3:0] fetch_wait;
    wire spi_busy,spi_done;
    spi_byte_tx #(.HALF_CYCLES(SPI_HALF_CYCLES)) spi(clk,rst,spi_start,spi_data,spi_mode,
                                                  spi_busy,spi_done,cs_n,sck,mosi,dc);
    function [7:0] init_byte;
        input [5:0] idx;
        begin case(idx)
            0:init_byte=8'hae;1:init_byte=8'ha0;2:init_byte=8'h72;3:init_byte=8'ha1;4:init_byte=0;
            5:init_byte=8'ha2;6:init_byte=0;7:init_byte=8'ha4;8:init_byte=8'ha8;9:init_byte=8'h3f;
            10:init_byte=8'had;11:init_byte=8'h8e;12:init_byte=8'hb0;13:init_byte=8'h0b;
            14:init_byte=8'hb1;15:init_byte=8'h31;16:init_byte=8'hb3;17:init_byte=8'hf0;
            18:init_byte=8'h8a;19:init_byte=8'h64;20:init_byte=8'h8b;21:init_byte=8'h78;
            22:init_byte=8'h8c;23:init_byte=8'h64;24:init_byte=8'hbb;25:init_byte=8'h3a;
            26:init_byte=8'hbe;27:init_byte=8'h3e;28:init_byte=8'h87;29:init_byte=8'h06;
            30:init_byte=8'h81;31:init_byte=8'h91;32:init_byte=8'h82;33:init_byte=8'h50;
            34:init_byte=8'h83;35:init_byte=8'h7d;36:init_byte=8'h25;37:init_byte=0;
            38:init_byte=0;39:init_byte=8'h5f;40:init_byte=8'h3f;default:init_byte=0;
        endcase end
    endfunction
    function [7:0] window_byte;
        input [2:0] idx;
        begin case(idx)0:window_byte=8'h15;1:window_byte=0;2:window_byte=8'h5f;
            3:window_byte=8'h75;4:window_byte=0;default:window_byte=8'h3f;endcase end
    endfunction
    always @(posedge clk)begin
        if(rst)begin
            state<=SLEEP;timer<=0;init_index<=0;cmd_index<=0;color_hold<=0;spi_start<=0;spi_mode<=0;spi_data<=0;
            pixel_index<=0;ready<=0;frame_done<=0;res_n<=0;vccen<=0;pmoden<=0;fetch_wait<=0;
        end else begin
            spi_start<=0;frame_done<=0;
            case(state)
                SLEEP:if(enable)begin pmoden<=1;res_n<=0;timer<=0;state<=LOGIC_WAIT;end
                LOGIC_WAIT:if(timer==LOGIC_DELAY_CYCLES-1)begin timer<=0;state<=RESET_LOW;end else timer<=timer+1'b1;
                RESET_LOW:if(timer==RESET_DELAY_CYCLES-1)begin res_n<=1;timer<=0;state<=RESET_HIGH;end else timer<=timer+1'b1;
                RESET_HIGH:if(timer==RESET_DELAY_CYCLES-1)begin init_index<=0;state<=INIT_SEND;end else timer<=timer+1'b1;
                INIT_SEND:if(!spi_busy)begin spi_data<=init_byte(init_index);spi_mode<=0;spi_start<=1;state<=INIT_WAIT;end
                INIT_WAIT:if(spi_done)begin
                    if(init_index==40)begin timer<=0;state<=CLEAR_WAIT;end
                    else begin init_index<=init_index+1'b1;state<=INIT_SEND;end
                end
                CLEAR_WAIT:if(timer==LOGIC_DELAY_CYCLES-1)begin vccen<=1;timer<=0;state<=POWER_WAIT;end else timer<=timer+1'b1;
                POWER_WAIT:if(timer==POWER_DELAY_CYCLES-1)state<=ON_SEND;else timer<=timer+1'b1;
                ON_SEND:if(!spi_busy)begin spi_data<=8'haf;spi_mode<=0;spi_start<=1;state<=ON_WAIT;end
                ON_WAIT:if(spi_done)begin ready<=1;state<=FRAME_BEGIN;end
                FRAME_BEGIN:begin
                    if(!enable)state<=OFF_SEND;
                    else begin cmd_index<=0;pixel_index<=0;state<=CMD_SEND;end
                end
                CMD_SEND:if(!spi_busy)begin spi_data<=window_byte(cmd_index);spi_mode<=0;spi_start<=1;state<=CMD_WAIT;end
                CMD_WAIT:if(spi_done)begin
                    if(cmd_index==5)begin fetch_wait<=0;state<=PIX_FETCH;end
                    else begin cmd_index<=cmd_index+1'b1;state<=CMD_SEND;end
                end
                PIX_FETCH:if(fetch_wait==PIXEL_LATENCY)begin color_hold<=pixel_color;state<=HIGH_SEND;end
                    else fetch_wait<=fetch_wait+1'b1;
                HIGH_SEND:if(!spi_busy)begin spi_data<=color_hold[15:8];spi_mode<=1;spi_start<=1;state<=HIGH_WAIT;end
                HIGH_WAIT:if(spi_done)state<=LOW_SEND;
                LOW_SEND:if(!spi_busy)begin spi_data<=color_hold[7:0];spi_mode<=1;spi_start<=1;state<=LOW_WAIT;end
                LOW_WAIT:if(spi_done)begin
                    if(pixel_index==6143)begin frame_done<=1;state<=FRAME_BEGIN;end
                    else begin pixel_index<=pixel_index+1'b1;fetch_wait<=0;state<=PIX_FETCH;end
                end
                OFF_SEND:if(!spi_busy)begin spi_data<=8'hae;spi_mode<=0;spi_start<=1;state<=OFF_WAIT;end
                OFF_WAIT:if(spi_done)begin ready<=0;vccen<=0;timer<=0;state<=OFF_DELAY;end
                OFF_DELAY:if(timer==POWER_DELAY_CYCLES-1)begin pmoden<=0;res_n<=0;state<=SLEEP;end else timer<=timer+1'b1;
                default:state<=SLEEP;
            endcase
        end
    end
endmodule
