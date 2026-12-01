`timescale 1ns/1ps
// 12-bit sequential divider: no combinational divider in one 100 MHz cycle.
module unsigned_div12(input wire clk,input wire rst,input wire start,
    input wire [11:0] numerator,input wire [11:0] denominator,
    output reg done,output reg [11:0] quotient);
    reg active; reg [3:0] count; reg [11:0] shift,divisor; reg [12:0] remainder;
    wire [12:0] trial={remainder[11:0],shift[11]};
    always @(posedge clk) begin
        if(rst) begin active<=0; done<=0; quotient<=0; count<=0; shift<=0; divisor<=1; remainder<=0; end
        else begin
            done<=0;
            if(start && !active) begin active<=1; shift<=numerator; divisor<=denominator; remainder<=0; count<=0; end
            else if(active) begin
                if(trial>={1'b0,divisor}) begin remainder<=trial-{1'b0,divisor}; shift<={shift[10:0],1'b1}; end
                else begin remainder<=trial; shift<={shift[10:0],1'b0}; end
                if(count==11) begin
                    quotient<={shift[10:0],(trial>={1'b0,divisor})}; done<=1; active<=0;
                end else count<=count+1'b1;
            end
        end
    end
endmodule

module input_normalizer(
    input wire clk,input wire rst,input wire start,input wire normalize,
    output reg [9:0] canvas_addr,input wire canvas_bit,
    output reg pixel_we,output reg [9:0] pixel_addr,output reg pixel_bit,
    output reg busy,output reg done,output reg empty
);
    localparam IDLE=0,SCAN=1,DIMS=2,DIV_W=3,WAIT_W=4,DIV_H=5,WAIT_H=6,
               MAP_INIT=7,MAP_X=8,WAIT_X=9,MAP_Y=10,WAIT_Y=11,
               COPY_ADDR=12,COPY_WRITE=13,FINISH=14,SCAN_LAST=15,COPY_WAIT=16;
    reg [4:0] state;
    reg [4:0] x,y,min_x,min_y,max_x,max_y;
    reg found,do_normalize;
    reg [5:0] width,height,longest,dst_w,dst_h,offset_x,offset_y;
    reg [4:0] map_index;
    reg [4:0] xmap[0:27],ymap[0:27];
    reg xvalid[0:27],yvalid[0:27];
    reg div_start;reg [11:0] numerator,denominator;
    wire div_done;wire [11:0] quotient;
    // Timing: canvas_bit comes through the 784:1 canvas mux, so it is registered
    // (canvas_q) before any logic uses it. SCAN evaluates each pixel one cycle
    // later from scan_x/scan_y, and COPY waits one cycle for the read.
    reg canvas_q;
    always @(posedge clk) canvas_q<=canvas_bit;
    reg scan_valid;reg [4:0] scan_x,scan_y;
    // Mapping numerators (2*d+1)*size are built by addition instead of a DSP multiply.
    reg [11:0] x_numerator,y_numerator;
    unsigned_div12 divider(clk,rst,div_start,numerator,denominator,div_done,quotient);
    always @(posedge clk) begin
        if(rst) begin
            state<=IDLE; canvas_addr<=0; pixel_we<=0; pixel_addr<=0; pixel_bit<=0;
            busy<=0; done<=0; empty<=0; x<=0;y<=0;min_x<=27;min_y<=27;max_x<=0;max_y<=0;
            found<=0;do_normalize<=0;width<=0;height<=0;longest<=0;dst_w<=1;dst_h<=1;
            offset_x<=0;offset_y<=0;map_index<=0;div_start<=0;numerator<=0;denominator<=1;
            scan_valid<=0;scan_x<=0;scan_y<=0;x_numerator<=0;y_numerator<=0;
        end else begin
            pixel_we<=0; done<=0; div_start<=0; scan_valid<=0;
            case(state)
                IDLE: if(start) begin
                    busy<=1;empty<=0;found<=0;do_normalize<=normalize;
                    min_x<=27;min_y<=27;max_x<=0;max_y<=0;x<=0;y<=0;canvas_addr<=0;state<=SCAN;
                end
                SCAN: begin
                    // This pixel's bit arrives in canvas_q next cycle (see bounding box update below).
                    scan_valid<=1; scan_x<=x; scan_y<=y;
                    if(canvas_addr==783) state<=SCAN_LAST;
                    else begin
                        canvas_addr<=canvas_addr+1'b1;
                        if(x==27)begin x<=0;y<=y+1'b1;end else x<=x+1'b1;
                    end
                end
                SCAN_LAST: state<=DIMS; // last pixel is evaluated in this cycle
                DIMS: begin
                    if(!found)begin empty<=1;state<=FINISH;end
                    else if(!do_normalize)begin x<=0;y<=0;state<=COPY_ADDR;end
                    else begin
                        width<={1'b0,max_x}-{1'b0,min_x}+1'b1;
                        height<={1'b0,max_y}-{1'b0,min_y}+1'b1;
                        longest<=(max_x-min_x > max_y-min_y) ?
                            {1'b0,max_x}-{1'b0,min_x}+1'b1:{1'b0,max_y}-{1'b0,min_y}+1'b1;
                        state<=DIV_W;
                    end
                end
                DIV_W:begin numerator<=width*12'd20+(longest>>1);denominator<=longest;div_start<=1;state<=WAIT_W;end
                WAIT_W:if(div_done)begin dst_w<=(quotient==0)?6'd1:quotient[5:0];state<=DIV_H;end
                DIV_H:begin numerator<=height*12'd20+(longest>>1);denominator<=longest;div_start<=1;state<=WAIT_H;end
                WAIT_H:if(div_done)begin dst_h<=(quotient==0)?6'd1:quotient[5:0];state<=MAP_INIT;end
                MAP_INIT:begin
                    offset_x<=(6'd28-dst_w)>>1;offset_y<=(6'd28-dst_h)>>1;map_index<=0;
                    x_numerator<={6'd0,width};y_numerator<={6'd0,height};state<=MAP_X;
                end
                MAP_X:begin
                    if({1'b0,map_index}<offset_x || {1'b0,map_index}>=offset_x+dst_w)begin
                        xvalid[map_index]<=0;xmap[map_index]<=0;state<=MAP_Y;
                    end else begin
                        // nearest neighbour at the pixel centre: floor((2*dx+1)*src_w/(2*dst_w))
                        // numerator=(2*(map_index-offset_x)+1)*width; valid indices come in order.
                        numerator<=x_numerator;x_numerator<=x_numerator+{5'd0,width,1'b0};
                        denominator<=dst_w*12'd2;div_start<=1;state<=WAIT_X;
                    end
                end
                WAIT_X:if(div_done)begin xvalid[map_index]<=1;xmap[map_index]<=min_x+quotient[4:0];state<=MAP_Y;end
                MAP_Y:begin
                    if({1'b0,map_index}<offset_y || {1'b0,map_index}>=offset_y+dst_h)begin
                        yvalid[map_index]<=0;ymap[map_index]<=0;
                        if(map_index==27)begin x<=0;y<=0;state<=COPY_ADDR;end
                        else begin map_index<=map_index+1'b1;state<=MAP_X;end
                    end else begin
                        numerator<=y_numerator;y_numerator<=y_numerator+{5'd0,height,1'b0};
                        denominator<=dst_h*12'd2;div_start<=1;state<=WAIT_Y;
                    end
                end
                WAIT_Y:if(div_done)begin
                    yvalid[map_index]<=1;ymap[map_index]<=min_y+quotient[4:0];
                    if(map_index==27)begin x<=0;y<=0;state<=COPY_ADDR;end
                    else begin map_index<=map_index+1'b1;state<=MAP_X;end
                end
                COPY_ADDR:begin
                    canvas_addr<=do_normalize ? ymap[y]*10'd28+xmap[x] : y*10'd28+x;
                    state<=COPY_WAIT;
                end
                COPY_WAIT: state<=COPY_WRITE; // canvas_q is loaded at the end of this cycle
                COPY_WRITE:begin
                    pixel_addr<=y*10'd28+x;
                    pixel_bit<=do_normalize ? (xvalid[x] && yvalid[y] && canvas_q):canvas_q;
                    pixel_we<=1;
                    if(x==27 && y==27)state<=FINISH;
                    else begin
                        if(x==27)begin x<=0;y<=y+1'b1;end else x<=x+1'b1;
                        state<=COPY_ADDR;
                    end
                end
                FINISH:begin busy<=0;done<=1;state<=IDLE;end
                default:state<=IDLE;
            endcase
            // Bounding box from the registered canvas bit of the previous SCAN cycle.
            if(scan_valid && canvas_q) begin
                found<=1;
                if(scan_x<min_x)min_x<=scan_x; if(scan_x>max_x)max_x<=scan_x;
                if(scan_y<min_y)min_y<=scan_y; if(scan_y>max_y)max_y<=scan_y;
            end
        end
    end
endmodule
