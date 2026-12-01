// VGA monitor model for 640x480@60 with a 25 MHz pixel rate (4 clocks of the
// 100 MHz clk per pixel). Include it inside a testbench that defines
//   clk, vga_hs, vga_vs, vga_rgb[11:0] = {red,green,blue}.
// Like a real monitor it locks to the sync pulses:
//   - hsync: period 800 px, low 96 px; active video starts 48 px after hsync rises
//   - vsync: period 525 lines, low 2 lines; active video starts 33 lines after vsync rises
//   - RGB must be 0 outside the 640x480 active area
// Every active pixel is stored in vga_frame[y*640+x]; vga_frames counts vsync
// rising edges, so after two increments vga_frame holds one complete frame.
localparam VM_CLK_PER_PX=4;
localparam VM_H_PERIOD=800*VM_CLK_PER_PX,VM_H_HIGH=704*VM_CLK_PER_PX;
localparam VM_V_PERIOD=525*VM_H_PERIOD,VM_V_HIGH=523*VM_H_PERIOD;
reg [11:0] vga_frame[0:640*480-1];
integer vga_frames=0;
integer vm_hc=0,vm_vc=0,vm_line=0,vm_active=0,vm_x,vm_y;
reg vm_h_locked=0,vm_v_locked=0,vm_hs_prev=1'b1,vm_vs_prev=1'b1;
always @(negedge clk)begin
    vm_hc=vm_hc+1;vm_vc=vm_vc+1;
    if(vga_hs===1'b1 && vm_hs_prev===1'b0)begin
        if(vm_h_locked && vm_hc!=VM_H_PERIOD)$fatal(1,"VGA hsync period %0d clk, expected %0d",vm_hc,VM_H_PERIOD);
        vm_hc=0;vm_h_locked=1;vm_line=vm_line+1;
    end
    if(vga_hs===1'b0 && vm_hs_prev===1'b1 && vm_h_locked && vm_hc!=VM_H_HIGH)
        $fatal(1,"VGA hsync high time %0d clk, expected %0d (hsync low must be 96 px)",vm_hc,VM_H_HIGH);
    if(vga_vs===1'b1 && vm_vs_prev===1'b0)begin
        if(vm_v_locked && vm_vc!=VM_V_PERIOD)$fatal(1,"VGA vsync period %0d clk, expected %0d",vm_vc,VM_V_PERIOD);
        if(vm_v_locked && vm_line!=525)$fatal(1,"VGA frame has %0d lines, expected 525",vm_line);
        if(vm_v_locked && vm_active!=640*480)$fatal(1,"VGA frame has %0d active pixels, expected 307200",vm_active);
        vm_vc=0;vm_line=0;vm_active=0;vm_v_locked=1;vga_frames=vga_frames+1;
    end
    if(vga_vs===1'b0 && vm_vs_prev===1'b1 && vm_v_locked && vm_vc!=VM_V_HIGH)
        $fatal(1,"VGA vsync high time %0d clk, expected %0d (vsync low must be 2 lines)",vm_vc,VM_V_HIGH);
    vm_hs_prev=vga_hs;vm_vs_prev=vga_vs;
    if(vm_h_locked && vm_v_locked && vm_hc%VM_CLK_PER_PX==VM_CLK_PER_PX/2)begin
        vm_x=vm_hc/VM_CLK_PER_PX-48;vm_y=vm_line-33;
        if(vm_x>=0 && vm_x<640 && vm_y>=0 && vm_y<480)begin
            vga_frame[vm_y*640+vm_x]=vga_rgb;vm_active=vm_active+1;
        end else if(vga_rgb!==12'h000)
            $fatal(1,"VGA colour %h during blanking (x=%0d y=%0d)",vga_rgb,vm_x,vm_y);
    end
end
