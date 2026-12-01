`timescale 1ns/1ps
module basys3_cnn_top #(parameter MEM_DIR="",parameter SIM_FAST=0)(
    input wire clk,input wire btnC,input wire btnU,input wire btnL,input wire btnD,input wire btnR,
    input wire [15:0] sw,inout wire PS2Clk,inout wire PS2Data,
    output wire [7:0] JB,output wire [15:0] led,
    output wire [6:0] seg,output wire [3:0] an,output wire dp,
    output wire [3:0] vgaRed,output wire [3:0] vgaGreen,output wire [3:0] vgaBlue,
    output wire Hsync,output wire Vsync
);
    // Power-on reset after configuration. The OLED power-down sequence is not cut short by the app reset.
    reg [15:0] por_count=0;
    wire por=por_count<(SIM_FAST?16'd32:16'd1024);
    always @(posedge clk)if(por)por_count<=por_count+1'b1;
    wire go_button,clear_button,mouse_reset_button,sleep_button,app_reset_button;
    button_filter #(.STABLE_CYCLES(SIM_FAST?4:500000)) b0(clk,por,btnC,go_button);
    button_filter #(.STABLE_CYCLES(SIM_FAST?4:500000)) b1(clk,por,btnU,clear_button);
    button_filter #(.STABLE_CYCLES(SIM_FAST?4:500000)) b2(clk,por,btnL,mouse_reset_button);
    // btnD: short press = menu step back, hold 1.5 s = OLED sleep / wake (button_hold, ui_support.v).
    wire menu_back_button;
    button_hold #(.STABLE_CYCLES(SIM_FAST?4:500000),.HOLD_CYCLES(SIM_FAST?64:150000000)) b3(clk,por,btnD,
        menu_back_button,sleep_button);
    button_filter #(.STABLE_CYCLES(SIM_FAST?4:500000)) b4(clk,por,btnR,app_reset_button);
    wire app_rst=por || app_reset_button;
    (* ASYNC_REG="TRUE" *)reg [15:0] sw_meta,sw_sync;
    reg [15:0] sw_prev;
    always @(posedge clk)if(por)begin sw_meta<=0;sw_sync<=0;sw_prev<=0;end
                         else begin sw_meta<=sw;sw_sync<=sw_meta;sw_prev<=sw_sync;end
    // switch flipped up (one clock); what it does depends on the screen (ui_ctrl.v)
    wire [15:0] sw_rise=sw_sync&~sw_prev;
    wire mouse_ready,packet_valid,left_button,right_button,middle_button,mouse_error;
    wire signed [8:0] mouse_dx,mouse_dy;
    mouse_controller #(.STARTUP_CYCLES(SIM_FAST?100:50000000)) mouse(
        clk,app_rst || mouse_reset_button,PS2Clk,PS2Data,mouse_ready,packet_valid,
        mouse_dx,mouse_dy,left_button,right_button,middle_button,mouse_error);
    reg old_left,old_right,old_middle;
    always @(posedge clk)begin
        if(app_rst)begin old_left<=0;old_right<=0;old_middle<=0;end
        else if(packet_valid)begin old_left<=left_button;old_right<=right_button;old_middle<=middle_button;end
    end
    wire mouse_clear=packet_valid && right_button && !old_right;
    wire go=go_button || (packet_valid && middle_button && !old_middle);

    // ---------------- screens, switches, settings, PvP drawing time (ui_ctrl.v) ----------------
    // Power-up and btnR open the start menu: Wizard Duel, Rune Practice, or Dark Arts Defence (level select
    // first). SW7 opens the settings (Instructions / Exit Game) over any screen and pauses the game.
    localparam [2:0] SCR_MENU=3'd0,SCR_DUEL=3'd1,SCR_PRACTICE=3'd2,SCR_DEFENCE=3'd3,SCR_LEVEL=3'd4;
    wire [2:0] screen,set_page;wire [1:0] menu_sel,lvl_sel,stage;
    wire start_game,def_restart,settings_on,set_ingame,set_manual,set_sel,game_input;
    wire [7:0] item_req;wire item_frz,item_boom,draw_on,time_up,auto_go;wire [6:0] draw_t;
    wire [5:0] cursor_x,cursor_y;
    wire left_release=packet_valid && !left_button && old_left;
    wire in_menu=(screen==SCR_MENU)||(screen==SCR_LEVEL);
    wire game_ready,def_over,app_busy;
    ui_ctrl #(.TICK_CYCLES(SIM_FAST?64:1666667)) ui(.clk(clk),.rst(app_rst),.go(go),.btn_next(clear_button),
        .btn_back(menu_back_button),.left_release(left_release),.right_click(mouse_clear),
        .paint_start(packet_valid && left_button),.cursor_y(cursor_y),.sw(sw_sync),.sw_rise(sw_rise),
        .duel_ready(game_ready),.def_over(def_over),.rec_busy(app_busy),
        .screen(screen),.menu_sel(menu_sel),.lvl_sel(lvl_sel),.stage(stage),.start_game(start_game),.def_restart(def_restart),
        .settings_on(settings_on),.set_ingame(set_ingame),.set_manual(set_manual),.set_page(set_page),.set_sel(set_sel),
        .item_req(item_req),.def_frz(item_frz),.def_boom(item_boom),
        .draw_on(draw_on),.draw_t(draw_t),.time_up(time_up),.auto_go(auto_go),.game_input(game_input));
    wire menu_clear=start_game;

    // recognition: wait for the stroke to end -> normalise -> CNN -> similarity scan of the 10 logits
    localparam IDLE=0,WAIT_DRAW=1,PREP_START=2,PREP_WAIT=3,CORE_START=4,CORE_WAIT=5,
               SIM_ADDR=6,SIM_VALUE=7,SIM_DONE=8;
    reg [3:0] state;
    assign app_busy=(state!=IDLE);
    reg result_valid,empty_image;
    reg [3:0] check_index;
    reg core_start,prep_start;
    // rune similarity (v11.1): margin between the largest and the second largest logit (Q8.8),
    // similarity = min(100, (margin*5)>>5) % (60 % at margin 384 = 1.5 logits; training/similarity_calib.py)
    reg signed [31:0] sim_b1,sim_b2;reg [6:0] rec_sim;reg rec_pulse;
    wire signed [32:0] sim_margin={sim_b1[31],sim_b1}-{sim_b2[31],sim_b2};
    wire [11:0] sim_x5={2'd0,sim_margin[9:0]}*12'd5;
    wire [6:0] sim_value=(sim_margin>=33'sd640)?7'd100:sim_x5[11:5];
    wire [783:0] bitmap;
    wire painting;
    wire canvas_clear=!app_busy && game_input && !in_menu && (clear_button || mouse_clear);
    // Duel Night game state (game_ctrl below). While a spell animation plays (game not ready)
    // drawing and recognition are locked. On the menus, with the settings open and after the PvP
    // drawing time ran out, drawing and recognition are locked as well.
    wire game_clear,game_player,game_over,game_shield0,game_shield1,game_caster,game_absorb,game_msg_a;
    wire game_protocol_error;
    wire [1:0] game_winner,game_anim;
    wire [6:0] game_hp0,game_hp1,game_t,game_msg_v,game_msg_w;
    wire [3:0] game_mp0,game_mp1,game_spell,game_msg_kind,game_msg_spell;
    wire [29:0] game_cd0,game_cd1;wire [9:0] game_avail0,game_avail1;wire [39:0] game_cost;
    wire [4:0] game_round;wire [7:0] game_idle;
    // v11.1 / v12: elements / traits / grades / potions (game_ctrl) for the VGA (duel_x) and the LEDs
    wire [1:0] game_msg_e,game_msg_grade;wire [3:0] game_pot0,game_pot1;wire [7:0] game_items;wire game_msg_t;wire [6:0] game_msg_sim;
    wire [2:0] game_mark0,game_mark1;wire [5:0] game_stat0,game_stat1;
    // Dark Arts Defence (defence_ctrl below): drawing is locked while a bolt flies, during cutscenes
    // and after the game is over; every recognised rune clears the canvas for the next one.
    wire def_ready,def_clear;
    wire draw_locked=in_menu || settings_on || time_up || (screen==SCR_DUEL && !game_ready) ||
                     (screen==SCR_DEFENCE && !def_ready);
    // recognition request: BTNC / middle click (not while locked), or the PvP time-out submit
    wire rec_go=(go && game_input && !draw_locked) || auto_go;
    drawing_canvas canvas(clk,app_rst,canvas_clear || game_clear || menu_clear || def_clear,(app_busy && state!=WAIT_DRAW) || draw_locked,
        packet_valid,mouse_dx,mouse_dy,left_button,bitmap,cursor_x,cursor_y,painting);
    wire [9:0] prep_canvas_addr,prep_pixel_addr;
    wire prep_pixel_we,prep_pixel_bit,prep_busy,prep_done,prep_empty;
    wire prep_canvas_bit=bitmap[prep_canvas_addr];
    input_normalizer normalizer(clk,app_rst,prep_start,1'b1,prep_canvas_addr,prep_canvas_bit,
        prep_pixel_we,prep_pixel_addr,prep_pixel_bit,prep_busy,prep_done,prep_empty);
    wire core_busy,core_done;
    wire [3:0] prediction;
    wire signed [31:0] logit_data;
    cnn_core #(.MEM_DIR(MEM_DIR)) core(
        .clk(clk),.rst(app_rst),.pixel_we(prep_pixel_we),.pixel_addr(prep_pixel_addr),.pixel_bit(prep_pixel_bit),
        .start(core_start),.busy(core_busy),.done(core_done),.prediction(prediction),
        .logit_addr(check_index),.logit_data(logit_data),
        .conv_valid(),.conv_addr(),.conv_acc_out(),.relu_out(),.pool_valid(),.pool_addr(),.pool_out(),
        .fc_valid(),.fc_addr(),.fc_acc_out(),.fc_logit_out());
    always @(posedge clk)begin
        if(app_rst)begin
            state<=IDLE;result_valid<=0;empty_image<=0;
            sim_b1<=0;sim_b2<=0;rec_sim<=0;rec_pulse<=0;check_index<=0;core_start<=0;prep_start<=0;
        end else begin
            core_start<=0;prep_start<=0;rec_pulse<=0;
            if(canvas_clear || menu_clear)begin result_valid<=0;empty_image<=0;end
            // a new drawing starts: the last result (digit, similarity) is cleared, not before
            if(packet_valid && left_button && !app_busy && !draw_locked)begin result_valid<=0;empty_image<=0;end
            case(state)
                IDLE:if(rec_go && !canvas_clear)begin result_valid<=0;empty_image<=0;state<=WAIT_DRAW;end
                WAIT_DRAW:if(!painting)state<=PREP_START;
                PREP_START:begin prep_start<=1;state<=PREP_WAIT;end
                PREP_WAIT:if(prep_done)begin
                    if(prep_empty)begin empty_image<=1;state<=IDLE;end else state<=CORE_START;
                end
                CORE_START:begin core_start<=1;state<=CORE_WAIT;end
                CORE_WAIT:if(core_done)begin check_index<=0;sim_b1<=32'sh80000000;sim_b2<=32'sh80000000;state<=SIM_ADDR;end
                // similarity: scan the 10 logits for the largest and the second largest
                SIM_ADDR:state<=SIM_VALUE;
                SIM_VALUE:begin
                    if(logit_data>sim_b1)begin sim_b2<=sim_b1;sim_b1<=logit_data;end
                    else if(logit_data>sim_b2)sim_b2<=logit_data;
                    if(check_index==9)state<=SIM_DONE;
                    else begin check_index<=check_index+1'b1;state<=SIM_ADDR;end
                end
                SIM_DONE:begin rec_sim<=sim_value;rec_pulse<=1;result_valid<=1;state<=IDLE;end
                default:state<=IDLE;
            endcase
        end
    end
    // Duel Night: every recognised drawing is a spell for the current player
    // (the digit is the spell, 0 = shield); an empty canvas passes the turn. The duel only runs
    // on the duel screen; btnR goes back to the start menu. In Rune Practice the recognition
    // works as before and the game ignores it.
    wire rec_done=rec_pulse;          // after the similarity scan (prediction and rec_sim valid)
    wire rec_blank=(state==PREP_WAIT) && prep_done && prep_empty;
    game_ctrl #(.TICK_CYCLES(SIM_FAST?64:1666667)) game(.clk(clk),.rst(app_rst),.active(screen==SCR_DUEL),.pause(settings_on),
        .rec_done(rec_done),.rec_digit(prediction),.rec_blank(rec_blank),.ready(game_ready),.clear_canvas(game_clear),
        .player(game_player),.over(game_over),.winner(game_winner),.hp0(game_hp0),.hp1(game_hp1),
        .mp0(game_mp0),.mp1(game_mp1),.cd0(game_cd0),.cd1(game_cd1),.avail0(game_avail0),.avail1(game_avail1),
        .cost(game_cost),.shield0(game_shield0),.shield1(game_shield1),.round(game_round),
        .anim_kind(game_anim),.anim_spell(game_spell),.anim_caster(game_caster),.anim_t(game_t),
        .anim_absorb(game_absorb),.idle_t(game_idle),.msg_kind(game_msg_kind),.msg_a(game_msg_a),
        .msg_spell(game_msg_spell),.msg_v(game_msg_v),.msg_w(game_msg_w),
        .rec_sim(rec_sim),.item_req(item_req),
        .msg_e(game_msg_e),.msg_grade(game_msg_grade),.msg_sim(game_msg_sim),.msg_t(game_msg_t),
        .mark0(game_mark0),.mark1(game_mark1),.stat0(game_stat0),.stat1(game_stat1),.pot0(game_pot0),.pot1(game_pot1),
        .items_left(game_items),
        .protocol_error(game_protocol_error));
    // ---------------- Dark Arts Defence: game rules + cutscene sequencer (display side) ----------------
    // A rune recognised on the defence screen is cast; BTNC or a middle click after game over
    // starts a new game. def_anim (display subsystem) owns the cutscene lengths: defence_ctrl
    // requests a cutscene and waits for its completion.
    wire def_tick,def_restart_now,def_cut_req,def_cut_done;wire [1:0] def_cut_id,def_cut;wire [7:0] def_cut_t;
    wire [319:0] d_slots;wire [2:0] d_hearts;wire [16:0] d_score;wire [19:0] d_score_bcd;
    wire [3:0] d_kills,d_level,d_boss_hp,d_shf,d_sp,d_msg_sp;wire d_boss,d_dark,d_shielded,d_over,d_ready;
    wire [7:0] d_prot;wire [4:0] d_hurt,d_msg;wire [1:0] d_kind,d_curse;wire [5:0] d_sp_t;
    wire [9:0] d_px,d_py,d_cx,d_cy;wire [8:0] d_curse_t;wire [2:0] d_msg_mon;wire [6:0] d_msg_v;
    wire d_frz,d_won;wire [4:0] d_boom;wire [3:0] d_goal;wire [1:0] def_items;   // one-time items: SW0 Freeze, SW1 Destroy all
    wire def_active=(screen==SCR_DEFENCE);
    assign def_clear=def_active && rec_done;
    defence_ctrl #(.TICK_CYCLES(SIM_FAST?64:1666667)) defence(.clk(clk),.rst(app_rst),.active(def_active),
        .rec_done(rec_done && def_active),.rec_digit(prediction),.restart(def_restart),
        .item_frz(item_frz),.item_boom(item_boom),.items_left(def_items),.stage(stage),.pause(settings_on),
        .tick_out(def_tick),.restart_now(def_restart_now),.cut_req(def_cut_req),.cut_id(def_cut_id),.cut_done(def_cut_done),
        .ready(def_ready),.over_now(def_over),
        .d_slots(d_slots),.d_hearts(d_hearts),.d_score(d_score),.d_score_bcd(d_score_bcd),.d_kills(d_kills),
        .d_level(d_level),.d_boss(d_boss),.d_boss_hp(d_boss_hp),.d_dark(d_dark),.d_shielded(d_shielded),.d_shf(d_shf),
        .d_prot(d_prot),.d_hurt(d_hurt),.d_kind(d_kind),.d_sp(d_sp),.d_sp_t(d_sp_t),.d_px(d_px),.d_py(d_py),
        .d_curse(d_curse),.d_curse_t(d_curse_t),.d_cx(d_cx),.d_cy(d_cy),.d_msg(d_msg),.d_msg_sp(d_msg_sp),
        .d_msg_mon(d_msg_mon),.d_msg_v(d_msg_v),.d_over(d_over),.d_ready(d_ready),.d_frz(d_frz),.d_boom(d_boom),
        .d_won(d_won),.d_goal(d_goal));
    def_anim cutscenes(.clk(clk),.rst(app_rst || !def_active || def_restart_now),.tick(def_tick),.req(def_cut_req),
        .req_id(def_cut_id),.cut(def_cut),.cut_t(def_cut_t),.done(def_cut_done));
    reg oled_enable;
    // Sleep only by holding btnD; starting a game always wakes the OLED, because the drawing canvas
    // lives on it (a sleeping OLED looked like a blank canvas).
    always @(posedge clk)if(por)oled_enable<=1;else if(menu_clear)oled_enable<=1;else if(sleep_button)oled_enable<=!oled_enable;
    wire [12:0] oled_pixel_index;
    wire [15:0] oled_color;
    wire oled_ready,oled_frame_done;
    // oled_ui is a 4-stage pipeline: colour arrives UI_LATENCY clock-enable steps after the index.
    localparam UI_LATENCY=4;
    // OLED: the drawing canvas with the cursor, the recognised digit and spell, whose turn it is
    // (menu: the two choices).
    oled_ui renderer(.clk(clk),.ce(1'b1),.pixel_index(oled_pixel_index),.bitmap(bitmap),.cursor_x(cursor_x),.cursor_y(cursor_y),
        .mouse_ready(mouse_ready),.busy(app_busy),.result_valid(result_valid),.empty(empty_image),
        .prediction(prediction),.game_player(game_player && !def_active),
        .game_ready(def_active?def_ready:game_ready),.game_over(def_active?def_over:game_over),.screen(screen),
        .menu_sel((screen==SCR_LEVEL)?lvl_sel:menu_sel),.hp_p1(game_hp0),.hp_p2(game_hp1),.lives(d_hearts),.sim(rec_sim),
        .settings(settings_on),.draw_on(draw_on),.draw_t(draw_t),.time_up(time_up),.color(oled_color));
    wire oled_cs,oled_sck,oled_mosi,oled_dc,oled_res,oled_vcc,oled_pmod;
    oled_rgb #(.POWER_DELAY_CYCLES(SIM_FAST?100:10000000),.LOGIC_DELAY_CYCLES(SIM_FAST?10:100000),
        .RESET_DELAY_CYCLES(SIM_FAST?10:2000),.PIXEL_LATENCY(UI_LATENCY)) oled(clk,por,oled_enable,oled_pixel_index,oled_color,
        oled_ready,oled_frame_done,oled_cs,oled_sck,oled_mosi,oled_dc,oled_res,oled_vcc,oled_pmod);
    // JB[0..3] = module pins 1..4, JB[4..7] = pins 7..10; pin 3 is unused (tied low).
    assign JB={oled_pmod,oled_vcc,oled_res,oled_dc,oled_sck,1'b0,oled_mosi,oled_cs};
    // VGA (main display): start menu, duel or rune practice screen. It runs from power-on reset
    // only, so the monitor keeps sync through app resets, and it stays on while the OLED sleeps.
    vga_display #(.MEM_DIR(MEM_DIR)) vga(.clk(clk),.rst(por),
        .game_ready(game_ready),.game_over(game_over),.winner(game_winner),.player(game_player),
        .hp0(game_hp0),.hp1(game_hp1),.mp0(game_mp0),.mp1(game_mp1),.cd0(game_cd0),.cd1(game_cd1),
        .avail0(game_avail0),.avail1(game_avail1),.cost(game_cost),.shield0(game_shield0),.shield1(game_shield1),
        .round(game_round),.anim_kind(game_anim),.anim_spell(game_spell),.anim_caster(game_caster),
        .anim_t(game_t),.anim_absorb(game_absorb),.idle_t(game_idle),.msg_kind(game_msg_kind),.msg_a(game_msg_a),
        .msg_spell(game_msg_spell),.msg_v(game_msg_v),.msg_w(game_msg_w),
        .duel_x({game_msg_t,game_msg_sim,game_msg_grade,game_msg_e,game_pot1,game_pot0,game_stat1,game_stat0,game_mark1,game_mark0}),
        .ui_bus({def_items,d_goal,d_won,rec_sim,draw_t,draw_on,set_sel,set_page,set_manual,set_ingame,settings_on}),
        .screen(screen),.menu_sel((screen==SCR_LEVEL)?lvl_sel:menu_sel),.bitmap(bitmap),
        .cnn_we(prep_pixel_we && !core_busy),.cnn_addr(prep_pixel_addr),.cnn_bit(prep_pixel_bit),
        .cursor_x(cursor_x),.cursor_y(cursor_y),.mouse_ready(mouse_ready),.cnn_busy(app_busy),
        .result_valid(result_valid),.empty(empty_image),.prediction(prediction),
        .d_slots(d_slots),.d_hearts(d_hearts),.d_score_bcd(d_score_bcd),.d_kills(d_kills),.d_level(d_level),.d_boss(d_boss),
        .d_boss_hp(d_boss_hp),.d_dark(d_dark),.d_shielded(d_shielded),.d_shf(d_shf),.d_prot(d_prot),.d_hurt(d_hurt),
        .d_kind(d_kind),.d_sp(d_sp),.d_sp_t(d_sp_t),.d_px(d_px),.d_py(d_py),.d_curse(d_curse),.d_curse_t(d_curse_t),
        .d_cx(d_cx),.d_cy(d_cy),.d_msg(d_msg),.d_msg_sp(d_msg_sp),.d_msg_mon(d_msg_mon),.d_msg_v(d_msg_v),.d_over(d_over),
        .d_ready(d_ready),.d_cut(def_cut),.d_cut_t(def_cut_t),.d_frz(d_frz),.d_boom(d_boom),
        .vga_r(vgaRed),.vga_g(vgaGreen),.vga_b(vgaBlue),.hsync(Hsync),.vsync(Vsync));
    // LEDs (only game information; LED7 = settings open on every screen)
    //   PvP:  P1 potions LED15..12 (SW15..12), P2 potions LED3..0 (SW3..0); lit until the switch is flipped
    //   PvE:  lives LED15..11, Freeze / Bomb LED0 / LED1 (SW0 / SW1)
    //   menus / Practice: LED7 only
    wire [4:0] life_leds={d_hearts>=3'd5,d_hearts>=3'd4,d_hearts>=3'd3,d_hearts>=3'd2,d_hearts>=3'd1};
    wire duel_leds=(screen==SCR_DUEL);
    assign led=def_active?{life_leds,3'b000,settings_on,5'b00000,def_items[0],def_items[1]}:
               duel_leds?{game_items[0],game_items[1],game_items[2],game_items[3],4'b0000,settings_on,3'b000,
                          game_items[7],game_items[6],game_items[5],game_items[4]}:
               {8'b0000_0000,settings_on,7'b000_0000};
    wire [15:0] display_digits=def_active?d_score_bcd[15:0]:{4'hf,4'hf,
        app_busy?4'hb:empty_image?4'he:4'hf,result_valid?prediction:4'hf};
    seven_segment display(clk,por,display_digits,seg,an,dp);
endmodule
