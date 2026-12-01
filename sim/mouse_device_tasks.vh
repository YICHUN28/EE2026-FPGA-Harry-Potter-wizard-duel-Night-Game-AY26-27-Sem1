// Simulated mouse: device clock, checks the host FF / EA / F4 commands and odd parity.
task send_device_byte(input [7:0] value,input integer bad_parity);
    reg [10:0] frame;integer j;
    begin
        frame={1'b1,((~^value)^bad_parity[0]),value,1'b0};
        for(j=0;j<11;j=j+1)begin
            dev_data_low=!frame[j];#10000;dev_clk_low=1;#20000;dev_clk_low=0;#10000;
        end
        dev_data_low=0;#40000;
    end
endtask
task receive_command(input [7:0] expected);
    reg [7:0] value;reg parity,stop_bit;integer j;time setup_begin;
    begin
        wait(PS2Clk===1'b0);wait(PS2Data===1'b0);setup_begin=$time;wait(PS2Clk===1'b1);
        if($time-setup_begin<10000)$fatal(1,"PS2 request data setup shorter than10us");
        #10000; // half a period high before the device starts clocking
        for(j=0;j<10;j=j+1)begin
            dev_clk_low=1;#20000;dev_clk_low=0;#10000;
            if(j<8)value[j]=PS2Data;else if(j==8)parity=PS2Data;else stop_bit=PS2Data;
            #10000;
        end
        if(value!==expected || ((^value)^parity)!==1'b1 || stop_bit!==1'b1)
            $fatal(1,"PS2 host command mismatch got=%h expected=%h parity=%b stop=%b",value,expected,parity,stop_bit);
        dev_data_low=1;#10000;dev_clk_low=1;#20000;dev_clk_low=0;#10000;dev_data_low=0;#40000;
    end
endtask
task initialize_mouse;
    begin
        receive_command(8'hff);send_device_byte(8'hfa,0);send_device_byte(8'haa,0);send_device_byte(8'h00,0);
        receive_command(8'hea);send_device_byte(8'hfa,0);
        receive_command(8'hf4);send_device_byte(8'hfa,0);
    end
endtask
task mouse_packet(input [7:0] status,input [7:0] x,input [7:0] y);
    begin send_device_byte(status,0);send_device_byte(x,0);send_device_byte(y,0);end
endtask
