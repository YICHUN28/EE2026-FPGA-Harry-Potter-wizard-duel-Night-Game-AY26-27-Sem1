`timescale 1ns/1ps
module tb_oled;
    reg clk=0;always #5 clk=~clk;
    reg rst=1,enable=1;
    wire [12:0] index;
    // Model of the pipelined oled_ui: colour arrives 4 clocks after the index.
    reg [15:0] color_pipe[0:3];wire [15:0] color=color_pipe[3];
    always @(posedge clk)begin
        color_pipe[0]<={index[4:0],index[5:0],index[4:0]};
        color_pipe[1]<=color_pipe[0];color_pipe[2]<=color_pipe[1];color_pipe[3]<=color_pipe[2];
    end
    wire ready,frame_done,cs,sck,mosi,dc,res_n,vccen,pmoden;
    oled_rgb #(.POWER_DELAY_CYCLES(100),.LOGIC_DELAY_CYCLES(10),.RESET_DELAY_CYCLES(10),.PIXEL_LATENCY(4)) dut(
        clk,rst,enable,index,color,ready,frame_done,cs,sck,mosi,dc,res_n,vccen,pmoden);
    integer bit_count=0,bytes=0,pixels=0,frames=0;
    reg [7:0] received=0,high_byte;reg mode;
    reg saw_off=0,saw_on=0;time last_rise=0,vcc_on_time=0,off_time=0;
    always @(posedge vccen)vcc_on_time=$time;
    always @(negedge pmoden)if(!rst && $time>0)begin
        if(vccen || $time-off_time<1000)$fatal(1,"OLED off power order/delay");
    end
    always @(negedge vccen)if(!rst && $time>0)off_time=$time;
    always @(negedge cs)begin bit_count=0;received=0;mode=dc;end
    always @(posedge sck)if(!cs)begin
        if(last_rise!=0 && $time-last_rise<200)$fatal(1,"OLED SPI faster than5MHz");
        last_rise=$time;if(dc!==mode)$fatal(1,"OLED DC changed inside byte");
        received={received[6:0],mosi};bit_count=bit_count+1;
    end
    always @(posedge cs)if(!rst && bit_count!=0)begin
        if(bit_count!=8)$fatal(1,"OLED SPI byte length");
        if(!mode)begin
            if(bytes==0 && received!==8'hae)$fatal(1,"First OLED command must be AE");
            if(bytes==1 && received!==8'ha0)$fatal(1,"Missing remap command");
            if(bytes==2 && received!==8'h72)$fatal(1,"Not RGB565 remap");
            if(received==8'hae)saw_off=1;
            if(received==8'haf)begin
                if(!pmoden || !vccen || !res_n || !saw_off || $time-vcc_on_time<1000)$fatal(1,"OLED power-on sequence");
                saw_on=1;
            end
        end else begin
            if(!saw_on || !ready)$fatal(1,"OLED pixel before AF");
            if(pixels%2==0)high_byte=received;
            else if({high_byte,received}!=={index[4:0],index[5:0],index[4:0]})$fatal(1,"OLED pixel mismatch index=%0d",index);
            pixels=pixels+1;
        end
        bytes=bytes+1;
    end
    always @(posedge clk)if(frame_done)begin
        if(pixels!=12288)$fatal(1,"OLED frame length=%0d",pixels);
        frames=frames+1;pixels=0;
    end
    initial begin
        repeat(5)@(negedge clk);rst=0;
        wait(frames==1);@(negedge clk);enable=0;
        wait(!pmoden);if(ready || vccen)$fatal(1,"sleep did not power off");
        @(negedge clk);enable=1;wait(ready);
        $display("PASS tb_oled RGB565 frame, mode0/MSB-first, 4-cycle renderer latency, power-off/wake sequencing");$finish;
    end
    initial begin #100000000;$fatal(1,"OLED timeout");end
endmodule
