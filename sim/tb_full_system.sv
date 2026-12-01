`timescale 1ns/1ps
// Whole-board test (SIM_FAST): PS/2 mouse, start menu, duel, recognition, OLED and VGA.
// Power-up opens the start menu (VGA frame checked against the model); the mouse and btnU
// move the selection; a left click starts the Wizard Duel without painting. In the duel:
// mouse-drawn 7 (Beam) and 9 (Mana), an empty canvas, OLED canvas, VGA
// battle frame. Then btnR returns to the menu (duel reset, VGA frame checked), btnU + BTNC
// open Rune Practice, a mouse-drawn 7 is recognised there and the practice VGA frame is checked. Finally
// btnR + 2x btnU + BTNC open Dark Arts Defence: the start cutscene handshake, the input lock,
// a mouse-drawn 7 (Expelliarmus, no target yet), the auto-cleared canvas, lives on the LEDs and
// the score on the 7-segment display. (SIM_FAST makes a game tick 64 clocks, so the defence
// game clock is held while the mouse draws.) +DEFENCE_ONLY skips from the first menu frame
// straight to the Dark Arts Defence part.
// v12: the 7 and 9 are PERFECT (similarity 100: x1.5), P2 drinks a healing potion with SW0 (its LED0 goes
// out), the PvP drawing time starts with the first stroke and stops while SW7 settings are open (the duel
// is paused), Rune Practice recognises a drawn 7 (v12.1: no self test any more), Dark Arts Defence
// goes through the level select (Level 2), SW0 there is Time Freeze, and SW7 + Exit Game return to the menu.
module tb_full_system;
    reg clk=0;always #5 clk=~clk;
    reg btnC=0,btnU=0,btnL=0,btnD=0,btnR=0;reg [15:0] sw=0;
    tri1 PS2Clk,PS2Data;reg dev_clk_low=0,dev_data_low=0;
    assign PS2Clk=dev_clk_low?1'b0:1'bz;assign PS2Data=dev_data_low?1'b0:1'bz;
    wire [7:0] JB;wire [15:0] led;wire [6:0] seg;wire [3:0] an;wire dp;
    wire [3:0] vgaRed,vgaGreen,vgaBlue;wire Hsync,Vsync;
    basys3_cnn_top #(.SIM_FAST(1)) dut(clk,btnC,btnU,btnL,btnD,btnR,sw,PS2Clk,PS2Data,JB,led,seg,an,dp,
        vgaRed,vgaGreen,vgaBlue,Hsync,Vsync);
    // VGA monitor runs for the whole test: sync timing and blanking are checked continuously.
    wire vga_hs=Hsync,vga_vs=Vsync;wire [11:0] vga_rgb={vgaRed,vgaGreen,vgaBlue};
    `include "vga_monitor.vh"
    integer vx,vy,target_vga,oled_lit=0;reg [15:0] oled_expected;reg [31:0] vga_hash,vga_golden[0:1439];
    string root,outdir;
    integer i,f,captured_bytes=0,frame_count=0,byte_bits=0;reg [7:0] spi_byte=0,high_byte;
    `include "mouse_device_tasks.vh"
    task press_c;begin @(negedge clk);btnC=1;repeat(20)@(negedge clk);btnC=0;repeat(20)@(negedge clk);end endtask
    task press_u;begin @(negedge clk);btnU=1;repeat(20)@(negedge clk);btnU=0;repeat(20)@(negedge clk);end endtask
    task press_r;begin @(negedge clk);btnR=1;repeat(20)@(negedge clk);btnR=0;repeat(20)@(negedge clk);end endtask
    // The next complete VGA frame must match the bit-exact model (training/vga_reference.py), row by
    // row via 32-bit FNV-1a hashes: golden screen `base` of full_system_row_hash.mem. The animation
    // clock idle_t (breathing, boats, water, glow) is held at 0 while the frame is captured.
    task check_vga(input integer base,input integer variants,input string name);
        integer k;reg [3:0] match;
        begin
            force dut.game_idle=8'd0;
            target_vga=vga_frames+2;wait(vga_frames>=target_vga);
            release dut.game_idle;
            f=$fopen({outdir,"/vga_",name,".ppm"},"w");$fdisplay(f,"P3\n640 480\n15");
            for(i=0;i<640*480;i=i+1)$fdisplay(f,"%0d %0d %0d",vga_frame[i][11:8],vga_frame[i][7:4],vga_frame[i][3:0]);$fclose(f);
            match=0;for(k=0;k<variants;k=k+1)match[k]=1'b1;
            for(vy=0;vy<480;vy=vy+1)begin
                vga_hash=32'h811c9dc5;
                for(vx=0;vx<640;vx=vx+1)vga_hash=(vga_hash^{20'd0,vga_frame[vy*640+vx]})*32'd16777619;
                for(k=0;k<variants;k=k+1)if(vga_hash!==vga_golden[(base+k)*480+vy])match[k]=1'b0;
            end
            if(match==0)$fatal(1,"VGA %s screen differs from the reference model (see %s/vga_%s.ppm)",name,outdir,name);
            $display("PASS VGA %s screen matches the reference model",name);
        end
    endtask
    task await_game;   // Duel Night: wait until the spell animation is over and the next player may draw
        integer timeout;
        begin
            timeout=0;
            while(!dut.game_ready)begin @(negedge clk);timeout=timeout+1;if(timeout>2000000)$fatal(1,"game never became ready");end
        end
    endtask
    task await_result;
        integer timeout;
        begin
            timeout=0;
            while(!dut.result_valid)begin @(negedge clk);timeout=timeout+1;if(timeout>140000)$fatal(1,"top inference timeout");end
        end
    endtask
    // One mouse packet that moves the cursor to canvas pixel (cx,cy); pen = left button.
    task move_to(input integer cx,input integer cy,input pen);
        integer dx,dy;reg [8:0] dx9,dy9;
        begin
            dx=cx*8+4-$signed({1'b0,dut.canvas.pos_x});
            dy=$signed({1'b0,dut.canvas.pos_y})-(cy*8+4);   // PS/2 Y counts upwards
            if(dx<-256 || dx>255 || dy<-256 || dy>255)$fatal(1,"move_to step too large");
            dx9=dx;dy9=dy;
            mouse_packet({2'b00,dy9[8],dx9[8],1'b1,2'b00,pen},dx9[7:0],dy9[7:0]);
        end
    endtask
    reg [15:0] frame[0:6143];
    always @(negedge JB[0])begin byte_bits=0;spi_byte=0;end
    always @(posedge JB[3])if(!JB[0])begin spi_byte={spi_byte[6:0],JB[1]};byte_bits=byte_bits+1;end
    always @(posedge JB[0])if(!dut.por && byte_bits!=0 && JB[4])begin
        if(byte_bits!=8)$fatal(1,"top OLED byte length");
        if(captured_bytes%2==0)high_byte=spi_byte;
        else frame[captured_bytes/2]={high_byte,spi_byte};
        captured_bytes=captured_bytes+1;
    end
    always @(posedge clk)if(dut.oled_frame_done)begin
        if(captured_bytes!=12288)$fatal(1,"top OLED frame size");
        captured_bytes=0;frame_count=frame_count+1;
    end
    integer target_frame;
    initial begin
        if(!$value$plusargs("OUT=%s",outdir))outdir="../reports";
        if(!$value$plusargs("ROOT=%s",root))root="..";
        $readmemh({root,"/test_vectors/vga/full_system_row_hash.mem"},vga_golden);
        initialize_mouse();wait(dut.mouse_ready);
        // ---------------- start menu ----------------
        if(dut.screen!==2'd0 || dut.menu_sel!==1'b0 || dut.game_ready!==1'b0)$fatal(1,"power-up must open the start menu");
        check_vga(1,1,"menu");
        if($test$plusargs("DEFENCE_ONLY"))begin sw=0;press_r();initialize_mouse();wait(dut.mouse_ready);repeat(20)@(negedge clk);end
        else begin
        mouse_packet(8'h28,8'h00,8'he0);                   // 32 counts down: cursor y 27 -> 35, lower half
        if(dut.menu_sel!==1'b1)$fatal(1,"menu: moving the mouse down must select Rune Practice");
        mouse_packet(8'h08,8'h00,8'h20);                   // back up: Wizard Duel
        if(dut.menu_sel!==1'b0 || dut.cursor_y!==6'd27)$fatal(1,"menu: moving the mouse up must select Wizard Duel");
        press_u();if(dut.menu_sel!==2'd1)$fatal(1,"menu: btnU must step to Rune Practice");
        press_u();if(dut.menu_sel!==2'd2)$fatal(1,"menu: btnU must step to Dark Arts Defence");
        press_u();if(dut.menu_sel!==2'd0)$fatal(1,"menu: btnU must wrap back to Wizard Duel");
        mouse_packet(8'h09,8'h10,8'h00);                   // left button down (and a move): no paint, no start
        if(dut.screen!==2'd0 || dut.bitmap!==784'd0 || dut.app_busy)$fatal(1,"menu: a press must neither paint nor start");
        mouse_packet(8'h18,8'hf0,8'h00);                   // release (and move back): start the Wizard Duel
        repeat(20)@(negedge clk);
        if(dut.screen!==2'd1 || dut.bitmap!==784'd0 || !dut.game_ready || dut.game_player!==1'b0 || dut.game_mp0!==4'd7)
            $fatal(1,"menu: the click must start the duel with a clean canvas, P1 to draw with 7 MP");
        $display("PASS start menu: mouse up/down and btnU choose (3 options), a left click starts the Wizard Duel");
        // ---------------- duel ----------------
        // SIM_FAST: a 2 s drawing time is only 7680 clocks, shorter than a few PS/2 packets. Hold the
        // drawing clock while the mouse draws; it is released for the time-limit test below.
        force dut.ui.tick=1'b0;
        mouse_packet(8'h18,8'hf8,8'h00); // -8 counts: x 27 -> 25
        if(dut.cursor_x!==6'd25)$fatal(1,"negative mouse X decode");
        mouse_packet(8'hc8,8'h7f,8'h7f); // overflow: position unchanged
        if(dut.cursor_x!==6'd25 || dut.cursor_y!==6'd27)$fatal(1,"overflow handling");
        send_device_byte(8'h08,1); // bad parity, the next packet must resync
        mouse_packet(8'h08,8'h08,8'h00);
        if(!dut.mouse_error || dut.cursor_x!==6'd27)$fatal(1,"parity recovery");
        mouse_packet(8'h09,8'h00,8'h00);
        mouse_packet(8'h09,8'h28,8'h00);
        mouse_packet(8'h29,8'h00,8'hc0);
        mouse_packet(8'h08,8'h00,8'h00);
        if(!dut.bitmap[13*28+13] || !dut.bitmap[13*28+18] || !dut.bitmap[21*28+18])$fatal(1,"draw interpolation failed");
        f=$fopen({outdir,"/system_canvas.mem"},"w");for(i=0;i<784;i=i+1)$fdisplay(f,"%h",dut.bitmap[i]);$fclose(f);
        press_c();await_result();
        f=$fopen({outdir,"/system_normalized.mem"},"w");for(i=0;i<784;i=i+1)$fdisplay(f,"%h",dut.core.image_mem[i]);$fclose(f);
        f=$fopen({outdir,"/system_result.json"},"w");
        $fdisplay(f,"{\"prediction\":%0d,\"logits_q8\":[%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d]}",dut.prediction,
            dut.core.logits[0],dut.core.logits[1],dut.core.logits[2],dut.core.logits[3],dut.core.logits[4],
            dut.core.logits[5],dut.core.logits[6],dut.core.logits[7],dut.core.logits[8],dut.core.logits[9]);$fclose(f);
        // The stroke above is a 7 (top bar, then down). The old weights read it as 3.
        if(dut.prediction!==4'd7)$fatal(1,"mouse-drawn 7 recognised as %0d",dut.prediction);
        // v11.1 rune similarity from the logit margin (1062 -> 100 %, training/similarity_calib.py)
        if(dut.rec_sim!==7'd100)$fatal(1,"similarity of the drawn 7 is %0d, expected 100",dut.rec_sim);
        $display("PASS mouse-drawn 7 recognised as 7, similarity 100");
        // Duel Night: the 7 is Beam for P1 (4 MP, cooldown 1, 20 damage); P1 started with 4+3 MP.
        // While the animation plays, recognition is locked.
        repeat(20)@(negedge clk);
        if(dut.game_ready || dut.game_anim!==2'd1)$fatal(1,"duel: Beam animation did not start");
        press_c();repeat(200)@(negedge clk);
        if(dut.app_busy)$fatal(1,"duel: recognition must be locked during the animation");
        await_game();
        if(dut.game_player!==1'b1 || dut.game_hp1!==7'd70 || dut.game_mp0!==4'd3 || dut.game_mp1!==4'd7 ||
           dut.game_msg_kind!==4'd2 || dut.game_msg_v!==7'd30 || dut.game_cd0[21+:3]!==3'd1 || dut.game_msg_grade!==2'd3)
            $fatal(1,"duel: PERFECT Beam for P1 not applied");
        if(dut.bitmap!==784'd0 || !dut.result_valid)$fatal(1,"duel: canvas must be cleared for P2, result kept");
        $display("PASS duel: 7 = Beam, PERFECT (x1.5): P2 takes 30 damage (HP 70), input locked while it plays, canvas cleared, P2's turn");
        // right click clears; an empty canvas is rejected
        mouse_packet(8'h0a,0,0);mouse_packet(8'h08,0,0);
        if(dut.bitmap!==784'd0)$fatal(1,"right-click clear");
        press_c();repeat(4000)@(negedge clk);
        if(!dut.empty_image || dut.result_valid || dut.app_busy)$fatal(1,"empty canvas handling");
        await_game();
        if(dut.game_player!==1'b0 || dut.game_msg_kind!==4'd9 || dut.game_mp0!==4'd6 || dut.game_round!==5'd2)
            $fatal(1,"duel: blank canvas must be a FAIL that passes P2's turn");
        $display("PASS duel: empty canvas = FAIL, P2's turn passes, round 2");
        // Mouse-drawn 9 in one stroke: loop counter-clockwise from its right side, then the stem.
        // The old weights read it as 3.
        move_to(18,9,0);
        move_to(18,9,1);move_to(17,6,1);move_to(14,5,1);move_to(10,6,1);move_to(8,9,1);move_to(9,12,1);
        move_to(12,14,1);move_to(16,13,1);move_to(18,10,1);move_to(18,16,1);move_to(17,23,1);
        move_to(17,23,0);
        f=$fopen({outdir,"/system_canvas_9.mem"},"w");for(i=0;i<784;i=i+1)$fdisplay(f,"%h",dut.bitmap[i]);$fclose(f);
        press_c();await_result();
        if(dut.prediction!==4'd9)$fatal(1,"mouse-drawn 9 recognised as %0d",dut.prediction);
        $display("PASS mouse-drawn 9 recognised as 9");
        repeat(20)@(negedge clk);
        await_game();
        if(dut.game_player!==1'b1 || dut.game_mp0!==4'd10 || dut.game_mp1!==4'd10 || dut.game_cd0[27+:3]!==3'd2 ||
           dut.game_cd0[21+:3]!==3'd0 || dut.game_msg_kind!==4'd5 || dut.game_msg_v!==7'd4 || dut.game_protocol_error)
            $fatal(1,"duel: Mana for P1 not applied");
        $display("PASS duel: 9 = Mana, P1 gathers 4 MP (10), Beam ready again, P2 at 10 MP");
        // v12 potion: P2 flips SW0 (healing potion 1) in its turn: +30 HP (70 -> 100), LED0 (above SW0) goes out
        if(dut.led[15:12]!==4'b1111 || dut.led[3:0]!==4'b1111)$fatal(1,"potion LEDs must all be lit before any potion");
        sw[0]=1;repeat(40)@(negedge clk);await_game();
        if(dut.game_hp1!==7'd100 || dut.game_msg_kind!==4'd14 || dut.game_msg_v!==7'd30 || dut.game_player!==1'b1 ||
           dut.led[0]!==1'b0 || dut.led[15:12]!==4'b1111 || dut.led[1]!==1'b1 || dut.game_protocol_error)
            $fatal(1,"duel: P2 healing potion (SW0) not applied");
        $display("PASS duel: SW0 = P2 healing potion 1, +30 HP (100), LED0 off, still P2's turn");
        // VGA battle screen after the moves above
        check_vga(0,1,"battle");
        // v12 drawing time: the first stroke starts P2's 2 s; SW7 opens the settings: duel and clock paused
        if(dut.draw_on || dut.draw_t!==7'd120)$fatal(1,"duel: the drawing time must wait for the first stroke");
        mouse_packet(8'h09,8'h00,8'h00);mouse_packet(8'h09,8'h04,8'h00);
        if(!dut.draw_on || dut.draw_t>7'd120)$fatal(1,"duel: the first stroke must start the drawing time");
        release dut.ui.tick;
        sw[7]=1;repeat(40)@(negedge clk);i=dut.draw_t;
        if(!dut.settings_on || dut.game_input || !dut.set_ingame)$fatal(1,"SW7 must open the settings in the duel");
        repeat(30000)@(negedge clk);
        if(dut.draw_t!==i[6:0] || dut.game.tick)$fatal(1,"settings: the drawing time and the duel must be paused");
        mouse_packet(8'h08,8'h00,8'h00);sw[7]=0;repeat(40)@(negedge clk);
        if(dut.settings_on || !dut.game_input)$fatal(1,"SW7 off must close the settings");
        // the clock goes on; at 0 the canvas locks and the stroke is cast by itself (2 s = 120 ticks of 64 clocks)
        i=0;while(!dut.time_up)begin @(negedge clk);i=i+1;if(i>20000)$fatal(1,"duel: the drawing time never ran out");end
        repeat(20)@(negedge clk);
        if(!dut.app_busy && !dut.result_valid && !dut.empty_image)$fatal(1,"duel: the time-out must submit the drawing");
        await_game();
        if(dut.game_player!==1'b0)$fatal(1,"duel: P2's timed-out rune must end P2's turn");
        $display("PASS duel: the first stroke starts the 2 s drawing time, SW7 settings pause it and the duel, at 0 the rune is cast");
        mouse_packet(8'h0a,0,0);mouse_packet(8'h08,0,0);
        if(dut.bitmap!==784'd0)$fatal(1,"right-click clear after the 9");
        // ---------------- btnR: back to the start menu ----------------
        sw=0;press_r();
        initialize_mouse();wait(dut.mouse_ready);         // the mouse is re-initialised by the reset
        repeat(20)@(negedge clk);
        if(dut.screen!==2'd0 || dut.menu_sel!==1'b0 || dut.game_hp1!==7'd100 || dut.game_mp0!==4'd4 || dut.game_ready ||
           dut.bitmap!==784'd0)
            $fatal(1,"btnR must return to the start menu with a fresh duel");
        check_vga(1,1,"menu_again");
        // ---------------- rune practice ----------------
        press_u();press_c();repeat(20)@(negedge clk);
        if(dut.screen!==2'd2)$fatal(1,"btnU + BTNC must open Rune Practice");
        // a mouse-drawn 7 (the same stroke as in the duel): digit, similarity 100, PERFECT; no switch is needed
        mouse_packet(8'h09,8'h00,8'h00);
        mouse_packet(8'h09,8'h28,8'h00);
        mouse_packet(8'h29,8'h00,8'hc0);
        mouse_packet(8'h08,8'h00,8'h00);
        press_c();await_result();
        if(dut.prediction!==4'd7 || dut.rec_sim!==7'd100 || dut.cursor_x!==6'd37 || dut.cursor_y!==6'd43)
            $fatal(1,"rune practice: drawn 7 read as %0d (similarity %0d)",dut.prediction,dut.rec_sim);
        if(dut.led!==16'h0000)$fatal(1,"practice LEDs: all off (LED7 only with the settings open)");
        if(!dut.oled_ready)$fatal(1,"OLED never became ready");
        target_frame=frame_count+2;wait(frame_count>=target_frame);@(negedge clk);
        f=$fopen({outdir,"/oled_frame_rgb565.mem"},"w");for(i=0;i<6144;i=i+1)$fdisplay(f,"%04h",frame[i]);$fclose(f);
        // OLED: every canvas cell (2x2 px at 4,4) must show dut.bitmap (white ink), except under the cursor cross
        for(vy=0;vy<28;vy=vy+1)for(vx=0;vx<28;vx=vx+1)begin
            oled_expected=dut.bitmap[vy*28+vx]?16'hffff:16'h0000;
            if(!((2*vx>=dut.cursor_x-2) && (2*vx<=dut.cursor_x+2) && (2*vy>=dut.cursor_y-2) && (2*vy<=dut.cursor_y+2)) &&
               (frame[(4+2*vy)*96+4+2*vx]!==oled_expected || frame[(5+2*vy)*96+5+2*vx]!==oled_expected))
                $fatal(1,"OLED canvas cell x=%0d y=%0d does not match the bitmap",vx,vy);
            if(dut.bitmap[vy*28+vx])oled_lit=oled_lit+1;
        end
        $display("PASS OLED canvas shows the drawing (%0d ink cells)",oled_lit);
        repeat(200)@(negedge clk);
        if(dut.game_ready || dut.game_anim!==2'd0 || dut.game_hp1!==7'd100)$fatal(1,"rune practice must not touch the duel");
        $display("PASS rune practice: drawn 7, similarity 100 (PERFECT), the duel stays idle");
        check_vga(2,1,"practice");
        // ---------------- Dark Arts Defence ----------------
        sw=0;press_r();
        initialize_mouse();wait(dut.mouse_ready);
        repeat(20)@(negedge clk);
        end   // DEFENCE_ONLY skips everything between the first menu frame and here
        press_u();press_u();if(dut.menu_sel!==2'd2)$fatal(1,"menu: two btnU presses must select Dark Arts Defence");
        press_c();repeat(20)@(negedge clk);
        if(dut.screen!==3'd4 || dut.lvl_sel!==2'd0)$fatal(1,"defence: BTNC must open the level select first");
        press_u();press_u();press_u();if(dut.lvl_sel!==2'd0)$fatal(1,"level select: btnU must wrap round the three levels");
        press_u();if(dut.lvl_sel!==2'd1)$fatal(1,"level select: btnU must select Level 2");
        press_c();repeat(20)@(negedge clk);
        if(dut.stage!==2'd2 || dut.defence.stg!==2'd2 || dut.defence.goal!==4'd12 || dut.defence.level!==4'd4)
            $fatal(1,"defence: Level 2 chosen but the game started level %0d (goal %0d)",dut.defence.stg,dut.defence.goal);
        if(dut.screen!==2'd3 || dut.def_ready || !dut.def_cut_req)
            $fatal(1,"defence: BTNC must open Dark Arts Defence with the start cutscene requested and input locked (screen %0d ready %b req %b)",
                   dut.screen,dut.def_ready,dut.def_cut_req);
        i=0;while(dut.def_cut!==2'd1)begin @(negedge clk);i=i+1;if(i>1000)$fatal(1,"defence: def_anim did not start the cutscene on the next tick");end
        press_c();repeat(200)@(negedge clk);
        if(dut.app_busy)$fatal(1,"defence: recognition must be locked during the start cutscene");
        i=0;while(!dut.def_ready)begin @(negedge clk);i=i+1;if(i>400000)$fatal(1,"defence: start cutscene never completed");end
        // SIM_FAST makes a 60 Hz tick 64 clocks, so the monsters would reach the castle long before the
        // mouse has drawn a rune: hold the game clock while drawing and recognising (casts need no tick).
        force dut.defence.tick=1'b0;
        if(dut.def_cut!==2'd0 || dut.def_cut_req || dut.defence.phase!==3'd1 || dut.d_hearts!==3'd5)
            $fatal(1,"defence: after the cutscene handshake the monsters must start falling (5 lives)");
        if(dut.led[15:11]!==5'b11111)$fatal(1,"defence: LED15..11 must show the 5 lives");
        // the same one-stroke 7 as in the duel: Expelliarmus, but there is no dark wizard yet -> no target
        move_to(13,13,0);move_to(13,13,1);move_to(19,13,1);move_to(19,22,1);move_to(19,22,0);
        press_c();await_result();
        if(dut.prediction!==4'd7)$fatal(1,"defence: mouse-drawn 7 recognised as %0d",dut.prediction);
        repeat(400)@(negedge clk);
        if(dut.bitmap!==784'd0)$fatal(1,"defence: the canvas must be cleared after a cast");
        if(dut.d_msg!==5'd3 || dut.d_msg_sp!==4'd7 || dut.d_kind!==2'd2)
            $fatal(1,"defence: Expelliarmus without the dark wizard must fizzle with 'No target' (msg %0d)",dut.d_msg);
        if(dut.display_digits!==16'h0000)$fatal(1,"defence: the 7-segment display must show the score 0000");
        // v12: SW0 in Dark Arts Defence is Time Freeze (once per game), LED0 above it goes out
        if(dut.def_items!==2'b11 || dut.led[1:0]!==2'b11)$fatal(1,"defence: both items unused at the start");
        sw[0]=1;repeat(400)@(negedge clk);
        if(dut.def_items!==2'b01 || dut.led[0]!==1'b0 || dut.defence.frz_t==9'd0 || dut.game_items!==8'hFF)
            $fatal(1,"defence: SW0 must be Time Freeze (not a duel potion)");
        release dut.defence.tick;
        // v12: SW7 settings pause the defence; Exit Game returns to the start menu
        sw[7]=1;repeat(40)@(negedge clk);
        if(!dut.settings_on || !dut.set_ingame)$fatal(1,"SW7 must open the settings in Dark Arts Defence");
        repeat(2000)begin @(negedge clk);if(dut.defence.tick)$fatal(1,"settings: the defence must be paused");end
        press_u();if(!dut.set_sel)$fatal(1,"settings: btnU must select Exit Game");
        press_c();repeat(20)@(negedge clk);
        if(dut.screen!==3'd0 || dut.set_ingame)$fatal(1,"Exit Game must return to the start menu");
        sw=0;repeat(40)@(negedge clk);
        $display("PASS v12: level select (Level 2 starts level 2), SW0 = Time Freeze in the defence, SW7 settings pause it, Exit Game -> start menu");
        $display("PASS dark arts defence: menu option 3, start cutscene request/done handshake, input lock, drawn 7 = Expelliarmus fizzles without a target, canvas cleared, lives on LEDs, score on 7-seg");
        $display("PASS tb_full_system mouse init/sign/overflow/parity, start menu, drawing, normalize/CNN, drawn 7 and 9 (PERFECT), duel turns, empty = FAIL, SW0 potion, drawing time + SW7 pause, practice recognition, OLED frames, VGA menu/battle/practice screens, btnR back to the menu, level select, dark arts defence, Time Freeze, Exit Game");
        $finish;
    end
    initial begin #600000000;$fatal(1,"full system timeout");end
endmodule
