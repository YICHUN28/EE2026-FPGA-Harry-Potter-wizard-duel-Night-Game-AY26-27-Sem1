`timescale 1ns/1ps
module button_filter #(parameter STABLE_CYCLES=500000)(
    input wire clk,input wire rst,input wire raw,output reg pressed
);
    (* ASYNC_REG="TRUE" *) reg [1:0] sync;
    reg value;reg [31:0] count;
    always @(posedge clk)begin
        if(rst)begin sync<=0;value<=0;count<=0;pressed<=0;end
        else begin
            sync<={sync[0],raw};pressed<=0;
            if(sync[1]==value)count<=0;
            else if(count==STABLE_CYCLES-1)begin value<=sync[1];count<=0;if(sync[1])pressed<=1;end
            else count<=count+1'b1;
        end
    end
endmodule

module seven_segment(input wire clk,input wire rst,input wire [15:0] digits,
    output reg [6:0] seg,output reg [3:0] an,output wire dp);
    reg [17:0] divider;reg [3:0] digit;
    assign dp=1'b1;
    always @(posedge clk)if(rst)divider<=0;else divider<=divider+1'b1;
    always @*begin
        case(divider[17:16])
            0:begin an=4'b1110;digit=digits[3:0];end
            1:begin an=4'b1101;digit=digits[7:4];end
            2:begin an=4'b1011;digit=digits[11:8];end
            default:begin an=4'b0111;digit=digits[15:12];end
        endcase
        case(digit)
            0:seg=7'b1000000;1:seg=7'b1111001;2:seg=7'b0100100;3:seg=7'b0110000;
            4:seg=7'b0011001;5:seg=7'b0010010;6:seg=7'b0000010;7:seg=7'b1111000;
            8:seg=7'b0000000;9:seg=7'b0010000;10:seg=7'b0001000;11:seg=7'b0000011;
            12:seg=7'b1000110;13:seg=7'b0100001;14:seg=7'b0000110;default:seg=7'b1111111;
        endcase
    end
endmodule

// Debounced button with a short and a long press (Yichun, OLED v2): short_press is a one-clock pulse
// when the button is released before HOLD_CYCLES, long_press a one-clock pulse once it has been held
// for HOLD_CYCLES (then the release gives no short press). btnD: short = menu step back, long = OLED sleep,
// so stepping through the menu can no longer switch the OLED off by accident.
module button_hold #(parameter STABLE_CYCLES=500000,parameter HOLD_CYCLES=150000000)(
    input wire clk,input wire rst,input wire raw,output reg short_press,output reg long_press
);
    (* ASYNC_REG="TRUE" *) reg [1:0] sync;
    reg value,fired;reg [31:0] count,held;
    always @(posedge clk)begin
        if(rst)begin sync<=0;value<=0;fired<=0;count<=0;held<=0;short_press<=0;long_press<=0;end
        else begin
            sync<={sync[0],raw};short_press<=0;long_press<=0;
            if(sync[1]==value)count<=0;
            else if(count==STABLE_CYCLES-1)begin
                value<=sync[1];count<=0;
                if(!sync[1] && !fired)short_press<=1;
                if(!sync[1])begin fired<=0;held<=0;end
            end
            else count<=count+1'b1;
            if(value && !fired)begin
                if(held==HOLD_CYCLES-1)begin long_press<=1;fired<=1;end
                else held<=held+1'b1;
            end
        end
    end
endmodule
