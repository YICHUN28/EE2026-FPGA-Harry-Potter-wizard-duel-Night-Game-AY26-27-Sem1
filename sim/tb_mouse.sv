`timescale 1ns/1ps
module tb_mouse;
    reg clk=0;always #5 clk=~clk;
    reg rst=1;tri1 PS2Clk,PS2Data;reg dev_clk_low=0,dev_data_low=0;
    assign PS2Clk=dev_clk_low?1'b0:1'bz;assign PS2Data=dev_data_low?1'b0:1'bz;
    wire ready,packet_valid,left_button,right_button,middle_button,error_sticky;
    wire signed [8:0] dx,dy;
    mouse_controller #(.STARTUP_CYCLES(100)) dut(clk,rst,PS2Clk,PS2Data,ready,packet_valid,
        dx,dy,left_button,right_button,middle_button,error_sticky);
    `include "mouse_device_tasks.vh"
    initial begin
        repeat(5)@(negedge clk);rst=0;
        initialize_mouse();if(!ready)$fatal(1,"mouse initialization");
        mouse_packet(8'h39,8'hfb,8'hf9);
        if(dx!==-9'sd5 || dy!==-9'sd7 || !left_button)$fatal(1,"signed mouse delta");
        mouse_packet(8'hce,8'hff,8'hff);
        if(dx!==0 || dy!==0 || !right_button || !middle_button)$fatal(1,"overflow/buttons");
        send_device_byte(8'h08,1);
        mouse_packet(8'h08,8'h04,8'h06);
        if(!error_sticky || dx!==9'sd4 || dy!==9'sd6)$fatal(1,"parity recovery");
        // no device clock: the host must time out, release both lines and stay not ready
        @(negedge clk);rst=1;repeat(5)@(negedge clk);rst=0;
        wait(dut.link.tx_error);repeat(3)@(negedge clk);
        if(ready || !error_sticky || PS2Clk!==1'b1 || PS2Data!==1'b1)$fatal(1,"no-device timeout/release");
        $display("PASS tb_mouse initialization,10us request setup,signed deltas,buttons,parity,overflow,no-device timeout");$finish;
    end
    initial begin #30000000;$fatal(1,"mouse unit timeout");end
endmodule
