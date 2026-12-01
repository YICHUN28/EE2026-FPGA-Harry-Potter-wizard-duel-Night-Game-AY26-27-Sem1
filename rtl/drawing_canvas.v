`timescale 1ns/1ps
module drawing_canvas(
    input wire clk,input wire rst,input wire clear,input wire locked,
    input wire packet_valid,input wire signed [8:0] dx,input wire signed [8:0] dy,
    input wire left_button,
    output reg [783:0] bitmap,output wire [5:0] cursor_x,output wire [5:0] cursor_y,
    output wire painting
);
    reg [7:0] pos_x,pos_y; // 4 mouse counts = 1 OLED pixel
    wire signed [10:0] candidate_x=$signed({3'b000,pos_x})+$signed({{2{dx[8]}},dx});
    wire signed [10:0] candidate_y=$signed({3'b000,pos_y})-$signed({{2{dy[8]}},dy});
    wire [7:0] next_pos_x=candidate_x<0?8'd0:candidate_x>220?8'd220:candidate_x[7:0];
    wire [7:0] next_pos_y=candidate_y<0?8'd0:candidate_y>220?8'd220:candidate_y[7:0];
    assign cursor_x=pos_x[7:2];assign cursor_y=pos_y[7:2];
    reg previous_left,active;reg [1:0] brush;
    reg [4:0] last_x,last_y,x0,y0,x1,y1;
    reg signed [6:0] delta_x,delta_y,step_x,step_y;
    reg signed [8:0] err;
    wire signed [9:0] twice_err=$signed({err[8],err})<<<1;
    reg signed [8:0] next_err;
    reg [4:0] next_x0,next_y0;
    wire [5:0] brush_x={1'b0,x0}+{5'd0,brush[0]};
    wire [5:0] brush_y={1'b0,y0}+{5'd0,brush[1]};
    wire canvas_write=active && !locked && brush_x<28 && brush_y<28;
    wire [9:0] write_addr=brush_y*10'd28+brush_x;
    // one brush pixel written per clock
    always @(posedge clk)begin
        if(rst || clear)bitmap<=0;
        else if(canvas_write && write_addr<784)bitmap[write_addr]<=1'b1;
    end
    assign painting=active;
    always @* begin
        next_x0=x0;next_y0=y0;next_err=err;
        if(twice_err >= $signed(delta_y))begin next_err=next_err+delta_y;next_x0=x0+step_x;end
        if(twice_err <= $signed(delta_x))begin next_err=next_err+delta_x;next_y0=y0+step_y;end
    end
    wire [4:0] packet_x=next_pos_x[7:3],packet_y=next_pos_y[7:3];
    wire [4:0] from_x=previous_left?last_x:packet_x,from_y=previous_left?last_y:packet_y;
    wire signed [6:0] abs_dx=packet_x>from_x ? {2'd0,packet_x}-{2'd0,from_x}:{2'd0,from_x}-{2'd0,packet_x};
    wire signed [6:0] abs_dy=packet_y>from_y ? {2'd0,packet_y}-{2'd0,from_y}:{2'd0,from_y}-{2'd0,packet_y};
    always @(posedge clk)begin
        if(rst)begin
            pos_x<=8'd108;pos_y<=8'd108;previous_left<=0;active<=0;brush<=0;
            last_x<=0;last_y<=0;x0<=0;y0<=0;x1<=0;y1<=0;delta_x<=0;delta_y<=0;step_x<=1;step_y<=1;err<=0;
        end else begin
            if(packet_valid)begin pos_x<=next_pos_x;pos_y<=next_pos_y;end
            if(clear)begin active<=0;previous_left<=0;end
            else if(locked)begin active<=0;previous_left<=0;end
            else begin
                if(active)begin
                    if(brush==3)begin
                        brush<=0;
                        if(x0==x1 && y0==y1)active<=0;
                        else begin x0<=next_x0;y0<=next_y0;err<=next_err;end
                    end else brush<=brush+1'b1;
                end
                if(packet_valid)begin
                    if(!left_button)previous_left<=0;
                    else if(!active)begin
                        x0<=from_x;y0<=from_y;x1<=packet_x;y1<=packet_y;
                        delta_x<=abs_dx;delta_y<=-abs_dy;err<=abs_dx-abs_dy;
                        step_x<=packet_x>=from_x?7'sd1:-7'sd1;step_y<=packet_y>=from_y?7'sd1:-7'sd1;
                        last_x<=packet_x;last_y<=packet_y;previous_left<=1;brush<=0;active<=1;
                    end
                end
            end
        end
    end
endmodule
