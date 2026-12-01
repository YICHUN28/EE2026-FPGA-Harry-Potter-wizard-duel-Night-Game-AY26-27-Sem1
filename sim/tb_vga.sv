`timescale 1ns/1ps
// vga_display test (start menu, duel, rune practice and Dark Arts Defence screens).
// - 640x480@60 sync timing and blanking are checked for the whole run (vga_monitor.vh).
// - For each display state in test_vectors/vga/states.mem (screen, menu choice, HP, MP,
//   cooldowns, shields, the animation and its tick, messages, recognition status ...) plus
//   its drawing canvas and CNN input image (images.mem, written through the cnn_we port)
//   one complete frame is captured and every row is compared with the bit-exact Python
//   model training/vga_reference.py (32-bit FNV-1a hash per row, row_hash.mem). The states
//   cover every spell animation, failed casts, shields, the knock-out, victory and the draw
//   screen, all three menu choices, the rune practice screen in all its status lines, and the
//   Dark Arts Defence screen (start banner, every spell bolt and impact, Patronum wave, fizzle,
//   two overlapping monster layers, dissolving / flashing / stunned monsters, lightning, boss
//   entrance, snake shield, curse charge and flight, Protego, victory, breach vignette, game over).
// Plusargs: ROOT=<project folder>, OUT=<report folder>; optional VGADIR=<state folder>,
// DUMP=<folder> (write each frame as frame_<n>.mem), NOCHECK (dump only).
module tb_vga;
    reg clk=0;always #5 clk=~clk;
    reg rst=1;
    reg ready=0,over=0,player=0,shield0=0,shield1=0,anim_caster=0,anim_absorb=0,msg_a=0;
    reg [1:0] winner=0,anim_kind=0;
    reg [6:0] hp0=0,hp1=0,anim_t=0,msg_v=0,msg_w=0;
    reg [3:0] mp0=0,mp1=0,anim_spell=0,msg_kind=0,msg_spell=0;
    reg [29:0] cd0=0,cd1=0;reg [9:0] avail0=0,avail1=0;reg [39:0] cost=0;reg [4:0] round=0;reg [7:0] idle_t=0;
    reg [2:0] screen=0;reg [1:0] menu_sel=0;reg [783:0] bitmap=0;reg cnn_we=0;reg [9:0] cnn_addr=0;reg cnn_bit=0;
    reg [5:0] cursor_x=0,cursor_y=0;reg [3:0] prediction=0;
    reg mouse_ready=0,cnn_busy=0,result_valid=0,empty=0;
    // Dark Arts Defence display state
    reg [319:0] d_slots=0;reg [2:0] d_hearts=0;reg [19:0] d_score=0;reg [3:0] d_kills=0,d_level=0,d_boss_hp=0,d_shf=0,d_sp=0,d_msg_sp=0;
    reg d_boss=0,d_dark=0,d_shielded=0,d_over=0,d_ready=0;reg [7:0] d_prot=0,d_cut_t=0;reg [4:0] d_hurt=0,d_msg=0;
    reg [1:0] d_kind=0,d_curse=0,d_cut=0;reg [5:0] d_sp_t=0;reg [9:0] d_px=0,d_py=0,d_cx=0,d_cy=0;reg [8:0] d_curse_t=0;
    reg [2:0] d_msg_mon=0;reg [6:0] d_msg_v=0;
    reg [37:0] duel_x=0;     // duel: marks, statuses, potions left, effectiveness, grade, similarity, trait
    reg d_frz=0;reg [4:0] d_boom=0;   // v11.1 Defence items
    reg [28:0] ui_bus=0;     // v12: settings / manual page, PvP drawing time, practice similarity, Defence result / goal / items
    wire [3:0] r,g,b;wire hs,vs;
    vga_display dut(.clk(clk),.rst(rst),.game_ready(ready),.game_over(over),.winner(winner),.player(player),
        .hp0(hp0),.hp1(hp1),.mp0(mp0),.mp1(mp1),.cd0(cd0),.cd1(cd1),.avail0(avail0),.avail1(avail1),.cost(cost),
        .shield0(shield0),.shield1(shield1),.round(round),.anim_kind(anim_kind),.anim_spell(anim_spell),
        .anim_caster(anim_caster),.anim_t(anim_t),.anim_absorb(anim_absorb),.idle_t(idle_t),
        .msg_kind(msg_kind),.msg_a(msg_a),.msg_spell(msg_spell),.msg_v(msg_v),.msg_w(msg_w),.duel_x(duel_x),.ui_bus(ui_bus),
        .screen(screen),.menu_sel(menu_sel),.bitmap(bitmap),.cnn_we(cnn_we),.cnn_addr(cnn_addr),.cnn_bit(cnn_bit),
        .cursor_x(cursor_x),.cursor_y(cursor_y),.mouse_ready(mouse_ready),.cnn_busy(cnn_busy),
        .result_valid(result_valid),.empty(empty),
        .prediction(prediction),
        .d_slots(d_slots),.d_hearts(d_hearts),.d_score_bcd(d_score),.d_kills(d_kills),.d_level(d_level),.d_boss(d_boss),
        .d_boss_hp(d_boss_hp),.d_dark(d_dark),.d_shielded(d_shielded),.d_shf(d_shf),.d_prot(d_prot),.d_hurt(d_hurt),
        .d_kind(d_kind),.d_sp(d_sp),.d_sp_t(d_sp_t),.d_px(d_px),.d_py(d_py),.d_curse(d_curse),.d_curse_t(d_curse_t),
        .d_cx(d_cx),.d_cy(d_cy),.d_msg(d_msg),.d_msg_sp(d_msg_sp),.d_msg_mon(d_msg_mon),.d_msg_v(d_msg_v),.d_over(d_over),
        .d_ready(d_ready),.d_cut(d_cut),.d_cut_t(d_cut_t),.d_frz(d_frz),.d_boom(d_boom),
        .vga_r(r),.vga_g(g),.vga_b(b),.hsync(hs),.vsync(vs));
    wire vga_hs=hs,vga_vs=vs;wire [11:0] vga_rgb={r,g,b};
    `include "vga_monitor.vh"

    localparam MAX_STATES=96;
    localparam IMG=1568;                   // per state: 784 canvas bits, then 784 CNN input bits (index y*28+x)
    localparam SB=767;                     // vga_reference.STATE_BITS
    reg [SB-1:0] states[0:MAX_STATES-1];   // packed by vga_reference.pack_state (first field in the LSBs)
    reg images[0:MAX_STATES*IMG-1];
    reg [31:0] golden[0:MAX_STATES*480-1];
    integer n_states=0,s,j,row,col,f,target;reg [31:0] h;
    string root,outdir,vdir,dump;reg check;

    integer k;
    task apply_state(input integer n);
        begin
            {ui_bus,d_boom,d_frz,duel_x,d_cut_t,d_cut,d_ready,d_over,d_msg_v,d_msg_mon,d_msg_sp,d_msg,d_cy,d_cx,d_curse_t,d_curse,d_py,d_px,
             d_sp_t,d_sp,d_kind,d_hurt,d_prot,d_shf,d_shielded,d_dark,d_boss_hp,d_boss,d_level,d_kills,d_score,d_hearts,
             d_slots,
             prediction,empty,result_valid,cnn_busy,mouse_ready,cursor_y,cursor_x,
             menu_sel,screen,
             msg_w,msg_v,msg_spell,msg_a,msg_kind,idle_t,anim_absorb,anim_t,anim_caster,anim_spell,anim_kind,
             round,shield1,shield0,cost,avail1,avail0,cd1,cd0,mp1,mp0,hp1,hp0,player,winner,over,ready}=states[n];
            for(k=0;k<784;k=k+1)bitmap[k]=images[n*IMG+k];
            for(k=0;k<784;k=k+1)begin                    // CNN input copy, one pixel per clock like cnn_core
                @(negedge clk);cnn_we=1;cnn_addr=k;cnn_bit=images[n*IMG+784+k];
            end
            @(negedge clk);cnn_we=0;
        end
    endtask
    task write_ppm(input string path);
        begin
            f=$fopen(path,"w");$fdisplay(f,"P3\n640 480\n15");
            for(j=0;j<640*480;j=j+1)$fdisplay(f,"%0d %0d %0d",vga_frame[j][11:8],vga_frame[j][7:4],vga_frame[j][3:0]);
            $fclose(f);
        end
    endtask
    task check_state(input integer n);
        begin
            if(dump.len()>0)begin
                f=$fopen($sformatf("%s/frame_%0d.mem",dump,n),"w");
                for(j=0;j<640*480;j=j+1)$fdisplay(f,"%03h",vga_frame[j]);
                $fclose(f);
            end
            if(check)begin
                for(row=0;row<480;row=row+1)begin
                    h=32'h811c9dc5;
                    for(col=0;col<640;col=col+1)h=(h^{20'd0,vga_frame[row*640+col]})*32'd16777619;
                    if(h!==golden[n*480+row])begin
                        write_ppm($sformatf("%s/vga_fail_state%0d.ppm",outdir,n));
                        $fatal(1,"VGA state %0d row %0d differs from the reference model (hash %h, expected %h); frame written to %s/vga_fail_state%0d.ppm",
                               n,row,h,golden[n*480+row],outdir,n);
                    end
                end
            end
            $display("PASS VGA state %0d",n);
        end
    endtask

    initial begin
        if(!$value$plusargs("ROOT=%s",root))root="..";
        if(!$value$plusargs("OUT=%s",outdir))outdir="../reports";
        if(!$value$plusargs("VGADIR=%s",vdir))vdir={root,"/test_vectors/vga"};
        if(!$value$plusargs("DUMP=%s",dump))dump="";
        check=!$test$plusargs("NOCHECK");
        for(j=0;j<MAX_STATES;j=j+1)states[j]={SB{1'bx}};
        $readmemh({vdir,"/states.mem"},states);
        $readmemh({vdir,"/images.mem"},images);
        if(check)$readmemh({vdir,"/row_hash.mem"},golden);
        while(n_states<MAX_STATES && states[n_states][0]!==1'bx)n_states=n_states+1;
        if(n_states==0)$fatal(1,"no VGA states found in %s",vdir);
        repeat(10)@(negedge clk);rst=0;
        target=vga_frames+1;wait(vga_frames>=target);       // monitor locked, start of a frame
        for(s=0;s<=n_states;s=s+1)begin
            if(s>0)check_state(s-1);                          // vga_frame holds the frame of state s-1
            if(s<n_states)begin
                apply_state(s);                               // in the vertical back porch, before the line-500 sample
                target=vga_frames+1;wait(vga_frames>=target);
            end
        end
        $display("PASS tb_vga 640x480@60 timing, blanking and %0d screens (menu, duel, rune practice, dark arts defence) match the reference model",n_states);
        $finish;
    end
    initial begin #2000000000;$fatal(1,"VGA timeout");end
endmodule
