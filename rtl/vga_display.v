`timescale 1ns/1ps
// 640x480 @ 60 Hz VGA screens of Harry Potter: Duel Night. `screen` selects one of three:
//
// 0 start menu: the castle over the lake (rippling reflection, two bobbing boats), the title
//   "Harry Potter: / Duel Night" in large letters (font x4) and two option boxes, 1 Wizard
//   Duel and 2 Rune Practice (menu_sel = highlighted option).
// 1 duel (battle): the courtyard, P1 (near, bottom left, 112x176) and P2 (far, top right, at
//   3/4 size, mirrored) on glowing platforms, status boxes with HP/MP bars, spell effects
//   (projectiles with trails along arcs, impact bursts, auras), the message box and the
//   current player's spell menu. In a duel the drawing canvas is on the OLED.
// 2 rune practice: the handwriting recognition screen over the library (drawing canvas 28x28
//   with grid and cursor, result box with the recognised digit and its spell, status lines
//   and a thumbnail of the image the CNN received).
// 3 Dark Arts Defence (Magic-Touch style, defence_ctrl.v): the castle over the lake, falling
//   monsters (two sprite layers) with rune badges and HP pips, the defender, spell bolts,
//   Protego bubble, the dark wizard with his snake shield, curse orb, Patronum wave, damage
//   vignette, boss HP bar, rune preview of the drawing, cutscene banners (def_anim).
// Art (backgrounds, characters, boats, effect shapes) by Yichun, converted to ROM files by
// training/import_yichun_art.py. Backgrounds are 160x120 with 16 colours, scaled x4 with
// bilinear filtering; sprites have 4 coverage (alpha) levels.
//
// How it works
// - The game state is sampled once per frame at line 500 (vertical blanking), so a frame
//   never mixes two states. Everything that depends only on the state (character positions,
//   tints, the spell effect and its position, shake, flash...) is computed once per frame.
// - A text painter rewrites the 40x30 character map (a block RAM) during blanking from a
//   fixed list of print operations per screen (title, status boxes, messages, spell menu...).
//   The menu title and the big result digit are drawn through the same text path (a font
//   lookup with a scaled glyph position), so they need no font ROM of their own.
// - The pixel renderer is a 12-stage clock-enable pipeline, register to register at
//   100 MHz; sync and blanking are delayed to match (LATENCY).
// Bit-exact reference model: training/vga_reference.py (render, derive, text_ops).
module vga_display #(parameter MEM_DIR="")(
    input wire clk,input wire rst,
    // game state (game_ctrl.v)
    input wire game_ready,input wire game_over,input wire [1:0] winner,input wire player,
    input wire [6:0] hp0,input wire [6:0] hp1,input wire [3:0] mp0,input wire [3:0] mp1,
    input wire [29:0] cd0,input wire [29:0] cd1,input wire [9:0] avail0,input wire [9:0] avail1,
    input wire [39:0] cost,input wire shield0,input wire shield1,input wire [4:0] round,
    input wire [1:0] anim_kind,input wire [3:0] anim_spell,input wire anim_caster,input wire [6:0] anim_t,
    input wire anim_absorb,input wire [7:0] idle_t,
    input wire [3:0] msg_kind,input wire msg_a,input wire [3:0] msg_spell,input wire [6:0] msg_v,input wire [6:0] msg_w,
    // duel (v11.1 / v12): {msg_t, msg_sim[6:0], msg_grade[1:0], msg_e[1:0], pot1[3:0], pot0[3:0], stat1[5:0],
    // stat0[5:0], mark1[2:0], mark0[2:0]} of game_ctrl (marks, statuses, potions left, grade, similarity, effectiveness)
    input wire [37:0] duel_x,
    // v12 ui_ctrl / practice / defence extras: {def_items[1:0], d_goal[3:0], d_won, rec_sim[6:0], draw_t[6:0],
    // draw_on, set_sel, set_page[2:0], set_manual, set_ingame, settings_on}
    input wire [28:0] ui_bus,
    // screen: 0 start menu, 1 duel, 2 rune practice, 3 Dark Arts Defence, 4 PvE level select;
    // menu_sel: the highlighted card (start menu or level select)
    input wire [2:0] screen,input wire [1:0] menu_sel,
    // Dark Arts Defence (screen 3): display snapshot of defence_ctrl and the def_anim cutscene
    input wire [319:0] d_slots,input wire [2:0] d_hearts,input wire [19:0] d_score_bcd,input wire [3:0] d_kills,
    input wire [3:0] d_level,input wire d_boss,input wire [3:0] d_boss_hp,input wire d_dark,input wire d_shielded,
    input wire [3:0] d_shf,input wire [7:0] d_prot,input wire [4:0] d_hurt,input wire [1:0] d_kind,input wire [3:0] d_sp,
    input wire [5:0] d_sp_t,input wire [9:0] d_px,input wire [9:0] d_py,input wire [1:0] d_curse,input wire [8:0] d_curse_t,
    input wire [9:0] d_cx,input wire [9:0] d_cy,input wire [4:0] d_msg,input wire [3:0] d_msg_sp,input wire [2:0] d_msg_mon,
    input wire [6:0] d_msg_v,input wire d_over,input wire d_ready,input wire [1:0] d_cut,input wire [7:0] d_cut_t,
    input wire d_frz,input wire [4:0] d_boom,      // v11.1 one-time items: monsters frozen, Destroy-all flash
    // rune practice: drawing canvas, copy port of the CNN input image, recognition status
    input wire [783:0] bitmap,input wire cnn_we,input wire [9:0] cnn_addr,input wire cnn_bit,
    input wire [5:0] cursor_x,input wire [5:0] cursor_y,
    input wire mouse_ready,input wire cnn_busy,input wire result_valid,input wire empty,
    input wire [3:0] prediction,
    output reg [3:0] vga_r,output reg [3:0] vga_g,output reg [3:0] vga_b,
    output reg hsync,output reg vsync
);
    localparam H_ACTIVE=640,H_FRONT=16,H_SYNC=96,H_BACK=48,H_TOTAL=H_ACTIVE+H_FRONT+H_SYNC+H_BACK;
    localparam V_ACTIVE=480,V_FRONT=10,V_SYNC=2,V_BACK=33,V_TOTAL=V_ACTIVE+V_FRONT+V_SYNC+V_BACK;
    localparam LATENCY=13;  // vga_game pipeline depth in pixel clock-enable steps
    localparam LATCH_LINE=500;

    reg [1:0] divider;
    always @(posedge clk)if(rst)divider<=0;else divider<=divider+1'b1;
    wire pixel_ce=(divider==2'd3);

    reg [9:0] h,v;
    wire h_last=(h==H_TOTAL-1),v_last=(v==V_TOTAL-1);
    always @(posedge clk)begin
        if(rst)begin h<=0;v<=0;end
        else if(pixel_ce)begin
            h<=h_last?10'd0:h+1'b1;
            if(h_last)v<=v_last?10'd0:v+1'b1;
        end
    end
    wire latch=pixel_ce && (v==LATCH_LINE) && (h==10'd0);

    wire active_now=(h<H_ACTIVE) && (v<V_ACTIVE);
    wire hs_now=!((h>=H_ACTIVE+H_FRONT) && (h<H_ACTIVE+H_FRONT+H_SYNC));
    wire vs_now=!((v>=V_ACTIVE+V_FRONT) && (v<V_ACTIVE+V_FRONT+V_SYNC));
    reg [9:0] ui_x,ui_y;
    reg [2:0] flags[0:LATENCY];   // {vsync,hsync,active}
    wire [11:0] rgb;
    integer i;
    always @(posedge clk)begin
        if(rst)begin
            ui_x<=0;ui_y<=0;
            for(i=0;i<=LATENCY;i=i+1)flags[i]<=3'b110;
            vga_r<=0;vga_g<=0;vga_b<=0;hsync<=1;vsync<=1;
        end else if(pixel_ce)begin
            ui_x<=h;ui_y<=v;
            flags[0]<={vs_now,hs_now,active_now};
            for(i=1;i<=LATENCY;i=i+1)flags[i]<=flags[i-1];
            {vga_r,vga_g,vga_b}<=flags[LATENCY][0]?rgb:12'h000;
            hsync<=flags[LATENCY][1];
            vsync<=flags[LATENCY][2];
        end
    end

    vga_game #(.MEM_DIR(MEM_DIR)) game(.clk(clk),.rst(rst),.ce(pixel_ce),.latch(latch),.x(ui_x),.y(ui_y),
        .game_ready(game_ready),.game_over(game_over),.winner(winner),.player(player),.hp0(hp0),.hp1(hp1),
        .mp0(mp0),.mp1(mp1),.cd0(cd0),.cd1(cd1),.avail0(avail0),.avail1(avail1),.cost(cost),
        .shield0(shield0),.shield1(shield1),.round(round),.anim_kind(anim_kind),.anim_spell(anim_spell),
        .anim_caster(anim_caster),.anim_t(anim_t),.anim_absorb(anim_absorb),.idle_t(idle_t),
        .msg_kind(msg_kind),.msg_a(msg_a),.msg_spell(msg_spell),.msg_v(msg_v),.msg_w(msg_w),.duel_x(duel_x),.ui_bus(ui_bus),
        .screen(screen),.menu_sel(menu_sel),.bitmap(bitmap),.cnn_we(cnn_we),.cnn_addr(cnn_addr),.cnn_bit(cnn_bit),
        .cursor_x(cursor_x),.cursor_y(cursor_y),.mouse_ready(mouse_ready),.cnn_busy(cnn_busy),
        .result_valid(result_valid),.empty(empty),
        .prediction(prediction),
        .d_slots(d_slots),.d_hearts(d_hearts),.d_score_bcd(d_score_bcd),.d_kills(d_kills),.d_level(d_level),
        .d_boss(d_boss),.d_boss_hp(d_boss_hp),.d_dark(d_dark),.d_shielded(d_shielded),.d_shf(d_shf),.d_prot(d_prot),
        .d_hurt(d_hurt),.d_kind(d_kind),.d_sp(d_sp),.d_sp_t(d_sp_t),.d_px(d_px),.d_py(d_py),.d_curse(d_curse),
        .d_curse_t(d_curse_t),.d_cx(d_cx),.d_cy(d_cy),.d_msg(d_msg),.d_msg_sp(d_msg_sp),.d_msg_mon(d_msg_mon),
        .d_msg_v(d_msg_v),.d_over(d_over),.d_ready(d_ready),.d_cut(d_cut),.d_cut_t(d_cut_t),.d_frz(d_frz),.d_boom(d_boom),.rgb(rgb));
endmodule

// Screen renderer: rgb belongs to the (x,y) presented 12 clock-enable steps earlier (LATENCY).
module vga_game #(parameter MEM_DIR="")(
    input wire clk,input wire rst,input wire ce,input wire latch,
    input wire [9:0] x,input wire [9:0] y,
    input wire game_ready,input wire game_over,input wire [1:0] winner,input wire player,
    input wire [6:0] hp0,input wire [6:0] hp1,input wire [3:0] mp0,input wire [3:0] mp1,
    input wire [29:0] cd0,input wire [29:0] cd1,input wire [9:0] avail0,input wire [9:0] avail1,
    input wire [39:0] cost,input wire shield0,input wire shield1,input wire [4:0] round,
    input wire [1:0] anim_kind,input wire [3:0] anim_spell,input wire anim_caster,input wire [6:0] anim_t,
    input wire anim_absorb,input wire [7:0] idle_t,
    input wire [3:0] msg_kind,input wire msg_a,input wire [3:0] msg_spell,input wire [6:0] msg_v,input wire [6:0] msg_w,
    input wire [37:0] duel_x,input wire [28:0] ui_bus,   // see vga_display
    input wire [2:0] screen,input wire [1:0] menu_sel,
    // Dark Arts Defence (screen 3): display snapshot of defence_ctrl and the def_anim cutscene
    input wire [319:0] d_slots,input wire [2:0] d_hearts,input wire [19:0] d_score_bcd,input wire [3:0] d_kills,
    input wire [3:0] d_level,input wire d_boss,input wire [3:0] d_boss_hp,input wire d_dark,input wire d_shielded,
    input wire [3:0] d_shf,input wire [7:0] d_prot,input wire [4:0] d_hurt,input wire [1:0] d_kind,input wire [3:0] d_sp,
    input wire [5:0] d_sp_t,input wire [9:0] d_px,input wire [9:0] d_py,input wire [1:0] d_curse,input wire [8:0] d_curse_t,
    input wire [9:0] d_cx,input wire [9:0] d_cy,input wire [4:0] d_msg,input wire [3:0] d_msg_sp,input wire [2:0] d_msg_mon,
    input wire [6:0] d_msg_v,input wire d_over,input wire d_ready,input wire [1:0] d_cut,input wire [7:0] d_cut_t,
    input wire d_frz,input wire [4:0] d_boom,      // v11.1 one-time items: monsters frozen, Destroy-all flash
    // rune practice: drawing canvas, copy port of the CNN input image, recognition status
    input wire [783:0] bitmap,input wire cnn_we,input wire [9:0] cnn_addr,input wire cnn_bit,
    input wire [5:0] cursor_x,input wire [5:0] cursor_y,
    input wire mouse_ready,input wire cnn_busy,input wire result_valid,input wire empty,
    input wire [3:0] prediction,
    output reg [11:0] rgb
);
    // ---------------- art ROMs (art by Yichun, converted by training/import_yichun_art.py) ----------------
    // Backgrounds: 3 scenes (0 menu, 1 duel, 2 practice) of 160x120, 4-bit colour index, in four
    // parity banks (bank = 2*(y&1)+(x&1), entry scene*4800+(y>>1)*80+(x>>1)): the 2x2 neighbours
    // of a pixel are read in one step for bilinear x4 scaling.
    (* rom_style = "block" *) reg [3:0] bg0[0:14399];
    (* rom_style = "block" *) reg [3:0] bg1[0:14399];
    (* rom_style = "block" *) reg [3:0] bg2[0:14399];
    (* rom_style = "block" *) reg [3:0] bg3[0:14399];
    // Sprites: characters 112x176 at entries 0 (P1) and 19712 (P2), boats 64x32 at 39424 and 41472;
    // colour index and coverage (alpha 0..3) per pixel.
    (* rom_style = "block" *) reg [3:0] spr_rom[0:43519];
    (* rom_style = "block" *) reg [1:0] cov_rom[0:43519];
    // Projectile paths {x[9:0],y[9:0]}, index {caster, class, anim_t} (vga_reference.flight_table).
    (* rom_style = "block" *) reg [19:0] flight[0:1023];
    reg [11:0] bgpal[0:47];       // 16 colours per scene (small ROMs in LUTs)
    reg [11:0] spal[0:63];        // P1, P2, boat 1, boat 2
    reg [11:0] txtpal[0:15];      // text colours on dark panels / the picture
    reg [11:0] inkpal[0:15];      // the same colour indices in ink, for text on parchment (UI v3)
    // UI v3 proportional font (training/font16.py): 128 glyphs of 16x16 2-bit coverage, address
    // {code, row, col}; read twice per pixel (glyph through port A, drop shadow through port B).
    (* rom_style = "block" *) reg [1:0] font16[0:32767];
    reg [3:0] fw[0:127];          // advance widths (LUT ROM)
    // start menu title (training/menu_title.py): 320x80 2-bit coverage, read twice (title, shadow)
    (* rom_style = "block" *) reg [1:0] title_rom[0:25599];
    // Dark Arts Defence monsters (training/defence_art.py): 7 sprites tightly packed (pixel (c,r) of
    // sprite k at DBASE[k] + r*DW[k] + c, no power-of-two padding), 4-bit pen, pen 0 = transparent,
    // 10,398 entries = 3 RAMB18; read twice per pixel (two layers) through both BRAM ports.
    (* rom_style = "block" *) reg [3:0] mon_rom[0:10397];
    reg [11:0] mpal[0:127];       // 16 colours per monster type (small ROM in LUTs)
    // start menu card icons (training/menu_icons.py): 3 x 64x64 x 2-bit coverage
    (* rom_style = "block" *) reg [1:0] icon_rom[0:12287];
    initial begin
        $readmemh({MEM_DIR,"game_bg0.mem"},bg0);$readmemh({MEM_DIR,"game_bg1.mem"},bg1);
        $readmemh({MEM_DIR,"game_bg2.mem"},bg2);$readmemh({MEM_DIR,"game_bg3.mem"},bg3);
        $readmemh({MEM_DIR,"game_sprite.mem"},spr_rom);$readmemh({MEM_DIR,"game_sprite_cov.mem"},cov_rom);
        $readmemh({MEM_DIR,"game_flight.mem"},flight);
        $readmemh({MEM_DIR,"game_bgpal.mem"},bgpal);$readmemh({MEM_DIR,"game_spritepal.mem"},spal);
        $readmemh({MEM_DIR,"game_pal.mem"},txtpal);$readmemh({MEM_DIR,"game_pal_ink.mem"},inkpal);
        $readmemh({MEM_DIR,"font16.mem"},font16);$readmemh({MEM_DIR,"font16_w.mem"},fw);
        $readmemh({MEM_DIR,"menu_title.mem"},title_rom);
        $readmemh({MEM_DIR,"def_sprite.mem"},mon_rom);$readmemh({MEM_DIR,"menu_icons.mem"},icon_rom);$readmemh({MEM_DIR,"def_spritepal.mem"},mpal);
    end
    // Copy of the 28x28 image the CNN last received (written alongside cnn_core's image memory),
    // shown as a thumbnail on the rune practice screen.
    reg cnn_mem[0:1023];
    integer ci;
    initial for(ci=0;ci<1024;ci=ci+1)cnn_mem[ci]=1'b0;
    always @(posedge clk)if(cnn_we && cnn_addr<10'd784)cnn_mem[cnn_addr]<=cnn_bit;

    // UI v3 "Hogwarts parchment": ink panels, gold frames, house colours, parchment, crimson seals
    localparam [11:0] C_UI_BG=12'h211,C_FRAME_DIM=12'h962,C_BOX_FILL=12'h211,C_MSG_FRAME=12'h99A,
        C_BAND=12'h211,C_BAND_LINE=12'h786,
        C_P1=12'hD44,C_P2=12'h59D,C_HP_GOOD=12'h7B4,C_HP_MID=12'hDA3,C_HP_LOW=12'hC33,C_BAR_EMPTY=12'h322,
        C_MP=12'h59D,
        C_INK_DEEP=12'h110,C_GOLD=12'hC93,C_GOLD_L=12'hFD8,C_GOLD_D=12'h962,C_CRIMSON=12'hA22,C_CRIMSON_D=12'h611,
        C_SEAL_DIM=12'h822,C_BURNT=12'h864,C_BURNT_D=12'h642,C_PARCH0=12'hEDA,C_PARCH1=12'hEC9,C_PARCH2=12'hDC9,
        C_ICON=12'h711,C_KEYCAP=12'h322,C_TTL_HI=12'hFE9,C_TTL_LO=12'hDB5,C_TTL_SUB=12'hEDB,C_FLASH=12'hEEF,C_SHIELD_FILL=12'h4CF,C_SHIELD_RING=12'h8FF,C_WHITE=12'hFFF,
        C_GLOW=12'h6CE,C_FIRE=12'hFD9,C_PLAT_FILL=12'h234,C_PLAT1=12'h8AC,C_PLAT2=12'hDA8,
        // start menu option boxes; rune practice screen
        C_OPT_SEL=12'hFD6,C_OPT_FILL=12'h224,
        C_HEADER=12'h211,C_FRAME=12'h962,C_CANVAS=12'h000,C_GRID=12'h223,C_INK=12'hFFF,C_CURSOR=12'h0FF,
        // Dark Arts Defence
        C_DARK=12'h031,C_BFILL=12'h263,C_BRING=12'h5F8,C_BADGE_FILL=12'h112,C_STUN=12'hCCF,C_ICE=12'h9DF,C_BOSS_BAR=12'h95D,
        C_WAVE=12'hDEF,C_VIG=12'hF22,
        // UI kit: gold ornaments, key caps
        C_ORN=12'hDB5,C_ORN_HI=12'hFE9,C_KEY=12'h446,C_KEY_HI=12'h99B,C_KEY_LO=12'h112,C_ORB_CORE=12'hDFD,C_ORB=12'h4E6,C_ORB_GLOW=12'h2C4,C_ORB_SPARK=12'h8F8;
    localparam [1:0] A_NONE=2'd0,A_SPELL=2'd1,A_FIZZLE=2'd2,A_KO=2'd3;
    localparam [1:0] FK_PROJ=2'd1,FK_IMPACT=2'd2,FK_AURA=2'd3;      // spell effect kinds
    localparam [3:0] FX_FIZZLE=4'd10,FX_VICTORY=4'd11;              // effect ids besides the spells
    // text colours: index into the text palette (game_pal.mem)
    localparam [3:0] T_WHITE=4'd0,T_GOLD=4'd1,T_LABEL=4'd2,T_P1=4'd3,T_P2=4'd4,T_GOOD=4'd5,T_BAD=4'd6,T_WARN=4'd7,
                     T_DIM=4'd8,T_HELP=4'd9,T_CYAN=4'd10,T_CREAM=4'd11,T_BUSY=4'd12,T_IDLE=4'd13,T_DIGIT_DIM=4'd14,T_TITLE_LO=4'd15;

    function [11:0] avg;   // per-channel average of two colours
        input [11:0] a,b;
        reg [4:0] r,g,bl;
        begin
            r={1'b0,a[11:8]}+{1'b0,b[11:8]};g={1'b0,a[7:4]}+{1'b0,b[7:4]};bl={1'b0,a[3:0]}+{1'b0,b[3:0]};
            avg={r[4:1],g[4:1],bl[4:1]};
        end
    endfunction
    function [3:0] mix4;   // channel of blend()
        input [3:0] b,f;input [1:0] alpha;
        reg [5:0] s;
        begin
            case(alpha)
                2'd0:mix4=b;
                2'd3:mix4=f;
                2'd1:begin s={2'd0,b}+{1'b0,b,1'b0}+{2'd0,f};mix4=s[5:2];end
                default:begin s={2'd0,f}+{1'b0,f,1'b0}+{2'd0,b};mix4=s[5:2];end
            endcase
        end
    endfunction
    function [11:0] blend;  // Yichun's v7_blend: alpha 1 = 1/4 front, 2 = 3/4 front, 3 = front
        input [11:0] back,front;input [1:0] alpha;
        blend={mix4(back[11:8],front[11:8],alpha),mix4(back[7:4],front[7:4],alpha),mix4(back[3:0],front[3:0],alpha)};
    endfunction
    function [11:0] tint_colour;
        input [2:0] t;
        case(t)3'd1:tint_colour=12'h9DF;3'd2:tint_colour=12'hB5F;3'd3:tint_colour=12'h7F7;default:tint_colour=12'h7BF;endcase
    endfunction
    function [10:0] absd;
        input signed [11:0] a;
        begin absd=a[11]?(~a[10:0])+1'b1:a[10:0]; end
    endfunction

    // =====================================================================
    // Per-frame state, sampled at line 500
    // =====================================================================
    reg f_ready,f_over,f_player,f_sh0,f_sh1,f_c,f_absorb,f_ma;
    reg [1:0] f_winner,f_kind;
    reg [6:0] f_hp0,f_hp1,f_t,f_mv,f_mw;
    reg [3:0] f_mp0,f_mp1,f_sp,f_mk,f_ms;
    reg [29:0] f_cd0,f_cd1;reg [9:0] f_av0,f_av1;reg [39:0] f_cost;reg [4:0] f_round;reg [7:0] f_idle;
    reg [2:0] f_scr;reg [1:0] f_sel;reg f_mr,f_busy,f_valid,f_empty;reg [5:0] f_cux,f_cuy;reg [3:0] f_pred;
    // Dark Arts Defence
    reg [319:0] f_ds;reg [2:0] f_hearts;reg [19:0] f_score;reg [3:0] f_kills,f_level,f_bhp,f_shf,f_dsp,f_msp;
    reg f_boss,f_dark,f_shd,f_dover,f_dready;reg [7:0] f_prot,f_ct;reg [4:0] f_hurt,f_dmsg;reg [1:0] f_dkind,f_curse,f_cut;
    reg [5:0] f_spt;reg [9:0] f_px,f_py,f_cx,f_cy;reg [8:0] f_curt;reg [2:0] f_mmon;reg [6:0] f_mv2;
    reg f_frz;reg [4:0] f_boom;          // v11.1 items
    // v11.1 duel: elemental marks, statuses {curse, static, recoil, chill, burn[1:0]}, potions {HP, MP},
    // last hit effectiveness, weak cast, similarity, trait shown
    reg [37:0] f_dx;
    wire [2:0] f_mark0=f_dx[2:0],f_mark1=f_dx[5:3];wire [5:0] f_st0=f_dx[11:6],f_st1=f_dx[17:12];
    wire [3:0] f_pot0=f_dx[21:18],f_pot1=f_dx[25:22];wire [1:0] f_me=f_dx[27:26],f_mgrade=f_dx[29:28];
    wire [6:0] f_msim=f_dx[36:30];wire f_mt=f_dx[37];
    // v12 settings / manual page, PvP drawing time, practice similarity, Defence result, goal, items left
    reg [28:0] f_ux;
    wire f_set=f_ux[0],f_set_in=f_ux[1],f_set_man=f_ux[2];wire [2:0] f_set_pg=f_ux[5:3];wire f_set_sel=f_ux[6];
    wire f_dron=f_ux[7];wire [6:0] f_drt=f_ux[14:8],f_rsim=f_ux[21:15];wire f_won=f_ux[22];wire [3:0] f_goal=f_ux[26:23];
    wire [1:0] f_items=f_ux[28:27];
    always @(posedge clk)begin
        if(rst)begin
            f_ready<=0;f_over<=0;f_player<=0;f_sh0<=0;f_sh1<=0;f_c<=0;f_absorb<=0;f_ma<=0;f_winner<=0;f_kind<=0;
            f_hp0<=0;f_hp1<=0;f_t<=0;f_mv<=0;f_mw<=0;f_mp0<=0;f_mp1<=0;f_sp<=0;f_mk<=0;f_ms<=0;
            f_cd0<=0;f_cd1<=0;f_av0<=0;f_av1<=0;f_cost<=0;f_round<=0;f_idle<=0;
            f_scr<=0;f_sel<=0;f_mr<=0;f_busy<=0;f_valid<=0;f_empty<=0;
            f_cux<=0;f_cuy<=0;f_pred<=0;
            f_ds<=0;f_hearts<=0;f_score<=0;f_kills<=0;f_level<=0;f_bhp<=0;f_shf<=0;f_dsp<=0;f_msp<=0;
            f_boss<=0;f_dark<=0;f_shd<=0;f_dover<=0;f_dready<=0;f_prot<=0;f_ct<=0;f_hurt<=0;f_dmsg<=0;
            f_dkind<=0;f_curse<=0;f_cut<=0;f_spt<=0;f_px<=0;f_py<=0;f_cx<=0;f_cy<=0;f_curt<=0;f_mmon<=0;f_mv2<=0;
            f_dx<=0;f_frz<=0;f_boom<=0;f_ux<=0;
        end else if(latch)begin
            f_dx<=duel_x;f_ux<=ui_bus;
            f_ready<=game_ready;f_over<=game_over;f_winner<=winner;f_player<=player;
            f_hp0<=hp0;f_hp1<=hp1;f_mp0<=mp0;f_mp1<=mp1;f_cd0<=cd0;f_cd1<=cd1;f_av0<=avail0;f_av1<=avail1;
            f_cost<=cost;f_sh0<=shield0;f_sh1<=shield1;f_round<=round;
            f_kind<=anim_kind;f_sp<=anim_spell;f_c<=anim_caster;f_t<=anim_t;f_absorb<=anim_absorb;f_idle<=idle_t;
            f_mk<=msg_kind;f_ma<=msg_a;f_ms<=msg_spell;f_mv<=msg_v;f_mw<=msg_w;
            f_scr<=screen;f_sel<=menu_sel;f_cux<=cursor_x;f_cuy<=cursor_y;f_mr<=mouse_ready;f_busy<=cnn_busy;
            f_valid<=result_valid;f_empty<=empty;
            f_pred<=prediction;
            f_ds<=d_slots;f_hearts<=d_hearts;f_score<=d_score_bcd;f_kills<=d_kills;f_level<=d_level;f_boss<=d_boss;
            f_bhp<=d_boss_hp;f_dark<=d_dark;f_shd<=d_shielded;f_shf<=d_shf;f_prot<=d_prot;f_hurt<=d_hurt;
            f_dkind<=d_kind;f_dsp<=d_sp;f_spt<=d_sp_t;f_px<=d_px;f_py<=d_py;f_curse<=d_curse;f_curt<=d_curse_t;
            f_cx<=d_cx;f_cy<=d_cy;f_dmsg<=d_msg;f_msp<=d_msg_sp;f_mmon<=d_msg_mon;f_mv2<=d_msg_v;f_dover<=d_over;
            f_dready<=d_ready;f_cut<=d_cut;f_ct<=d_cut_t;f_frz<=d_frz;f_boom<=d_boom;
        end
    end
    // v12: the settings / manual (SW7) are drawn instead of the screen below; the level select is drawn
    // like the start menu (scr_mc: parchment cards, footer), without the title artwork and the icons
    wire scr_set=f_set;
    wire scr_menu=(f_scr==3'd0)&&!f_set,scr_duel=(f_scr==3'd1)&&!f_set,scr_prac=(f_scr==3'd2)&&!f_set,
         scr_def=(f_scr==3'd3)&&!f_set,scr_lvl=(f_scr==3'd4)&&!f_set,scr_mc=scr_menu||scr_lvl;
    // static page of the painter (ui_pages.py): manual 0..5, settings 6 / 7 / 8, level select 9..11
    wire [3:0] f_page=f_set?(f_set_man?{1'b0,f_set_pg}:f_set_in?4'd7+{3'd0,f_set_sel}:4'd6):4'd9+{2'd0,f_sel};
    wire scr_pg=scr_set||scr_lvl;

    // ---- Dark Arts Defence: monster tables (defence_art.py / defence_model.py) and slot fields
    function [5:0] dw;  input [2:0] t; case(t)3'd0:dw=47;3'd1:dw=58;3'd2:dw=44;3'd3:dw=36;3'd4:dw=36;3'd5:dw=26;default:dw=46;endcase endfunction
    function [6:0] dh;  input [2:0] t; case(t)3'd0:dh=34;3'd1:dh=32;3'd2:dh=29;3'd3:dh=34;3'd4:dh=33;3'd5:dh=12;default:dh=64;endcase endfunction
    function [13:0] dbase;input [2:0] t; case(t)3'd0:dbase=0;3'd1:dbase=1598;3'd2:dbase=3454;3'd3:dbase=4730;3'd4:dbase=5954;
        3'd5:dbase=7142;default:dbase=7454;endcase endfunction
    function [3:0] dweak;input [2:0] t; case(t)3'd0,3'd1:dweak=1;3'd2:dweak=2;3'd3:dweak=8;3'd4:dweak=9;3'd5:dweak=3;default:dweak=7;endcase endfunction
    function [3:0] dmaxhp;input [2:0] t; case(t)3'd0:dmaxhp=2;3'd1:dmaxhp=3;3'd2:dmaxhp=2;3'd3:dmaxhp=3;3'd6:dmaxhp=12;default:dmaxhp=1;endcase endfunction
    function [3:0] dpid;input [3:0] s; case(s)4'd1:dpid=4'd12;4'd2:dpid=4'd2;4'd3:dpid=4'd6;4'd7:dpid=4'd13;default:dpid=4'd8;endcase endfunction
    wire [7:0] s_act,s_flip;wire [2:0] s_typ[0:7];wire [9:0] s_x[0:7];wire signed [10:0] s_y[0:7];
    wire [3:0] s_hp[0:7],s_fx[0:7];wire [1:0] s_st[0:7];wire [4:0] s_t[0:7];
    genvar gi;
    generate for(gi=0;gi<8;gi=gi+1)begin:slot_f
        assign s_act[gi]=f_ds[40*gi];assign s_typ[gi]=f_ds[40*gi+1+:3];assign s_x[gi]=f_ds[40*gi+4+:10];
        assign s_y[gi]={f_ds[40*gi+23],f_ds[40*gi+14+:10]};assign s_hp[gi]=f_ds[40*gi+24+:4];
        assign s_st[gi]=f_ds[40*gi+28+:2];assign s_t[gi]=f_ds[40*gi+30+:5];assign s_fx[gi]=f_ds[40*gi+35+:4];
        assign s_flip[gi]=f_ds[40*gi+39];
    end endgenerate

    // =====================================================================
    // Per-frame derived values (derive() in the model)
    // =====================================================================
    function [6:0] impact_t;input [3:0] s;
        case(s)4'd0:impact_t=7'd28;4'd4:impact_t=7'd24;4'd5:impact_t=7'd40;4'd7:impact_t=7'd28;4'd8:impact_t=7'd48;
            default:impact_t=7'd44;endcase
    endfunction
    function [6:0] pose_t;input [3:0] s;
        case(s)4'd0:pose_t=7'd36;4'd5:pose_t=7'd48;4'd7:pose_t=7'd56;4'd9:pose_t=7'd52;default:pose_t=7'd32;endcase
    endfunction
    function [9:0] bobbed;   // y + breathing / bobbing offset of phase p (0, -1, -2, -1)
        input [9:0] y0;input [1:0] p;
        case(p)2'd0:bobbed=y0;2'd2:bobbed=y0-10'd2;default:bobbed=y0-10'd1;endcase
    endfunction
    wire [1:0] ph=f_idle[6:5];
    wire vic=~f_c;                                     // the other player (victim of an attack)
    wire [6:0] imp=impact_t(f_sp);
    wire [6:0] tm=f_t-imp;
    wire after=(f_t>=imp);
    wire atk=(f_sp==4'd1)||(f_sp==4'd2)||(f_sp==4'd3)||(f_sp==4'd4)||(f_sp==4'd6)||(f_sp==4'd7)||(f_sp==4'd8);
    wire [1:0] fcls=(f_sp==4'd4)?2'd0:(f_sp==4'd7)?2'd1:(f_sp==4'd8)?2'd3:2'd2;
    reg [19:0] fl_q;
    always @(posedge clk)fl_q<=flight[{f_c,fcls,f_t}];
    reg signed [3:0] n_shk,n_dx0,n_dx1;reg n_flash,n_hide0,n_hide1,n_shfl0,n_shfl1;reg [7:0] n_sink0,n_sink1;
    reg [2:0] n_ti0,n_ti1;
    reg n_fe,n_frev,n_frot;reg [1:0] n_fk;reg [3:0] n_fid;reg [9:0] n_fcx,n_fcy;reg [5:0] n_frad;reg [6:0] n_ft;
    // Dark Arts Defence: boss centre (shield ring, victory burst)
    wire [9:0] boss_cx=s_x[7]+10'd46;wire [9:0] boss_cy=s_y[7][9:0]+10'd64;
    always @*begin
        n_shk=0;n_dx0=0;n_dx1=0;n_flash=0;n_hide0=0;n_hide1=0;n_shfl0=0;n_shfl1=0;n_sink0=0;n_sink1=0;n_ti0=0;n_ti1=0;
        n_fe=0;n_frev=0;n_frot=0;n_fk=FK_AURA;n_fid=0;n_fcx=0;n_fcy=0;n_frad=0;n_ft=0;
        if(scr_def)begin   // derive_defence() in the model
            if(f_hurt>5'd12)n_shk=f_hurt[1]?4'sd3:-4'sd3;
            else if(f_dkind==2'd1&&f_dsp==4'd8&&f_spt>=6'd16&&f_spt<6'd32)n_shk=f_spt[1]?4'sd4:-4'sd4;
            else if(f_boom>=5'd12)n_shk=f_boom[1]?4'sd4:-4'sd4;                  // Destroy all: shake
            n_flash=(f_cut==2'd2&&((f_ct>=8'd8&&f_ct<8'd12)||(f_ct>=8'd20&&f_ct<8'd24)||(f_ct>=8'd64&&f_ct<8'd68)))||
                    (f_cut==2'd3&&f_ct<8'd6)||(f_boom>=5'd16);                       // Destroy all: flash
            n_shfl0=(f_shf!=4'd0);n_shfl1=(f_prot>=8'd172);
            if(f_cut==2'd3&&f_ct<8'd52)begin                                   // victory burst on the boss
                n_fe=1;n_fk=FK_IMPACT;n_fid=4'd8;n_fcx=boss_cx;n_fcy=boss_cy;n_frad=6'd10+f_ct[5:0];n_ft=f_ct[6:0];
            end else if(f_dkind==2'd1&&(f_dsp==4'd1||f_dsp==4'd2||f_dsp==4'd3||f_dsp==4'd7||f_dsp==4'd8))begin
                n_fcx=f_px;n_fcy=f_py;n_fid=dpid(f_dsp);n_ft={1'b0,f_spt};
                if(f_spt<6'd16)begin n_fe=1;n_fk=FK_PROJ;n_frev=1;n_frot=1; end            // bolt flying up
                else if(f_spt<6'd42)begin n_fe=1;n_fk=FK_IMPACT;n_frad=6'd10+{f_spt[4:0]-5'd16,1'b0}; end
            end else if(f_dkind==2'd2&&f_spt<6'd24)begin                         // grey puff at the wand
                n_fe=1;n_fk=FK_IMPACT;n_fid=FX_FIZZLE;n_fcx=10'd300;n_fcy=10'd330;n_frad=6'd4+f_spt;n_ft={1'b0,f_spt};
            end
        end
        if(scr_duel)begin
            if(f_over && (f_winner==2'd1 || f_winner==2'd2))begin       // victory: gold aura, loser gone
                if(f_winner==2'd2)n_hide0=1;else n_hide1=1;
                n_fe=1;n_fk=FK_AURA;n_fid=FX_VICTORY;n_ft=f_idle[6:0];
                n_fcx=(f_winner==2'd2)?10'd510:10'd128;n_fcy=(f_winner==2'd2)?10'd122:10'd224;
            end
            case(f_kind)
                A_SPELL:begin
                    if(f_t<pose_t(f_sp))begin if(f_c)n_dx1=-4'sd4;else n_dx0=4'sd6;end           // casting lean
                    if(atk && after && tm<7'd16)begin                                         // hurt: recoil, blink
                        if(vic)n_dx1=4'sd4;else n_dx0=-4'sd6;
                        if(f_sp!=4'd3 && tm[1])begin if(vic)n_hide1=1;else n_hide0=1;end
                    end
                    if(atk && f_absorb && after && tm<7'd8)begin if(vic)n_shfl1=1;else n_shfl0=1;end
                    if(f_sp==4'd0 || f_sp==4'd5 || f_sp==4'd9)begin                           // aura on the caster
                        n_fe=1;n_fk=FK_AURA;n_fid=f_sp;n_ft=f_t;
                        n_fcx=f_c?10'd510:10'd128;n_fcy=f_c?10'd122:10'd224;
                    end else if(!after)begin                                                  // projectile in flight
                        n_fe=1;n_fk=FK_PROJ;n_fid=f_sp;n_ft=f_t;n_frev=f_c;n_fcx=fl_q[19:10];n_fcy=fl_q[9:0];
                    end else if(tm<7'd26)begin                                                // impact burst
                        n_fe=1;n_fk=FK_IMPACT;n_fid=f_sp;n_ft=f_t;n_frad=6'd10+{tm[4:0],1'b0};
                        n_fcx=vic?10'd508:10'd130;n_fcy=vic?10'd114:10'd214;
                    end
                    if(f_sp==4'd3 && after)begin if(vic)n_ti1=3'd1;else n_ti0=3'd1;end      // frozen
                    if(f_sp==4'd6 && after)begin if(vic)n_ti1=3'd2;else n_ti0=3'd2;end      // hexed
                    if(f_sp==4'd5 && after && tm<7'd16)begin if(f_c)n_ti1=3'd3;else n_ti0=3'd3;end
                    if(f_sp==4'd9 && after && tm<7'd16)begin if(f_c)n_ti1=3'd4;else n_ti0=3'd4;end
                    if(f_sp==4'd4 && ((f_t>=7'd12 && f_t<7'd16) || (f_t>=7'd24 && f_t<7'd28)))n_flash=1;
                    if(f_mgrade==2'd3 && f_t<7'd4)n_flash=1;                                   // v12: PERFECT
                    if(f_sp==4'd8 && after && tm<7'd24)n_shk=f_t[1]?4'sd4:-4'sd4;
                    if(f_sp==4'd0 && after && tm<7'd8)begin if(f_c)n_shfl1=1;else n_shfl0=1;end
                end
                A_FIZZLE:begin
                    if(f_t<7'd16)begin if(f_c)n_dx1=-4'sd4;else n_dx0=4'sd6;end
                    if(f_t>=7'd12 && f_t<7'd36)begin                                          // grey puff at the wand
                        n_fe=1;n_fk=FK_IMPACT;n_fid=FX_FIZZLE;n_ft=f_t;n_frad=6'd4+(f_t[5:0]-6'd12);
                        n_fcx=f_c?10'd472:10'd180;n_fcy=f_c?10'd108:10'd206;
                    end
                end
                A_KO:begin if(f_c)n_sink1={1'b0,f_t}+{f_t,1'b0};else n_sink0={f_t,1'b0}+{f_t,1'b0}; end
                default:;
            endcase
        end
    end
    reg signed [3:0] d_shk;reg d_flash,d_hide0,d_hide1,d_shon0,d_shon1,d_shfl0,d_shfl1,d_glow,d_fire;
    reg [9:0] d_p1x,d_p1y,d_p2x,d_p2y,d_by0,d_by1;reg [2:0] d_ti0,d_ti1;reg [1:0] d_scene;reg [13:0] d_sbase;
    reg d_fe,d_frev,d_frot;reg [1:0] d_fk;reg [3:0] d_fid;reg [9:0] d_fcx,d_fcy;reg [5:0] d_frad;reg [6:0] d_ft;
    reg [9:0] d_s0cx,d_s0cy,d_s1cx,d_s1cy;reg [11:0] d_s0ring;reg d_dk,d_curs,d_def;reg [9:0] d_clip2;
    reg d_ice;                           // Freeze: icy tint on every monster that is not dissolving
    // defence: banner (x4 letters), curse orb, Patronum wave, vignette, per-slot boxes
    reg [3:0] d_bid;reg [9:0] d_bx0,d_bx1;reg d_orb;reg [9:0] d_ocx,d_ocy;reg [4:0] d_orad;reg [2:0] d_ot;
    reg d_wave;reg signed [10:0] d_wy;reg [3:0] d_wt;reg d_vig,d_bossbar;reg [3:0] d_bhp;
    reg [7:0] d_sv,d_bv,d_flp,d_danger;reg [10:0] d_sx0[0:7],d_sx1[0:7],d_bxa[0:7],d_bxb[0:7];
    reg signed [10:0] d_sy0[0:7],d_sy1[0:7],d_bya[0:7],d_byb[0:7];reg [5:0] d_wm1[0:7];
    reg [6:0] d_bch[0:7];reg [3:0] d_bw[0:7];reg [4:0] d_bof[0:7],d_bxg[0:7];
    reg [7:0] d_fill0,d_fill1;reg [11:0] d_hpc0,d_hpc1;
    reg [9:0] d_cux,d_cuy;reg d_cur_en;reg [6:0] d_dch;reg [3:0] d_dcl;
    function [7:0] fill_w;input [6:0] hp;   // HP bar length: hp*144/100 = (hp*369)>>8
        reg [15:0] m;
        begin m={9'd0,hp}*16'd369;fill_w=m[15:8]; end
    endfunction
    always @(posedge clk)begin
        d_shk<=n_shk;d_flash<=n_flash;d_hide0<=n_hide0;d_hide1<=n_hide1;d_shfl0<=n_shfl0;d_shfl1<=n_shfl1;
        d_shon0<=(f_sh0&&scr_duel)||(f_shd&&scr_def);
        d_shon1<=(f_sh1&&scr_duel)||(scr_def&&f_prot!=8'd0&&(f_prot>=8'd60||f_prot[3]));d_ti0<=n_ti0;d_ti1<=n_ti1;
        d_s0cx<=scr_def?boss_cx:10'd128;d_s0cy<=scr_def?boss_cy:10'd224;
        d_s1cx<=scr_def?10'd320:10'd510;d_s1cy<=scr_def?10'd346:10'd122;
        d_s0ring<=scr_def?C_BRING:C_SHIELD_RING;d_dk<=scr_def&&f_dark;d_def<=scr_def;d_frot<=n_frot;
        d_clip2<=scr_def?10'd412:10'd188;d_curs<=scr_def;
        // character boxes (top-left): P1 112x176 at (72,136), P2 84x132 at (468,56); lean/recoil, breathing, sinking
        d_p1x<=10'd72+{{6{n_dx0[3]}},n_dx0};d_p1y<=bobbed(10'd136,ph)+{2'd0,n_sink0};
        d_p2x<=scr_def?10'd278:10'd468+{{6{n_dx1[3]}},n_dx1};
        d_p2y<=scr_def?bobbed(10'd280,ph):bobbed(10'd56,ph+2'd2)+{2'd0,n_sink1};
        d_by0<=bobbed(10'd244,ph);d_by1<=bobbed(10'd252,ph+2'd1);                       // menu boats
        d_glow<=scr_duel&&f_idle[5];d_fire<=scr_prac&&f_idle[4];
        d_scene<=(scr_mc||scr_def||scr_set)?2'd0:scr_duel?2'd1:2'd2;
        d_sbase<=(scr_mc||scr_def||scr_set)?14'd0:scr_duel?14'd4800:14'd9600;
        d_fe<=n_fe;d_frev<=n_frev;d_fk<=n_fk;d_fid<=n_fid;d_fcx<=n_fcx;d_fcy<=n_fcy;d_frad<=n_frad;d_ft<=n_ft;
        d_fill0<=fill_w(f_hp0);d_fill1<=fill_w(f_hp1);
        d_hpc0<=({f_hp0,1'b0}>8'd100)?C_HP_GOOD:(({f_hp0,2'b0}+f_hp0)>9'd100)?C_HP_MID:C_HP_LOW;
        d_hpc1<=({f_hp1,1'b0}>8'd100)?C_HP_GOOD:(({f_hp1,2'b0}+f_hp1)>9'd100)?C_HP_MID:C_HP_LOW;
        // rune practice: cursor centre, big result digit ('-' without a result) and its colour
        // cursor: practice canvas (6 px per half cell) or the defence rune preview (1.5 px per half cell)
        d_cux<=scr_def?10'd542+((({4'd0,f_cux}<<1)+{4'd0,f_cux})>>1):10'd44+{2'd0,f_cux,2'b0}+{3'd0,f_cux,1'b0};
        d_cuy<=scr_def?10'd326+((({4'd0,f_cuy}<<1)+{4'd0,f_cuy})>>1):10'd76+{2'd0,f_cuy,2'b0}+{3'd0,f_cuy,1'b0};
        d_cur_en<=f_mr;
        // defence banner: 1 DEFEND THE CASTLE, 2 DARK WIZARD!, 3 VICTORY!, 4 GAME OVER (centred, 32 px letters)
        // v12: in the duel the grade of the cast (5 PERFECT!, 6 EXCELLENT!, 7 GOOD, 8 FAIL) while its animation
        // plays (FAIL: its fizzle); a won Defence level ends with VICTORY! (3) instead of GAME OVER (4)
        d_bid<=scr_duel?(((f_kind==A_SPELL)&&(f_t<7'd72))?4'd8-{2'd0,f_mgrade}:((f_kind==A_FIZZLE)&&(f_mk==4'd9))?4'd8:4'd0)   /* 9 = M_FAIL */:
               !scr_def?4'd0:f_dover?(f_won?4'd3:4'd4):(f_cut==2'd1)?4'd1:(f_cut==2'd2&&f_ct>=8'd40)?4'd2:(f_cut==2'd3&&f_ct>=8'd30)?4'd3:4'd0;
        d_bx0<=scr_duel?(((f_kind==A_SPELL)&&(f_t<7'd72))?((f_mgrade==2'd3)?10'd192:(f_mgrade==2'd2)?10'd160:10'd256):10'd256):
               (f_dover&&!f_won)?10'd176:(f_cut==2'd1)?10'd48:(f_cut==2'd2)?10'd128:10'd192;
        d_bx1<=scr_duel?(((f_kind==A_SPELL)&&(f_t<7'd72))?((f_mgrade==2'd3)?10'd448:(f_mgrade==2'd2)?10'd480:10'd384):10'd384):
               (f_dover&&!f_won)?10'd464:(f_cut==2'd1)?10'd592:(f_cut==2'd2)?10'd512:10'd448;
        d_orb<=scr_def&&(f_curse==2'd1||f_curse==2'd2);d_ocx<=f_cx;d_ocy<=f_cy;d_ot<=f_curt[2:0];
        d_orad<=(f_curse==2'd1)?5'd2+{1'b0,f_curt[6:3]}:5'd8;
        d_wave<=scr_def&&f_dkind==2'd1&&f_dsp==4'd9&&f_spt<6'd18;
        d_wy<=11'sd412-$signed({2'b00,f_spt,4'd0})-$signed({3'b000,f_spt,3'd0});d_wt<=f_spt[3:0];
        d_vig<=scr_def&&f_hurt!=5'd0&&f_hurt[2];d_bossbar<=scr_def&&f_boss;d_bhp<=f_bhp;d_ice<=scr_def&&f_frz;
        d_dch<=f_valid?7'd48+{3'd0,f_pred}:7'd45;d_dcl<=f_valid?T_GOOD:T_DIGIT_DIM;
    end

    // start menu animation, once per frame: glow reach 3..10 (breathing), star sizes 0..3 (twinkle)
    wire [4:0] m_pulse=f_idle[5]?5'd31-f_idle[4:0]:f_idle[4:0];
    reg [3:0] d_reach;reg [1:0] d_ssz[0:7];reg d_ibob;
    integer si_;reg [3:0] sph;
    always @(posedge clk)begin
        d_reach<=4'd3+{1'b0,m_pulse[4:2]};d_ibob<=f_idle[4];
        for(si_=0;si_<8;si_=si_+1)begin
            sph=f_idle[5:2]+si_*9;
            d_ssz[si_]<=sph[3]?(~sph[2:1]):sph[2:1];
        end
    end

    // defence: per-slot sprite box [sx0,sx1)x[sy0,sy1) (2x art pixels), badge box above it
    integer di;
    always @(posedge clk)for(di=0;di<8;di=di+1)begin
        d_sv[di]<=scr_def&&s_act[di];
        d_bv[di]<=scr_def&&s_act[di]&&s_st[di]!=2'd2;
        d_flp[di]<=s_flip[di];
        d_sx0[di]<={1'b0,s_x[di]};d_sx1[di]<={1'b0,s_x[di]}+{4'd0,dw(s_typ[di]),1'b0};
        d_sy0[di]<=s_y[di];d_sy1[di]<=s_y[di]+$signed({3'd0,dh(s_typ[di]),1'b0});
        d_bxa[di]<={1'b0,s_x[di]}+{5'd0,dw(s_typ[di])}-11'd11;d_bxb[di]<={1'b0,s_x[di]}+{5'd0,dw(s_typ[di])}+11'd11;
        d_bya[di]<=s_y[di]-11'sd30;d_byb[di]<=s_y[di]-11'sd2;
        d_wm1[di]<=dw(s_typ[di])-6'd1;
        d_bch[di]<=7'd48+{3'd0,dweak(s_typ[di])};          // badge digit, its width and (16-width)/2
        d_bw[di]<=fw[7'd48+{3'd0,dweak(s_typ[di])}];
        d_bof[di]<=(5'd16-{1'b0,fw[7'd48+{3'd0,dweak(s_typ[di])}]})>>1;
        d_bxg[di]<=s_x[di][4:0]+dw(s_typ[di])-6'd8;     // = d_bxa[4:0]+3 (glyph column 0)
        d_danger[di]<=(s_y[di]+$signed({3'd0,dh(s_typ[di]),1'b0}))>=11'sd340;
    end

    // =====================================================================
    // Text painter: rewrites the character map after every sample. UI v3: 30 rows x 64 slots; a slot
    // is {anchor valid, anchor x[9:0], colour[3:0], char[6:0]}: the first character of an anchored
    // string carries the pixel x where its text starts (the layout builder sets the row proportionally)
    // =====================================================================
    (* ram_style = "block" *) reg [21:0] tram[0:2047];   // address {row, slot}
    integer ti;
    initial for(ti=0;ti<2048;ti=ti+1)tram[ti]=22'd0;
    reg tw_en;reg [10:0] tw_addr;reg [21:0] tw_data;
    always @(posedge clk)if(tw_en)tram[tw_addr]<=tw_data;

    localparam [2:0] K_SKIP=3'd0,K_STR=3'd1,K_NAME=3'd2,K_NUM=3'd3,K_PTAG=3'd4,K_DSTR=3'd5,K_SCORE=3'd6,K_HEART=3'd7;
    localparam [1:0] F_VAR=2'd0,F_W2=2'd1,F_W3=2'd2,F_Z2=2'd3;
    localparam [3:0] M_BEGIN=4'd0,M_CAST=4'd1,M_HIT=4'd2,M_HIT_SH=4'd3,M_HEAL=4'd4,M_MANA=4'd5,M_SHIELD=4'd6,
                     M_NO_MP=4'd7,M_COOL=4'd8,M_FAIL=4'd9,M_KO=4'd10,M_TIME=4'd11,M_DRAW=4'd12,
                     M_BURN=4'd13,M_POT_HP=4'd14,M_POT_MP=4'd15;
    // v11.1 duel strings (training/text_rom.py STR 80..108) and colours
    function [6:0] trait_str;input [3:0] s;    // " Static!" .. " Recoil!" for spells 1..8
        trait_str=7'd84+{3'd0,s};
    endfunction
    function [3:0] elem_clr;input [2:0] e;     // Fire red, Frost cyan, Storm yellow, Dark blue, Light white
        case(e)3'd1:elem_clr=4'd6;3'd2:elem_clr=4'd10;3'd3:elem_clr=4'd12;3'd4:elem_clr=4'd4;default:elem_clr=4'd0;endcase
    endfunction
    function [3:0] stat_clr;input [2:0] i;     // Burn, Chill, Static, Curse, Recoil
        case(i)3'd0:stat_clr=4'd6;3'd1:stat_clr=4'd10;3'd2:stat_clr=4'd12;3'd3:stat_clr=4'd4;default:stat_clr=4'd7;endcase
    endfunction
    function [63:0] name_text;input [3:0] s;
        case(s)
            4'd0:name_text="Shield";4'd1:name_text="Spark";4'd2:name_text="Fireball";4'd3:name_text="Frost";
            4'd4:name_text="Thunder";4'd5:name_text="Heal";4'd6:name_text="Hex";4'd7:name_text="Beam";
            4'd8:name_text="Meteor";default:name_text="Mana";
        endcase
    endfunction
    function [3:0] name_len;input [3:0] s;
        case(s)
            4'd0:name_len=6;4'd1:name_len=5;4'd2:name_len=8;4'd3:name_len=5;4'd4:name_len=7;4'd5:name_len=4;
            4'd6:name_len=3;4'd7:name_len=4;4'd8:name_len=6;default:name_len=4;
        endcase
    endfunction

    // Dark Arts Defence strings (defence_ops() / message_ops() in training/defence_render.py)
    function [5:0] dspell_id;input [3:0] d;
        case(d)
            4'd0:dspell_id=16;
            4'd1:dspell_id=13;
            4'd2:dspell_id=14;
            4'd3:dspell_id=45;
            4'd7:dspell_id=17;
            4'd8:dspell_id=18;
            4'd9:dspell_id=46;
            default:dspell_id=16;
        endcase
    endfunction
    function [5:0] dmon_id;input [2:0] m;
        case(m)
            3'd0:dmon_id=47;
            3'd1:dmon_id=48;
            3'd2:dmon_id=49;
            3'd3:dmon_id=50;
            3'd4:dmon_id=51;
            3'd5:dmon_id=52;
            3'd6:dmon_id=4;
            default:dmon_id=4;
        endcase
    endfunction

    // spells with a target on screen (legend highlight): weak digit of every live slot, Protego while a curse charges
    reg [9:0] d_pres;integer pi_;
    always @*begin
        d_pres=10'd0;
        for(pi_=0;pi_<8;pi_=pi_+1)if(s_act[pi_]&&s_st[pi_]!=2'd2)d_pres[dweak(s_typ[pi_])]=1'b1;
        d_pres[0]=(f_curse==2'd1);
    end
    // Text ROM: every string of the screens, tightly packed (training/text_rom.py), 8K x 7 (two RAMB36).
    // A string is text_rom[off(id)+i]; the painter reads it one character ahead (one char per clock).
    // v12: the strings of the static pages (manual, settings, level select) follow the op strings.
    (* rom_style = "block" *) reg [6:0] text_rom[0:8191];
    initial $readmemh({MEM_DIR,"text_rom.mem"},text_rom);
    // v12 page ROM (training/ui_pages.py via text_rom.py): 16 pages x 64 ops, one op =
    // {len[5:0], text ROM offset[12:0], colour[3:0], pixel x[9:0], slot[5:0], row[4:0]} (len 0 = no op).
    // A static page needs no op logic at all: the painter reads its op from here instead of the op tables.
    (* rom_style = "block" *) reg [43:0] pg_rom[0:1023];
    initial $readmemh({MEM_DIR,"pg_rom.mem"},pg_rom);
    function [12:0] str_off;input [6:0] id;
        case(id)
            7'd0:str_off=13'd0;
            7'd1:str_off=13'd24;
            7'd2:str_off=13'd30;
            7'd3:str_off=13'd33;
            7'd4:str_off=13'd35;
            7'd5:str_off=13'd37;
            7'd6:str_off=13'd53;
            7'd7:str_off=13'd67;
            7'd8:str_off=13'd74;
            7'd9:str_off=13'd75;
            7'd10:str_off=13'd82;
            7'd11:str_off=13'd85;
            7'd12:str_off=13'd92;
            7'd13:str_off=13'd100;
            7'd14:str_off=13'd114;
            7'd15:str_off=13'd116;
            7'd16:str_off=13'd124;
            7'd17:str_off=13'd134;
            7'd18:str_off=13'd138;
            7'd19:str_off=13'd147;
            7'd20:str_off=13'd151;
            7'd21:str_off=13'd167;
            7'd22:str_off=13'd181;
            7'd23:str_off=13'd198;
            7'd24:str_off=13'd215;
            7'd25:str_off=13'd228;
            7'd26:str_off=13'd243;
            7'd27:str_off=13'd260;
            7'd28:str_off=13'd272;
            7'd29:str_off=13'd284;
            7'd30:str_off=13'd307;
            7'd31:str_off=13'd331;
            7'd32:str_off=13'd341;
            7'd33:str_off=13'd343;
            7'd34:str_off=13'd344;
            7'd35:str_off=13'd355;
            7'd36:str_off=13'd382;
            7'd37:str_off=13'd395;
            7'd38:str_off=13'd418;
            7'd39:str_off=13'd449;
            7'd40:str_off=13'd477;
            7'd41:str_off=13'd483;
            7'd42:str_off=13'd493;
            7'd43:str_off=13'd505;
            7'd44:str_off=13'd535;
            7'd45:str_off=13'd535;
            7'd46:str_off=13'd545;
            7'd47:str_off=13'd557;
            7'd48:str_off=13'd563;
            7'd49:str_off=13'd563;
            7'd50:str_off=13'd563;
            7'd51:str_off=13'd563;
            7'd52:str_off=13'd563;
            7'd53:str_off=13'd563;
            7'd54:str_off=13'd571;
            7'd55:str_off=13'd579;
            7'd56:str_off=13'd588;
            7'd57:str_off=13'd627;
            7'd58:str_off=13'd652;
            7'd59:str_off=13'd669;
            7'd60:str_off=13'd700;
            7'd61:str_off=13'd716;
            7'd62:str_off=13'd734;
            7'd63:str_off=13'd750;
            7'd64:str_off=13'd768;
            7'd65:str_off=13'd786;
            7'd66:str_off=13'd803;
            7'd67:str_off=13'd820;
            7'd68:str_off=13'd839;
            7'd69:str_off=13'd856;
            7'd70:str_off=13'd870;
            7'd71:str_off=13'd875;
            7'd72:str_off=13'd881;
            7'd73:str_off=13'd886;
            7'd74:str_off=13'd891;
            7'd75:str_off=13'd897;
            7'd76:str_off=13'd901;
            7'd77:str_off=13'd905;
            7'd78:str_off=13'd909;
            7'd79:str_off=13'd912;
            7'd80:str_off=13'd920;
            7'd81:str_off=13'd922;
            7'd82:str_off=13'd924;
            7'd83:str_off=13'd931;
            7'd84:str_off=13'd942;
            7'd85:str_off=13'd952;
            7'd86:str_off=13'd960;
            7'd87:str_off=13'd966;
            7'd88:str_off=13'd973;
            7'd89:str_off=13'd981;
            7'd90:str_off=13'd991;
            7'd91:str_off=13'd998;
            7'd92:str_off=13'd1004;
            7'd93:str_off=13'd1012;
            7'd94:str_off=13'd1024;
            7'd95:str_off=13'd1037;
            7'd96:str_off=13'd1041;
            7'd97:str_off=13'd1046;
            7'd98:str_off=13'd1051;
            7'd99:str_off=13'd1055;
            7'd100:str_off=13'd1060;
            7'd101:str_off=13'd1065;
            7'd102:str_off=13'd1071;
            7'd103:str_off=13'd1078;
            7'd104:str_off=13'd1084;
            7'd105:str_off=13'd1091;
            7'd106:str_off=13'd1095;
            7'd107:str_off=13'd1099;
            7'd108:str_off=13'd1124;
            7'd109:str_off=13'd1146;
            7'd110:str_off=13'd1156;
            7'd111:str_off=13'd1168;
            7'd112:str_off=13'd1175;
            7'd113:str_off=13'd1182;
            7'd114:str_off=13'd1197;
            7'd115:str_off=13'd1208;
            7'd116:str_off=13'd1238;
            7'd117:str_off=13'd1270;
            7'd118:str_off=13'd1292;
            7'd119:str_off=13'd1314;
            7'd120:str_off=13'd1335;
            7'd121:str_off=13'd1357;
            7'd122:str_off=13'd1364;
            7'd123:str_off=13'd1371;
            7'd124:str_off=13'd1378;
            7'd125:str_off=13'd1385;
            7'd126:str_off=13'd1386;
            7'd127:str_off=13'd1393;
            default:str_off=13'd0;
        endcase
    endfunction
    function [5:0] str_len;input [6:0] id;
        case(id)
            7'd0:str_len=24;
            7'd1:str_len=6;
            7'd2:str_len=3;
            7'd3:str_len=2;
            7'd4:str_len=2;
            7'd5:str_len=16;
            7'd6:str_len=14;
            7'd7:str_len=7;
            7'd8:str_len=1;
            7'd9:str_len=7;
            7'd10:str_len=3;
            7'd11:str_len=7;
            7'd12:str_len=8;
            7'd13:str_len=14;
            7'd14:str_len=2;
            7'd15:str_len=8;
            7'd16:str_len=10;
            7'd17:str_len=4;
            7'd18:str_len=9;
            7'd19:str_len=4;
            7'd20:str_len=16;
            7'd21:str_len=14;
            7'd22:str_len=17;
            7'd23:str_len=17;
            7'd24:str_len=13;
            7'd25:str_len=15;
            7'd26:str_len=17;
            7'd27:str_len=12;
            7'd28:str_len=12;
            7'd29:str_len=23;
            7'd30:str_len=24;
            7'd31:str_len=10;
            7'd32:str_len=2;
            7'd33:str_len=1;
            7'd34:str_len=11;
            7'd35:str_len=27;
            7'd36:str_len=13;
            7'd37:str_len=23;
            7'd38:str_len=31;
            7'd39:str_len=28;
            7'd40:str_len=6;
            7'd41:str_len=10;
            7'd42:str_len=12;
            7'd43:str_len=30;
            7'd44:str_len=0;
            7'd45:str_len=10;
            7'd46:str_len=12;
            7'd47:str_len=6;
            7'd48:str_len=0;
            7'd49:str_len=0;
            7'd50:str_len=0;
            7'd51:str_len=0;
            7'd52:str_len=0;
            7'd53:str_len=8;
            7'd54:str_len=8;
            7'd55:str_len=9;
            7'd56:str_len=39;
            7'd57:str_len=25;
            7'd58:str_len=17;
            7'd59:str_len=31;
            7'd60:str_len=16;
            7'd61:str_len=18;
            7'd62:str_len=16;
            7'd63:str_len=18;
            7'd64:str_len=18;
            7'd65:str_len=17;
            7'd66:str_len=17;
            7'd67:str_len=19;
            7'd68:str_len=17;
            7'd69:str_len=14;
            7'd70:str_len=5;
            7'd71:str_len=6;
            7'd72:str_len=5;
            7'd73:str_len=5;
            7'd74:str_len=6;
            7'd75:str_len=4;
            7'd76:str_len=4;
            7'd77:str_len=4;
            7'd78:str_len=3;
            7'd79:str_len=8;
            7'd80:str_len=2;
            7'd81:str_len=2;
            7'd82:str_len=7;
            7'd83:str_len=11;
            7'd84:str_len=10;
            7'd85:str_len=8;
            7'd86:str_len=6;
            7'd87:str_len=7;
            7'd88:str_len=8;
            7'd89:str_len=10;
            7'd90:str_len=7;
            7'd91:str_len=6;
            7'd92:str_len=8;
            7'd93:str_len=12;
            7'd94:str_len=13;
            7'd95:str_len=4;
            7'd96:str_len=5;
            7'd97:str_len=5;
            7'd98:str_len=4;
            7'd99:str_len=5;
            7'd100:str_len=5;
            7'd101:str_len=6;
            7'd102:str_len=7;
            7'd103:str_len=6;
            7'd104:str_len=7;
            7'd105:str_len=4;
            7'd106:str_len=4;
            7'd107:str_len=25;
            7'd108:str_len=22;
            7'd109:str_len=10;
            7'd110:str_len=12;
            7'd111:str_len=7;
            7'd112:str_len=7;
            7'd113:str_len=15;
            7'd114:str_len=11;
            7'd115:str_len=30;
            7'd116:str_len=32;
            7'd117:str_len=22;
            7'd118:str_len=22;
            7'd119:str_len=21;
            7'd120:str_len=22;
            7'd121:str_len=7;
            7'd122:str_len=7;
            7'd123:str_len=7;
            7'd124:str_len=7;
            7'd125:str_len=1;
            7'd126:str_len=7;
            7'd127:str_len=2;
            default:str_len=1;
        endcase
    endfunction
    function [12:0] dstr_off;input [5:0] id;
        case(id)
            6'd0:dstr_off=13'd1395;
            6'd1:dstr_off=13'd1412;
            6'd2:dstr_off=13'd1418;
            6'd3:dstr_off=13'd1424;
            6'd4:dstr_off=13'd1430;
            6'd5:dstr_off=13'd1441;
            6'd6:dstr_off=13'd1447;
            6'd7:dstr_off=13'd1448;
            6'd8:dstr_off=13'd1452;
            6'd9:dstr_off=13'd1497;
            6'd10:dstr_off=13'd1504;
            6'd11:dstr_off=13'd1539;
            6'd12:dstr_off=13'd1574;
            6'd13:dstr_off=13'd1584;
            6'd14:dstr_off=13'd1591;
            6'd15:dstr_off=13'd1599;
            6'd16:dstr_off=13'd1605;
            6'd17:dstr_off=13'd1612;
            6'd18:dstr_off=13'd1624;
            6'd19:dstr_off=13'd1632;
            6'd20:dstr_off=13'd1640;
            6'd21:dstr_off=13'd1679;
            6'd22:dstr_off=13'd1689;
            6'd23:dstr_off=13'd1690;
            6'd24:dstr_off=13'd1702;
            6'd25:dstr_off=13'd1703;
            6'd26:dstr_off=13'd1717;
            6'd27:dstr_off=13'd1722;
            6'd28:dstr_off=13'd1745;
            6'd29:dstr_off=13'd1774;
            6'd30:dstr_off=13'd1793;
            6'd31:dstr_off=13'd1797;
            6'd32:dstr_off=13'd1815;
            6'd33:dstr_off=13'd1833;
            6'd34:dstr_off=13'd1855;
            6'd35:dstr_off=13'd1891;
            6'd36:dstr_off=13'd1925;
            6'd37:dstr_off=13'd1957;
            6'd38:dstr_off=13'd1984;
            6'd39:dstr_off=13'd2011;
            6'd40:dstr_off=13'd2040;
            6'd41:dstr_off=13'd2063;
            6'd42:dstr_off=13'd2097;
            6'd43:dstr_off=13'd2119;
            6'd44:dstr_off=13'd2125;
            6'd45:dstr_off=13'd2148;
            6'd46:dstr_off=13'd2163;
            6'd47:dstr_off=13'd2179;
            6'd48:dstr_off=13'd2184;
            6'd49:dstr_off=13'd2200;
            6'd50:dstr_off=13'd2211;
            6'd51:dstr_off=13'd2219;
            6'd52:dstr_off=13'd2227;
            6'd53:dstr_off=13'd2232;
            6'd54:dstr_off=13'd2265;
            6'd55:dstr_off=13'd2282;
            6'd56:dstr_off=13'd2302;
            6'd57:dstr_off=13'd2321;
            6'd58:dstr_off=13'd2336;
            6'd59:dstr_off=13'd2355;
            6'd60:dstr_off=13'd2365;
            default:dstr_off=13'd0;
        endcase
    endfunction
    function [5:0] dstr_len;input [5:0] id;
        case(id)
            6'd0:dstr_len=17;
            6'd1:dstr_len=6;
            6'd2:dstr_len=6;
            6'd3:dstr_len=6;
            6'd4:dstr_len=11;
            6'd5:dstr_len=6;
            6'd6:dstr_len=1;
            6'd7:dstr_len=4;
            6'd8:dstr_len=45;
            6'd9:dstr_len=7;
            6'd10:dstr_len=35;
            6'd11:dstr_len=35;
            6'd12:dstr_len=10;
            6'd13:dstr_len=7;
            6'd14:dstr_len=8;
            6'd15:dstr_len=6;
            6'd16:dstr_len=7;
            6'd17:dstr_len=12;
            6'd18:dstr_len=8;
            6'd19:dstr_len=8;
            6'd20:dstr_len=39;
            6'd21:dstr_len=10;
            6'd22:dstr_len=1;
            6'd23:dstr_len=12;
            6'd24:dstr_len=1;
            6'd25:dstr_len=14;
            6'd26:dstr_len=5;
            6'd27:dstr_len=23;
            6'd28:dstr_len=29;
            6'd29:dstr_len=19;
            6'd30:dstr_len=4;
            6'd31:dstr_len=18;
            6'd32:dstr_len=18;
            6'd33:dstr_len=22;
            6'd34:dstr_len=36;
            6'd35:dstr_len=34;
            6'd36:dstr_len=32;
            6'd37:dstr_len=27;
            6'd38:dstr_len=27;
            6'd39:dstr_len=29;
            6'd40:dstr_len=23;
            6'd41:dstr_len=34;
            6'd42:dstr_len=22;
            6'd43:dstr_len=6;
            6'd44:dstr_len=23;
            6'd45:dstr_len=15;
            6'd46:dstr_len=16;
            6'd47:dstr_len=5;
            6'd48:dstr_len=16;
            6'd49:dstr_len=11;
            6'd50:dstr_len=8;
            6'd51:dstr_len=8;
            6'd52:dstr_len=5;
            6'd53:dstr_len=33;
            6'd54:dstr_len=17;
            6'd55:dstr_len=20;
            6'd56:dstr_len=19;
            6'd57:dstr_len=15;
            6'd58:dstr_len=19;
            6'd59:dstr_len=10;
            6'd60:dstr_len=8;
            default:dstr_len=1;
        endcase
    endfunction

    // painter state
    localparam [2:0] PS_IDLE=3'd0,PS_CLEAR=3'd1,PS_FETCH=3'd2,PS_LEN=3'd3,PS_RUN=3'd4,PS_WAIT=3'd5;
    reg [2:0] ps;reg [10:0] p_clr;reg [6:0] p_op;reg [5:0] p_ci,p_len;
    reg [4:0] cur_row,w_row;reg [6:0] cur_col,w_col;
    reg [7:0] start_sr;
    // operation descriptor for p_op (text_ops() in the model)
    reg [2:0] o_kind;reg o_cont;reg [4:0] o_row;reg [5:0] o_col;reg [3:0] o_clr;reg [6:0] o_arg;reg [1:0] o_fmt;
    reg o_pxv;reg [9:0] o_px;     // optional pixel anchor (else 16*col)
    // v12 page op (read one clock ahead, in PS_WAIT); a page op prints its string as K_STR from the
    // offset / length in the op instead of str_off() / str_len()
    reg [43:0] pg_q;
    always @(posedge clk)pg_q<=pg_rom[{f_page,p_op[5:0]}];
    wire [5:0] pg_len=pg_q[43:38];wire [12:0] pg_off=pg_q[37:25];
    wire [3:0] m_slot=p_op[3:0];
    wire [3:0] me=p_op[6:3]-4'd4;                     // menu entry when p_op is 32..111
    wire [3:0] me_sp=(me==4'd9)?4'd0:me+4'd1;
    wire [4:0] me_row=(me<4'd5)?5'd25+{1'b0,me}:5'd20+{1'b0,me};
    wire [5:0] me_col=(me<4'd5)?6'd2:6'd21;
    wire [2:0] me_cd=f_player?f_cd1[me_sp*3+:3]:f_cd0[me_sp*3+:3];
    wire me_av=f_player?f_av1[me_sp]:f_av0[me_sp];
    wire [3:0] me_clr=f_over?T_DIM:(me_cd!=3'd0)?T_BAD:me_av?T_WHITE:T_DIM;
    wire [3:0] me_dclr=(me_clr==T_WHITE)?T_GOLD:me_clr;
    wire [3:0] pcl=f_player?T_P2:T_P1;
    wire mb=~f_ma;
    // v11.1 duel: colour of the second message line of burn / potion messages, similarity colour, which
    // messages show the similarity (successful casts), status / potion op of p_op 112..125
    wire [3:0] mclr=(f_mk==M_BURN)?T_BAD:(f_mk==M_POT_HP)?T_GOOD:T_CYAN;
    // v12 grade word (STR 109..112 = "  PERFECT " .. "  FAIL ") and colour; practice grade from the similarity
    function [1:0] grade_of;input [6:0] sim;
        grade_of=(sim>=7'd95)?2'd3:(sim>=7'd80)?2'd2:(sim>=7'd60)?2'd1:2'd0;
    endfunction
    function [3:0] grade_clr;input [1:0] g;
        case(g)2'd3:grade_clr=T_GOLD;2'd2:grade_clr=T_CYAN;2'd1:grade_clr=T_WHITE;default:grade_clr=T_BAD;endcase
    endfunction
    wire [1:0] pr_g=grade_of(f_rsim);
    // v12 drawing time left (ticks of 60 Hz): seconds and tenths, red in the last 2/3 s
    wire [1:0] dt_s=(f_drt>=7'd120)?2'd2:(f_drt>=7'd60)?2'd1:2'd0;
    wire [6:0] dt_r=f_drt-((dt_s==2'd2)?7'd120:(dt_s==2'd1)?7'd60:7'd0);
    wire [12:0] dt_m={6'd0,dt_r}*13'd43;
    wire [3:0] dt_t=dt_m[11:8];                          // dt_r/6 for dt_r < 60
    wire [3:0] dt_c=((f_dron&&f_drt<7'd40)||(!f_dron&&f_drt==7'd0))?T_BAD:T_GOLD;
    wire m_cast_ok=(f_mk==M_CAST)||(f_mk==M_HIT)||(f_mk==M_HIT_SH)||(f_mk==M_HEAL)||(f_mk==M_MANA)||(f_mk==M_SHIELD);
    wire [3:0] u_k=p_op[3:0]-4'd0;                       // p_op 112..127 -> 0..15
    wire u_p1=(u_k>=4'd5)&&(u_k<4'd10) || (u_k>=4'd12);    // P1 (row 17) or P2 (row 6)
    wire [2:0] u_i=(u_k<4'd5)?u_k[2:0]:(u_k<4'd10)?u_k[2:0]-3'd5:3'd0;
    wire [5:0] u_st=u_p1?f_st0:f_st1;
    wire [1:0] u_pc=u_k[0]?(u_k[1]?f_pot0[1:0]:f_pot1[1:0]):(u_k[1]?f_pot0[3:2]:f_pot1[3:2]);   // potions left
    wire u_on=(u_i==3'd0)?(u_st[1:0]!=2'd0):(u_i==3'd1)?u_st[2]:(u_i==3'd2)?u_st[4]:(u_i==3'd3)?u_st[5]:u_st[3];
    reg [5:0] u_col;
    always @*case(u_i)3'd0:u_col=6'd0;3'd1:u_col=6'd6;3'd2:u_col=6'd12;3'd3:u_col=6'd19;default:u_col=6'd25;endcase
    always @*begin
        o_kind=K_SKIP;o_cont=0;o_row=0;o_col=0;o_clr=T_WHITE;o_arg=0;o_fmt=F_VAR;o_pxv=0;o_px=0;
        if(scr_pg)begin
            // v12 static page: op p_op of page f_page (ops 64..127 unused)
            if(!p_op[6] && pg_len!=6'd0)begin
                o_kind=K_STR;o_row=pg_q[4:0];o_col=pg_q[10:5];o_pxv=1;o_px=pg_q[20:11];o_clr=pg_q[24:21];
            end
        end else if(scr_menu)begin
            // start menu (menu_ops() in the model, generated by training/ui_v3_tables.py): three parchment
            // cards (20 slots each; rows from the card top r0, the selected card lifted one row; centred
            // by pixel anchors), then the key-cap footer
            case(p_op)
                7'd0:begin o_kind=K_NUM;o_row=((f_sel==2'd0)?5'd6:5'd7)+5'd1;o_col=0;o_clr=(f_sel==2'd0)?T_GOLD:T_LABEL;o_arg=1;o_pxv=1;o_px=10'd36; end
                7'd1:begin o_kind=K_STR;o_row=((f_sel==2'd0)?5'd6:5'd7)+5'd7;o_col=0;o_clr=T_WHITE;o_arg=34;o_pxv=1;o_px=10'd66; end
                7'd2:begin o_kind=K_STR;o_row=((f_sel==2'd0)?5'd6:5'd7)+5'd9;o_col=0;o_clr=T_LABEL;o_arg=60;o_pxv=1;o_px=10'd45; end
                7'd3:begin o_kind=K_STR;o_row=((f_sel==2'd0)?5'd6:5'd7)+5'd10;o_col=0;o_clr=T_LABEL;o_arg=61;o_pxv=1;o_px=10'd42; end
                7'd4:begin o_kind=K_STR;o_row=((f_sel==2'd0)?5'd6:5'd7)+5'd11;o_col=0;o_clr=T_LABEL;o_arg=62;o_pxv=1;o_px=10'd59; end
                7'd5:if((f_sel==2'd0))begin o_kind=K_STR;o_row=((f_sel==2'd0)?5'd6:5'd7)+5'd13;o_col=0;o_clr=T_GOLD;o_arg=69;o_pxv=1;o_px=10'd49; end
                7'd6:begin o_kind=K_NUM;o_row=((f_sel==2'd1)?5'd6:5'd7)+5'd1;o_col=20;o_clr=(f_sel==2'd1)?T_GOLD:T_LABEL;o_arg=2;o_pxv=1;o_px=10'd244; end
                7'd7:begin o_kind=K_STR;o_row=((f_sel==2'd1)?5'd6:5'd7)+5'd7;o_col=20;o_clr=T_WHITE;o_arg=36;o_pxv=1;o_px=10'd268; end
                7'd8:begin o_kind=K_STR;o_row=((f_sel==2'd1)?5'd6:5'd7)+5'd9;o_col=20;o_clr=T_LABEL;o_arg=63;o_pxv=1;o_px=10'd247; end
                7'd9:begin o_kind=K_STR;o_row=((f_sel==2'd1)?5'd6:5'd7)+5'd10;o_col=20;o_clr=T_LABEL;o_arg=64;o_pxv=1;o_px=10'd244; end
                7'd10:begin o_kind=K_STR;o_row=((f_sel==2'd1)?5'd6:5'd7)+5'd11;o_col=20;o_clr=T_LABEL;o_arg=65;o_pxv=1;o_px=10'd251; end
                7'd11:if((f_sel==2'd1))begin o_kind=K_STR;o_row=((f_sel==2'd1)?5'd6:5'd7)+5'd13;o_col=20;o_clr=T_GOLD;o_arg=69;o_pxv=1;o_px=10'd257; end
                7'd12:begin o_kind=K_NUM;o_row=((f_sel==2'd2)?5'd6:5'd7)+5'd1;o_col=40;o_clr=(f_sel==2'd2)?T_GOLD:T_LABEL;o_arg=3;o_pxv=1;o_px=10'd452; end
                7'd13:begin o_kind=K_STR;o_row=((f_sel==2'd2)?5'd6:5'd7)+5'd7;o_col=40;o_clr=T_WHITE;o_arg=58;o_pxv=1;o_px=10'd460; end
                7'd14:begin o_kind=K_STR;o_row=((f_sel==2'd2)?5'd6:5'd7)+5'd9;o_col=40;o_clr=T_LABEL;o_arg=66;o_pxv=1;o_px=10'd464; end
                7'd15:begin o_kind=K_STR;o_row=((f_sel==2'd2)?5'd6:5'd7)+5'd10;o_col=40;o_clr=T_LABEL;o_arg=67;o_pxv=1;o_px=10'd453; end
                7'd16:begin o_kind=K_STR;o_row=((f_sel==2'd2)?5'd6:5'd7)+5'd11;o_col=40;o_clr=T_LABEL;o_arg=68;o_pxv=1;o_px=10'd463; end
                7'd17:if((f_sel==2'd2))begin o_kind=K_STR;o_row=((f_sel==2'd2)?5'd6:5'd7)+5'd13;o_col=40;o_clr=T_GOLD;o_arg=69;o_pxv=1;o_px=10'd465; end
                7'd18:begin o_kind=K_STR;o_row=5'd28;o_col=0;o_clr=T_GOLD;o_arg=70;o_pxv=1;o_px=10'd28; end
                7'd19:begin o_kind=K_STR;o_row=5'd28;o_col=5;o_clr=T_WHITE;o_arg=71;o_pxv=1;o_px=10'd89; end
                7'd20:begin o_kind=K_STR;o_row=5'd28;o_col=11;o_clr=T_GOLD;o_arg=72;o_pxv=1;o_px=10'd162; end
                7'd21:begin o_kind=K_STR;o_row=5'd28;o_col=16;o_clr=T_WHITE;o_arg=73;o_pxv=1;o_px=10'd213; end
                7'd22:begin o_kind=K_STR;o_row=5'd28;o_col=21;o_clr=T_GOLD;o_arg=74;o_pxv=1;o_px=10'd270; end
                7'd23:begin o_kind=K_STR;o_row=5'd28;o_col=27;o_clr=T_WHITE;o_arg=75;o_pxv=1;o_px=10'd339; end
                7'd24:begin o_kind=K_STR;o_row=5'd28;o_col=31;o_clr=T_GOLD;o_arg=76;o_pxv=1;o_px=10'd402; end
                7'd25:begin o_kind=K_STR;o_row=5'd28;o_col=35;o_clr=T_WHITE;o_arg=77;o_pxv=1;o_px=10'd451; end
                7'd26:begin o_kind=K_STR;o_row=5'd28;o_col=39;o_clr=T_GOLD;o_arg=78;o_pxv=1;o_px=10'd516; end
                7'd27:begin o_kind=K_STR;o_row=5'd28;o_col=42;o_clr=T_WHITE;o_arg=79;o_pxv=1;o_px=10'd561; end
                default:;
            endcase
        end else if(scr_prac)begin
            // rune practice (practice_ops() in the model)
            case(p_op)
                7'd0:begin o_kind=K_STR;o_row=1;o_col=2;o_clr=T_GOLD;o_arg=36;end
                7'd1:begin o_kind=K_STR;o_row=1;o_col=16;o_clr=T_LABEL;o_arg=37;end
                7'd2:begin o_kind=K_STR;o_row=4;o_col=25;o_clr=T_LABEL;o_arg=40;end
                7'd3:begin
                    o_kind=K_STR;o_row=13;o_col=25;
                    if(f_busy)begin o_clr=T_BUSY;o_arg=41;end
                    else if(f_empty)begin o_clr=T_WARN;o_arg=42;end
                    else if(f_valid)begin o_clr=T_GOOD;o_arg=45;end
                    else begin o_clr=T_IDLE;o_arg=46;end
                end
                7'd4:if(f_valid)begin o_kind=K_STR;o_row=14;o_col=25;o_clr=T_LABEL;o_arg=47;end
                7'd5:if(f_valid)begin o_kind=K_NAME;o_cont=1;o_clr=T_CYAN;o_arg={3'd0,f_pred};end
                7'd8:begin o_kind=K_STR;o_row=18;o_col=25;o_clr=f_mr?T_LABEL:T_WARN;o_arg=f_mr?7'd53:7'd54;end
                7'd9:begin o_kind=K_STR;o_row=19;o_col=25;o_clr=T_LABEL;o_arg=55;end
                7'd10:begin o_kind=K_STR;o_row=27;o_col=1;o_clr=T_HELP;o_arg=56;end
                7'd11:begin o_kind=K_STR;o_row=28;o_col=1;o_clr=T_HELP;o_arg=57;end
                // v12: similarity of this recognition and its grade (row 15)
                7'd12:if(f_valid)begin o_kind=K_STR;o_row=15;o_col=25;o_clr=T_LABEL;o_arg=114;end
                7'd13:if(f_valid)begin o_kind=K_NUM;o_cont=1;o_clr=T_WHITE;o_arg=f_rsim;end
                7'd14:if(f_valid)begin o_kind=K_STR;o_cont=1;o_clr=T_WHITE;o_arg=127;end
                7'd15:if(f_valid)begin o_kind=K_STR;o_cont=1;o_clr=grade_clr(pr_g);o_arg=7'd112-{5'd0,pr_g};end
                default:;
            endcase
        end else if(scr_def)begin
            // Dark Arts Defence (defence_ops() in training/defence_render.py)
            case(p_op)
                7'd0:begin o_kind=K_DSTR;o_row=0;o_col=1;o_clr=T_GOLD;o_arg=0; end
                7'd1:begin o_kind=K_DSTR;o_row=0;o_col=24;o_clr=T_LABEL;o_arg=1; end
                7'd2:begin o_kind=K_SCORE;o_cont=1;o_clr=T_WHITE; end
                7'd3:begin o_kind=K_DSTR;o_row=0;o_col=36;o_clr=T_LABEL;o_arg=2; end
                7'd4:begin o_kind=K_NUM;o_cont=1;o_clr=T_WHITE;o_arg={3'd0,f_level}; end
                7'd5:begin o_kind=K_DSTR;o_row=1;o_col=1;o_clr=T_LABEL;o_arg=3; end
                7'd6:begin o_kind=K_HEART;o_cont=1; end
                7'd7:if(f_boss)begin o_kind=K_DSTR;o_row=1;o_col=14;o_clr=T_BAD;o_arg=4; end else begin o_kind=K_DSTR;o_row=1;o_col=14;o_clr=T_LABEL;o_arg=5; end
                7'd8:if(!f_boss)begin o_kind=K_NUM;o_cont=1;o_clr=T_WHITE;o_arg={3'd0,f_kills};o_fmt=F_Z2; end
                7'd9:if(!f_boss)begin o_kind=K_DSTR;o_cont=1;o_clr=T_LABEL;o_arg=6; end
                // v12: kills goal of the level, one-time items still unused (SW0 Freeze, SW1 Bomb)
                7'd10:if(!f_boss)begin o_kind=K_NUM;o_cont=1;o_clr=T_WHITE;o_arg={3'd0,f_goal};o_fmt=F_Z2; end
                7'd11:begin o_kind=K_DSTR;o_row=1;o_col=26;o_pxv=1;o_px=10'd416;o_clr=f_items[1]?T_CYAN:T_DIM;o_arg=59; end
                7'd12:begin o_kind=K_DSTR;o_row=1;o_col=36;o_pxv=1;o_px=10'd520;o_clr=f_items[0]?T_GOLD:T_DIM;o_arg=60; end
                7'd13:begin o_kind=K_DSTR;o_row=19;o_col=34;o_clr=T_LABEL;o_arg=7; end
                7'd14,7'd15,7'd16,7'd17:begin
                    o_row=26;o_col=1;o_cont=(p_op!=7'd14);
                    case(f_dmsg)
                        5'd0:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_WHITE;o_arg=20; end
                            default:;
                        endcase
                        5'd1:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_CYAN;o_arg=dspell_id(f_msp); end
                            7'd15:begin o_kind=K_DSTR;o_clr=T_WHITE;o_arg=21; end
                            7'd16:begin o_kind=K_DSTR;o_clr=T_WHITE;o_arg=dmon_id(f_mmon); end
                            7'd17:begin o_kind=K_DSTR;o_clr=T_WHITE;o_arg=22; end
                            default:;
                        endcase
                        5'd2:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_GOOD;o_arg=dmon_id(f_mmon); end
                            7'd15:begin o_kind=K_DSTR;o_clr=T_GOOD;o_arg=23; end
                            7'd16:begin o_kind=K_NUM;o_clr=T_GOOD;o_arg=f_mv2; end
                            7'd17:begin o_kind=K_DSTR;o_clr=T_GOOD;o_arg=24; end
                            default:;
                        endcase
                        5'd3:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_WARN;o_arg=25; end
                            7'd15:begin o_kind=K_DSTR;o_clr=T_WARN;o_arg=dspell_id(f_msp); end
                            default:;
                        endcase
                        5'd4:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_WARN;o_arg=26; end
                            7'd15:begin o_kind=K_NUM;o_clr=T_WARN;o_arg={3'd0,f_msp}; end
                            7'd16:begin o_kind=K_DSTR;o_clr=T_WARN;o_arg=27; end
                            default:;
                        endcase
                        5'd5:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_CYAN;o_arg=28; end
                            default:;
                        endcase
                        5'd6:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_CYAN;o_arg=29; end
                            7'd15:begin o_kind=K_DSTR;o_clr=T_CYAN;o_arg=dmon_id(f_mmon); end
                            7'd16:begin o_kind=K_DSTR;o_clr=T_CYAN;o_arg=22; end
                            default:;
                        endcase
                        5'd7:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_BAD;o_arg=30; end
                            7'd15:begin o_kind=K_DSTR;o_clr=T_BAD;o_arg=dmon_id(f_mmon); end
                            7'd16:begin o_kind=K_DSTR;o_clr=T_BAD;o_arg=31; end
                            7'd17:begin o_kind=K_NUM;o_clr=T_BAD;o_arg=f_mv2; end
                            default:;
                        endcase
                        5'd8:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_WARN;o_arg=32; end
                            default:;
                        endcase
                        5'd9:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_BAD;o_arg=33; end
                            default:;
                        endcase
                        5'd10:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_WARN;o_arg=34; end
                            default:;
                        endcase
                        5'd11:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_WARN;o_arg=35; end
                            default:;
                        endcase
                        5'd12:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_BAD;o_arg=36; end
                            default:;
                        endcase
                        5'd13:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_BAD;o_arg=37; end
                            default:;
                        endcase
                        5'd14:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_CYAN;o_arg=38; end
                            default:;
                        endcase
                        5'd15:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_GOOD;o_arg=39; end
                            7'd15:begin o_kind=K_NUM;o_clr=T_GOOD;o_arg=f_mv2; end
                            default:;
                        endcase
                        5'd16:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_WARN;o_arg=40; end
                            default:;
                        endcase
                        5'd17:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_GOLD;o_arg=41; end
                            default:;
                        endcase
                        5'd18:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_BAD;o_arg=42; end
                            default:;
                        endcase
                        5'd19:case(p_op)
                            7'd14:begin o_kind=K_DSTR;o_clr=T_GOLD;o_arg=43; end
                            7'd15:begin o_kind=K_NUM;o_clr=T_GOLD;o_arg=f_mv2; end
                            7'd16:begin o_kind=K_DSTR;o_clr=T_GOLD;o_arg=44; end
                            default:;
                        endcase
                        5'd20:case(p_op)            // v11.1 Freeze
                            7'd14:begin o_kind=K_DSTR;o_clr=T_CYAN;o_arg=53; end
                            default:;
                        endcase
                        5'd22:case(p_op)            // v12 level cleared: "Level cleared! n monsters defeated."
                            7'd14:begin o_kind=K_DSTR;o_clr=T_GOLD;o_arg=57; end
                            7'd15:begin o_kind=K_NUM;o_clr=T_GOLD;o_arg=f_mv2; end
                            7'd16:begin o_kind=K_DSTR;o_clr=T_GOLD;o_arg=58; end
                            default:;
                        endcase
                        5'd21:case(p_op)            // v11.1 Destroy all: "Bombarda Maxima! n monster(s) destroyed!"
                            7'd14:begin o_kind=K_DSTR;o_clr=T_GOLD;o_arg=54; end
                            7'd15:begin o_kind=K_NUM;o_clr=T_GOOD;o_arg=f_mv2; end
                            7'd16:begin o_kind=K_DSTR;o_clr=T_GOOD;o_arg=(f_mv2==7'd1)?7'd59:7'd55; end
                            default:;
                        endcase
                        default:;
                    endcase
                end
                7'd18:begin o_row=27;o_col=1;o_kind=K_DSTR;
                    if(f_dover)begin o_clr=T_GOLD;o_arg=8;end
                    else if(f_cut!=2'd0)begin o_clr=T_DIM;o_arg=9;end
                    else if(f_curse==2'd1)begin o_clr=T_WARN;o_arg=10;end
                    else if(f_dready)begin o_clr=T_HELP;o_arg=11;end
                    else begin o_clr=T_DIM;o_arg=12;end
                end
                7'd19:begin o_kind=K_NUM;o_row=28;o_col=1;o_clr=d_pres[1]?T_GOLD:T_DIM;o_arg=1; end
                7'd20:begin o_kind=K_DSTR;o_row=28;o_col=3;o_pxv=1;o_px=10'd29;o_clr=d_pres[1]?T_WHITE:T_DIM;o_arg=13; end
                7'd21:begin o_kind=K_NUM;o_row=28;o_col=11;o_clr=d_pres[2]?T_GOLD:T_DIM;o_arg=2; end
                7'd22:begin o_kind=K_DSTR;o_row=28;o_col=13;o_pxv=1;o_px=10'd189;o_clr=d_pres[2]?T_WHITE:T_DIM;o_arg=14; end
                7'd23:begin o_kind=K_NUM;o_row=28;o_col=22;o_clr=d_pres[3]?T_GOLD:T_DIM;o_arg=3; end
                7'd24:begin o_kind=K_DSTR;o_row=28;o_col=24;o_pxv=1;o_px=10'd365;o_clr=d_pres[3]?T_WHITE:T_DIM;o_arg=15; end
                7'd25:begin o_kind=K_NUM;o_row=28;o_col=31;o_clr=d_pres[0]?T_GOLD:T_DIM;o_arg=0; end
                7'd26:begin o_kind=K_DSTR;o_row=28;o_col=33;o_pxv=1;o_px=10'd509;o_clr=d_pres[0]?T_WHITE:T_DIM;o_arg=16; end
                7'd27:begin o_kind=K_NUM;o_row=29;o_col=1;o_clr=d_pres[7]?T_GOLD:T_DIM;o_arg=7; end
                7'd28:begin o_kind=K_DSTR;o_row=29;o_col=3;o_pxv=1;o_px=10'd29;o_clr=d_pres[7]?T_WHITE:T_DIM;o_arg=17; end
                7'd29:begin o_kind=K_NUM;o_row=29;o_col=17;o_clr=d_pres[8]?T_GOLD:T_DIM;o_arg=8; end
                7'd30:begin o_kind=K_DSTR;o_row=29;o_col=19;o_pxv=1;o_px=10'd285;o_clr=d_pres[8]?T_WHITE:T_DIM;o_arg=18; end
                7'd31:begin o_kind=K_NUM;o_row=29;o_col=29;o_clr=d_pres[9]?T_GOLD:T_DIM;o_arg=9; end
                7'd32:begin o_kind=K_DSTR;o_row=29;o_col=31;o_pxv=1;o_px=10'd477;o_clr=d_pres[9]?T_WHITE:T_DIM;o_arg=19; end
                default:;
            endcase
        end else if(p_op<7'd16)begin
            // duel
            case(p_op[3:0])
                4'd0:begin o_kind=K_STR;o_row=0;o_col=1;o_clr=T_GOLD;o_arg=0;end
                4'd1:begin o_kind=K_STR;o_row=0;o_col=28;o_clr=T_LABEL;o_arg=1;o_pxv=1;o_px=10'd531;end   // right-aligned
                4'd2:begin o_kind=K_NUM;o_cont=1;o_clr=T_WHITE;o_arg={2'd0,f_round};o_fmt=F_Z2;end
                4'd3:begin o_kind=K_STR;o_cont=1;o_clr=T_LABEL;o_arg=2;end
                4'd4:begin o_kind=K_PTAG;o_row=2;o_col=2;o_clr=T_P2;o_arg=1;end
                4'd5:if(f_sh1)begin o_kind=K_NAME;o_row=2;o_col=10;o_clr=T_CYAN;o_arg=0;end
                4'd6:begin o_kind=K_STR;o_row=3;o_col=2;o_clr=T_LABEL;o_arg=3;end
                4'd7:begin o_kind=K_NUM;o_row=3;o_col=13;o_clr=T_WHITE;o_arg=f_hp1;o_fmt=F_W3;end
                4'd8:begin o_kind=K_STR;o_row=4;o_col=2;o_clr=T_LABEL;o_arg=4;end
                4'd9:begin o_kind=K_NUM;o_row=4;o_col=13;o_clr=T_WHITE;o_arg={3'd0,f_mp1};o_fmt=F_W2;end
                4'd10:begin o_kind=K_PTAG;o_row=13;o_col=23;o_clr=T_P1;o_arg=0;end
                4'd11:if(f_sh0)begin o_kind=K_NAME;o_row=13;o_col=31;o_clr=T_CYAN;o_arg=0;end
                4'd12:begin o_kind=K_STR;o_row=14;o_col=23;o_clr=T_LABEL;o_arg=3;end
                4'd13:begin o_kind=K_NUM;o_row=14;o_col=34;o_clr=T_WHITE;o_arg=f_hp0;o_fmt=F_W3;end
                4'd14:begin o_kind=K_STR;o_row=15;o_col=23;o_clr=T_LABEL;o_arg=4;end
                default:begin o_kind=K_NUM;o_row=15;o_col=34;o_clr=T_WHITE;o_arg={3'd0,f_mp0};o_fmt=F_W2;end
            endcase
        end else if(p_op<7'd27)begin
            // message lines: slot m_slot = p_op-16 (p_op 16..26 -> slot 0..10)
            case(f_mk)
                M_BEGIN:case(m_slot)
                    4'd0:begin o_kind=K_STR;o_row=21;o_col=2;o_arg=5;end
                    4'd1:begin o_kind=K_STR;o_row=22;o_col=2;o_clr=T_LABEL;o_arg=6;end
                    default:;
                endcase
                M_CAST,M_HIT,M_HIT_SH,M_HEAL,M_MANA,M_SHIELD,M_NO_MP,M_COOL:case(m_slot)
                    4'd0:begin o_kind=K_PTAG;o_row=21;o_col=2;o_arg={6'd0,f_ma};end
                    4'd1:begin o_kind=K_STR;o_cont=1;o_arg=(f_mk==M_NO_MP || f_mk==M_COOL)?7'd9:7'd7;end
                    4'd2:begin o_kind=K_NAME;o_cont=1;o_arg={3'd0,f_ms};end
                    4'd3:begin o_kind=K_STR;o_cont=1;o_arg=(f_mk==M_NO_MP || f_mk==M_COOL)?7'd10:7'd8;end
                    4'd4:case(f_mk)
                        M_HIT:begin o_kind=K_PTAG;o_row=22;o_col=2;o_clr=T_BAD;o_arg={6'd0,mb};end
                        M_HIT_SH:begin o_kind=K_STR;o_row=22;o_col=2;o_clr=T_BAD;o_arg=13;end
                        M_HEAL:begin o_kind=K_PTAG;o_row=22;o_col=2;o_clr=T_GOOD;o_arg={6'd0,f_ma};end
                        M_MANA:begin o_kind=K_PTAG;o_row=22;o_col=2;o_clr=T_CYAN;o_arg={6'd0,f_ma};end
                        M_SHIELD:begin o_kind=K_STR;o_row=22;o_col=2;o_clr=T_CYAN;o_arg=20;end
                        M_NO_MP:begin o_kind=K_STR;o_row=22;o_col=2;o_clr=T_WARN;o_arg=21;end
                        M_COOL:begin o_kind=K_NAME;o_row=22;o_col=2;o_clr=T_WARN;o_arg={3'd0,f_ms};end
                        default:;
                    endcase
                    4'd5:case(f_mk)
                        M_HIT:begin o_kind=K_STR;o_cont=1;o_clr=T_BAD;o_arg=11;end
                        M_HIT_SH:begin o_kind=K_NUM;o_cont=1;o_clr=T_BAD;o_arg=f_mw;end
                        M_HEAL:begin o_kind=K_STR;o_cont=1;o_clr=T_GOOD;o_arg=16;end
                        M_MANA:begin o_kind=K_STR;o_cont=1;o_clr=T_CYAN;o_arg=18;end
                        M_SHIELD:begin o_kind=K_PTAG;o_cont=1;o_clr=T_CYAN;o_arg={6'd0,f_ma};end
                        M_COOL:begin o_kind=K_STR;o_cont=1;o_clr=T_WARN;o_arg=22;end
                        default:;
                    endcase
                    4'd6:case(f_mk)
                        M_HIT:begin o_kind=K_NUM;o_cont=1;o_clr=T_BAD;o_arg=f_mv;end
                        M_HIT_SH:begin o_kind=K_STR;o_cont=1;o_clr=T_BAD;o_arg=14;end
                        M_HEAL:begin o_kind=K_NUM;o_cont=1;o_clr=T_GOOD;o_arg=f_mv;end
                        M_MANA:begin o_kind=K_NUM;o_cont=1;o_clr=T_CYAN;o_arg=f_mv;end
                        M_SHIELD:begin o_kind=K_STR;o_cont=1;o_clr=T_CYAN;o_arg=8;end
                        default:;
                    endcase
                    4'd7:case(f_mk)
                        M_HIT:begin o_kind=K_STR;o_cont=1;o_clr=T_BAD;o_arg=12;end
                        M_HIT_SH:begin o_kind=K_PTAG;o_cont=1;o_clr=T_BAD;o_arg={6'd0,mb};end
                        M_HEAL:begin o_kind=K_STR;o_cont=1;o_clr=T_GOOD;o_arg=17;end
                        M_MANA:begin o_kind=K_STR;o_cont=1;o_clr=T_CYAN;o_arg=19;end
                        default:;
                    endcase
                    4'd8:if(f_mk==M_HIT_SH)begin o_kind=K_STR;o_cont=1;o_clr=T_BAD;o_arg=11;end
                    4'd9:if(f_mk==M_HIT_SH)begin o_kind=K_NUM;o_cont=1;o_clr=T_BAD;o_arg=f_mv;end
                    4'd10:if(f_mk==M_HIT_SH)begin o_kind=K_STR;o_cont=1;o_clr=T_BAD;o_arg=15;end
                    default:;
                endcase
                M_FAIL:case(m_slot)                     // v12: "Px's spell fails!" + similarity / nothing drawn
                    4'd0:begin o_kind=K_PTAG;o_row=21;o_col=2;o_arg={6'd0,f_ma};end
                    4'd1:begin o_kind=K_STR;o_cont=1;o_arg=113;end
                    4'd4:begin o_kind=K_STR;o_row=22;o_col=2;o_clr=T_WARN;o_arg=(f_mw!=7'd0)?7'd116:7'd114;end
                    4'd5:if(f_mw==7'd0)begin o_kind=K_NUM;o_cont=1;o_clr=T_WARN;o_arg=f_mv;end
                    4'd6:if(f_mw==7'd0)begin o_kind=K_STR;o_cont=1;o_clr=T_WARN;o_arg=115;end
                    default:;
                endcase
                M_BURN,M_POT_HP,M_POT_MP:if(f_mk!=M_BURN && f_mw!=7'd0)case(m_slot)   // v12.1: potion at full HP / MP, other player's potion
                    4'd0:begin o_kind=K_PTAG;o_row=21;o_col=2;o_arg={6'd0,f_ma};end
                    4'd1:begin o_kind=K_STR;o_cont=1;o_arg=(f_mw==7'd2)?7'd119:(f_mk==M_POT_HP)?7'd117:7'd118;end
                    4'd4:begin o_kind=K_STR;o_row=22;o_col=2;o_clr=T_WARN;o_arg=(f_mw==7'd2)?7'd43:7'd120;end
                    default:;
                endcase else case(m_slot)   // "Px is burning!" / "Px drinks a ... potion!"
                    4'd0:begin o_kind=K_PTAG;o_row=21;o_col=2;o_arg={6'd0,f_ma};end
                    4'd1:begin o_kind=K_STR;o_cont=1;o_arg=(f_mk==M_BURN)?7'd93:(f_mk==M_POT_HP)?7'd107:7'd108;end
                    4'd4:begin o_kind=K_PTAG;o_row=22;o_col=2;o_clr=mclr;o_arg={6'd0,f_ma};end
                    4'd5:begin o_kind=K_STR;o_cont=1;o_clr=mclr;o_arg=(f_mk==M_BURN)?7'd11:(f_mk==M_POT_HP)?7'd16:7'd18;end
                    4'd6:begin o_kind=K_NUM;o_cont=1;o_clr=mclr;o_arg=f_mv;end
                    4'd7:begin o_kind=K_STR;o_cont=1;o_clr=mclr;o_arg=(f_mk==M_BURN)?7'd94:(f_mk==M_POT_HP)?7'd17:7'd19;end
                    default:;
                endcase
                M_KO:case(m_slot)
                    4'd0:begin o_kind=K_PTAG;o_row=21;o_col=2;o_arg={6'd0,mb};end
                    4'd1:begin o_kind=K_STR;o_cont=1;o_arg=24;end
                    4'd4:begin o_kind=K_PTAG;o_row=22;o_col=2;o_clr=T_GOLD;o_arg={6'd0,f_ma};end
                    4'd5:begin o_kind=K_STR;o_cont=1;o_clr=T_GOLD;o_arg=25;end
                    default:;
                endcase
                M_TIME:case(m_slot)
                    4'd0:begin o_kind=K_STR;o_row=21;o_col=2;o_arg=26;end
                    4'd4:begin o_kind=K_PTAG;o_row=22;o_col=2;o_clr=T_GOLD;o_arg={6'd0,f_ma};end
                    4'd5:begin o_kind=K_STR;o_cont=1;o_clr=T_GOLD;o_arg=27;end
                    default:;
                endcase
                M_DRAW:case(m_slot)
                    4'd0:begin o_kind=K_STR;o_row=21;o_col=2;o_arg=26;end
                    4'd4:begin o_kind=K_STR;o_row=22;o_col=2;o_clr=T_GOLD;o_arg=28;end
                    default:;
                endcase
                default:;
            endcase
        end else if(p_op<7'd29)begin
            // header above the spell menu
            if(f_over)begin if(p_op==7'd27)begin o_kind=K_STR;o_row=24;o_col=2;o_clr=T_GOLD;o_arg=29;end end
            else if(f_ready)begin
                if(p_op==7'd27)begin o_kind=K_PTAG;o_row=24;o_col=2;o_clr=pcl;o_arg={6'd0,f_player};end
                else begin o_kind=K_STR;o_cont=1;o_clr=pcl;o_arg=30;end
            end else if(p_op==7'd27)begin o_kind=K_STR;o_row=24;o_col=2;o_clr=T_DIM;o_arg=31;end
        end else if(p_op<7'd32)begin
            // v11.1: elemental marks after the player tags; the trait of the last hit (row 22, after the
            // text: anchor 0 = right after what precedes it in the row)
            case(p_op)
                7'd29:if(f_mark1!=3'd0)begin o_kind=K_STR;o_row=2;o_col=4;o_clr=elem_clr(f_mark1);o_arg=7'd94+{4'd0,f_mark1};end
                7'd30:if(f_mark0!=3'd0)begin o_kind=K_STR;o_row=13;o_col=25;o_clr=elem_clr(f_mark0);o_arg=7'd94+{4'd0,f_mark0};end
                default:if(f_mt && (f_mk==M_HIT || f_mk==M_HIT_SH || f_mk==M_HEAL))begin
                    o_kind=K_STR;o_row=22;o_col=52;o_pxv=1;o_px=10'd0;o_clr=T_WARN;o_arg=trait_str(f_ms);end
            endcase
        end else if(p_op>=7'd112)begin
            // v11.1: statuses (Burn Chill Static Curse Recoil) and unused potions (+HP +MP) on a line under
            // each status box: P2 row 6 from x 32, P1 row 17 from x 368 (anchored, so they close up)
            if(u_k<4'd10)begin
                if(u_on)begin o_kind=K_STR;o_row=u_p1?5'd17:5'd6;o_col=(u_p1?6'd0:6'd2)+u_col;o_pxv=1;o_px=u_p1?10'd368:10'd32;
                    o_clr=stat_clr(u_i);o_arg=7'd100+{4'd0,u_i};end
            end else if(u_k<4'd14)begin                  // v12: "+HP x2 " .. "+MP x1 " (potions left)
                if(u_pc!=2'd0)begin
                    o_kind=K_STR;o_row=u_k[1]?5'd17:5'd6;o_col=(u_k[1]?6'd32:6'd34)+(u_k[0]?6'd7:6'd0);o_pxv=1;o_px=u_k[1]?10'd368:10'd32;
                    o_clr=u_k[0]?T_CYAN:T_GOOD;o_arg=u_k[0]?((u_pc==2'd2)?7'd123:7'd124):((u_pc==2'd2)?7'd121:7'd122);end
            end
        end else if(p_op>=7'd32)begin
            // v11.1: rune similarity after the cast line, effectiveness after the hit line (menu parts 6 / 7
            // of entries 0 and 1 are free op numbers)
            if(p_op==7'd38)begin if(m_cast_ok)begin o_kind=K_STR;o_row=21;o_col=30;o_pxv=1;o_px=10'd0;o_clr=grade_clr(f_mgrade);o_arg=7'd112-{5'd0,f_mgrade};end end
            else if(p_op==7'd39)begin if(m_cast_ok)begin o_kind=K_NUM;o_row=21;o_col=42;o_pxv=1;o_px=10'd0;o_clr=T_LABEL;o_arg=f_msim;end end
            else if(p_op==7'd46)begin if(m_cast_ok)begin o_kind=K_STR;o_row=21;o_col=45;o_pxv=1;o_px=10'd0;o_clr=T_LABEL;o_arg=7'd127;end end
            // v12 PvP drawing time after the turn header (row 24): "2.0 s left"
            else if(p_op==7'd54)begin if(f_ready&&!f_over)begin o_kind=K_NUM;o_row=24;o_col=30;o_pxv=1;o_px=10'd0;o_clr=dt_c;o_arg={5'd0,dt_s};end end
            else if(p_op==7'd55)begin if(f_ready&&!f_over)begin o_kind=K_STR;o_row=24;o_col=31;o_pxv=1;o_px=10'd0;o_clr=dt_c;o_arg=7'd125;end end
            else if(p_op==7'd62)begin if(f_ready&&!f_over)begin o_kind=K_NUM;o_row=24;o_col=32;o_pxv=1;o_px=10'd0;o_clr=dt_c;o_arg={3'd0,dt_t};end end
            else if(p_op==7'd63)begin if(f_ready&&!f_over)begin o_kind=K_STR;o_row=24;o_col=33;o_pxv=1;o_px=10'd0;o_clr=dt_c;o_arg=7'd126;end end
            else if(p_op==7'd47)begin if((f_mk==M_HIT || f_mk==M_HIT_SH) && f_me!=2'd0)begin
                o_kind=K_STR;o_row=22;o_col=40;o_pxv=1;o_px=10'd0;o_clr=(f_me==2'd1)?T_GOLD:T_DIM;o_arg=(f_me==2'd1)?7'd83:7'd84;end end
            else
            // spell menu entry me = (p_op-32)/8, part p_op[2:0]
            case(p_op[2:0])
                3'd0:begin o_kind=K_NUM;o_row=me_row;o_col=me_col;o_clr=me_dclr;o_arg={3'd0,me_sp};end
                3'd1:begin o_kind=K_NAME;o_row=me_row;o_col=me_col+6'd2;o_clr=me_clr;o_arg={3'd0,me_sp};end
                3'd2:begin o_kind=K_NUM;o_row=me_row;o_col=me_col+6'd11;o_clr=me_clr;o_arg={3'd0,f_cost[me_sp*4+:4]};end
                3'd3:begin o_kind=K_STR;o_cont=1;o_clr=me_clr;o_arg=4;end
                3'd4:if(me_cd!=3'd0)begin o_kind=K_STR;o_row=me_row;o_col=me_col+6'd15;o_clr=me_clr;o_arg=32;end
                3'd5:if(me_cd!=3'd0)begin o_kind=K_NUM;o_cont=1;o_clr=me_clr;o_arg={4'd0,me_cd};end
                default:;
            endcase
        end
    end
    // registered descriptor and the characters it prints
    reg [2:0] r_kind;reg r_cont;reg [4:0] r_row;reg [5:0] r_col;reg [3:0] r_clr;reg [6:0] r_arg;reg [1:0] r_fmt;
    reg [9:0] r_anc;reg r_pg;reg [5:0] r_plen;reg [12:0] r_poff;
    wire num_h=(r_arg>=7'd100);
    wire [6:0] num_r=num_h?r_arg-7'd100:r_arg;
    wire [15:0] num_m={9'd0,num_r}*16'd205;
    wire [3:0] num_t=num_m[14:11];             // num_r/10 for num_r < 100
    wire [3:0] num_o=num_r-{num_t,3'b0}-{num_t,1'b0};
    wire [1:0] num_nd=num_h?2'd3:(r_arg>=7'd10)?2'd2:2'd1;
    wire [5:0] r_slen=r_pg?r_plen:str_len(r_arg);
    wire [63:0] r_name=name_text(r_arg[3:0]);
    wire [3:0] r_nlen=name_len(r_arg[3:0]);
    wire [5:0] r_dlen=dstr_len(r_arg[5:0]);
    reg [7:0] p_ch;reg [5:0] r_len;
    // text ROM address: first character in PS_LEN, then the next one in every PS_RUN clock
    wire [12:0] t_base=r_pg?r_poff:(r_kind==K_DSTR)?dstr_off(r_arg[5:0]):str_off(r_arg);
    wire [12:0] t_addr=t_base+((ps==PS_RUN)?{7'd0,p_ci}+13'd1:13'd0);
    reg [6:0] t_q;
    always @(posedge clk)t_q<=text_rom[t_addr];
    always @*begin
        case(r_kind)
            K_STR:r_len=r_slen;
            K_NAME:r_len={2'd0,r_nlen};
            K_PTAG:r_len=6'd2;
            K_DSTR:r_len=r_dlen;
            K_SCORE,K_HEART:r_len=6'd5;
            default:r_len=(r_fmt==F_W3)?6'd3:(r_fmt==F_VAR)?{4'd0,num_nd}:6'd2;
        endcase
    end
    // digit at position p_ci of the number, right-aligned in its field
    wire [1:0] num_pos=(r_fmt==F_VAR)?num_nd-1'b1-p_ci[1:0]:(r_fmt==F_W3)?2'd2-p_ci[1:0]:2'd1-p_ci[1:0];
    always @*begin
        case(r_kind)
            K_STR:p_ch={1'b0,t_q};
            K_NAME:p_ch=r_name[8*(r_nlen-1-p_ci)+:8];
            K_PTAG:p_ch=(p_ci==6'd0)?8'h50:(r_arg[0]?8'h32:8'h31);
            K_DSTR:p_ch={1'b0,t_q};
            K_SCORE:p_ch=8'h30+{4'd0,f_score[4*(3'd4-p_ci[2:0])+:4]};
            K_HEART:p_ch=8'h7f;
            default:case(num_pos)
                2'd0:p_ch=8'h30+{4'd0,num_o};
                2'd1:p_ch=(num_h || r_arg>=7'd10 || r_fmt==F_Z2)?8'h30+{4'd0,num_t}:8'h60;   // 0x60: figure space
                default:p_ch=num_h?8'h31:8'h60;
            endcase
        endcase
    end
    always @(posedge clk)begin
        if(rst)begin ps<=PS_IDLE;start_sr<=0;tw_en<=0;p_op<=0;p_ci<=0;p_clr<=0;cur_row<=0;cur_col<=0;end
        else begin
            start_sr<={start_sr[6:0],latch};
            tw_en<=1'b0;
            case(ps)
                PS_IDLE:if(start_sr[7])begin ps<=PS_CLEAR;p_clr<=0;end
                PS_CLEAR:begin
                    tw_en<=1'b1;tw_addr<=p_clr;tw_data<=22'd0;p_clr<=p_clr+1'b1;
                    if(p_clr==11'd2047)begin ps<=PS_WAIT;p_op<=0;end
                end
                PS_WAIT:ps<=PS_FETCH;          // the page ROM reads op p_op
                PS_FETCH:begin
                    r_kind<=o_kind;r_cont<=o_cont;r_row<=o_row;r_col<=o_col;r_clr<=o_clr;r_arg<=o_arg;r_fmt<=o_fmt;
                    r_anc<=o_pxv?o_px:{o_col,4'b0};r_pg<=scr_pg;r_plen<=pg_len;r_poff<=pg_off;
                    ps<=PS_LEN;
                end
                PS_LEN:begin
                    p_len<=r_len;p_ci<=0;
                    w_row<=r_cont?cur_row:r_row;w_col<=r_cont?cur_col:{1'b0,r_col};
                    if(r_kind==K_SKIP)begin
                        if(p_op==7'd127)ps<=PS_IDLE;else begin p_op<=p_op+1'b1;ps<=PS_WAIT;end
                    end else ps<=PS_RUN;
                end
                default:begin   // PS_RUN: one character per clock
                    if(w_col+p_ci<7'd64)begin
                        tw_en<=1'b1;tw_addr<={w_row,w_col[5:0]+p_ci};
                        tw_data<={(p_ci==6'd0)&&!r_cont,r_anc,(r_kind==K_HEART)?((p_ci[2:0]<f_hearts)?T_BAD:T_DIM):r_clr,p_ch[6:0]};
                    end
                    if(p_ci==p_len-1'b1)begin
                        cur_row<=w_row;cur_col<=w_col+p_len;
                        if(p_op==7'd127)ps<=PS_IDLE;else begin p_op<=p_op+1'b1;ps<=PS_WAIT;end
                    end else p_ci<=p_ci+1'b1;
                end
            endcase
        end
    end

    // =====================================================================
    // Layout builder (UI v3): sets text row r+1 proportionally into a line buffer while row r is
    // on screen (row 0 in the vertical blanking, after the painter). Clear the 1024 entries of the
    // bank, then read the 64 slots in order: an anchored character moves the pen to its anchor (unless
    // the text before already reaches further), every character writes its advance width of entries
    // {colour, char, glyph column}. At most ~1,800 clocks per row; a row lasts 16 x 3,200 clocks.
    // Line buffer: 2 banks (row parity) x 1024, read by the pixel pipeline in Q1.
    // =====================================================================
    (* ram_style = "block" *) reg [14:0] lbuf[0:2047];
    integer lbi;
    initial for(lbi=0;lbi<2048;lbi=lbi+1)lbuf[lbi]=15'd0;
    localparam [2:0] BS_IDLE=3'd0,BS_CLR=3'd1,BS_RA=3'd2,BS_RB=3'd3,BS_W=3'd4;
    reg [2:0] bs;reg [4:0] b_row;reg [9:0] b_clr;reg [5:0] b_slot;reg [10:0] b_pen,b_x;reg [3:0] b_k,b_w;
    reg [6:0] b_ch;reg [3:0] b_cl;reg [21:0] b_q;
    reg lb_we;reg [10:0] lb_wa;reg [14:0] lb_wd;
    always @(posedge clk)b_q<=tram[{b_row,b_slot}];
    always @(posedge clk)if(lb_we)lbuf[lb_wa]<=lb_wd;
    wire b_go=ce&&(x==10'd0)&&(((y[3:0]==4'd0)&&(y<10'd464))||(y==10'd510));
    wire [10:0] b_anc={1'b0,b_q[20:11]};
    always @(posedge clk)begin
        if(rst)begin bs<=BS_IDLE;lb_we<=0;b_row<=0;b_slot<=0;b_clr<=0;b_pen<=0;b_k<=0;end
        else begin
            lb_we<=1'b0;
            case(bs)
                BS_IDLE:if(b_go)begin bs<=BS_CLR;b_clr<=0;b_row<=(y==10'd510)?5'd0:y[8:4]+5'd1;end
                BS_CLR:begin
                    lb_we<=1'b1;lb_wa<={b_row[0],b_clr};lb_wd<=15'd0;b_clr<=b_clr+1'b1;
                    if(b_clr==10'd1023)begin bs<=BS_RA;b_slot<=0;b_pen<=0;end
                end
                BS_RA:bs<=BS_RB;                                   // slot read in flight
                BS_RB:begin
                    if(b_q[6:0]<7'd32)begin                        // empty slot
                        if(b_slot==6'd63)bs<=BS_IDLE;else begin b_slot<=b_slot+1'b1;bs<=BS_RA;end
                    end else begin
                        b_x<=(b_q[21]&&(b_anc>b_pen))?b_anc:b_pen;
                        b_ch<=b_q[6:0];b_cl<=b_q[10:7];b_w<=fw[b_q[6:0]];b_k<=0;bs<=BS_W;
                    end
                end
                default:begin                                      // BS_W: one entry per clock
                    if(b_x+{7'd0,b_k}<11'd640)begin
                        lb_we<=1'b1;lb_wa<={b_row[0],b_x[9:0]+{6'd0,b_k}};lb_wd<={b_cl,b_ch,b_k};
                    end
                    if(b_k==b_w-4'd1)begin
                        b_pen<=b_x+{7'd0,b_w};
                        if(b_slot==6'd63)bs<=BS_IDLE;else begin b_slot<=b_slot+1'b1;bs<=BS_RA;end
                    end else b_k<=b_k+1'b1;
                end
            endcase
        end
    end

    function [7:0] font_rom;   // font8x8_basic (public domain), ASCII 32..127, bit i = column i
        input [9:0] a;
        begin case(a)
            10'h008:font_rom=8'h18; 10'h009:font_rom=8'h3c; 10'h00a:font_rom=8'h3c; 10'h00b:font_rom=8'h18; 10'h00c:font_rom=8'h18; 10'h00e:font_rom=8'h18;
            10'h010:font_rom=8'h36; 10'h011:font_rom=8'h36; 10'h018:font_rom=8'h36; 10'h019:font_rom=8'h36; 10'h01a:font_rom=8'h7f; 10'h01b:font_rom=8'h36;
            10'h01c:font_rom=8'h7f; 10'h01d:font_rom=8'h36; 10'h01e:font_rom=8'h36; 10'h020:font_rom=8'h0c; 10'h021:font_rom=8'h3e; 10'h022:font_rom=8'h03;
            10'h023:font_rom=8'h1e; 10'h024:font_rom=8'h30; 10'h025:font_rom=8'h1f; 10'h026:font_rom=8'h0c; 10'h029:font_rom=8'h63; 10'h02a:font_rom=8'h33;
            10'h02b:font_rom=8'h18; 10'h02c:font_rom=8'h0c; 10'h02d:font_rom=8'h66; 10'h02e:font_rom=8'h63; 10'h030:font_rom=8'h1c; 10'h031:font_rom=8'h36;
            10'h032:font_rom=8'h1c; 10'h033:font_rom=8'h6e; 10'h034:font_rom=8'h3b; 10'h035:font_rom=8'h33; 10'h036:font_rom=8'h6e; 10'h038:font_rom=8'h06;
            10'h039:font_rom=8'h06; 10'h03a:font_rom=8'h03; 10'h040:font_rom=8'h18; 10'h041:font_rom=8'h0c; 10'h042:font_rom=8'h06; 10'h043:font_rom=8'h06;
            10'h044:font_rom=8'h06; 10'h045:font_rom=8'h0c; 10'h046:font_rom=8'h18; 10'h048:font_rom=8'h06; 10'h049:font_rom=8'h0c; 10'h04a:font_rom=8'h18;
            10'h04b:font_rom=8'h18; 10'h04c:font_rom=8'h18; 10'h04d:font_rom=8'h0c; 10'h04e:font_rom=8'h06; 10'h051:font_rom=8'h66; 10'h052:font_rom=8'h3c;
            10'h053:font_rom=8'hff; 10'h054:font_rom=8'h3c; 10'h055:font_rom=8'h66; 10'h059:font_rom=8'h0c; 10'h05a:font_rom=8'h0c; 10'h05b:font_rom=8'h3f;
            10'h05c:font_rom=8'h0c; 10'h05d:font_rom=8'h0c; 10'h065:font_rom=8'h0c; 10'h066:font_rom=8'h0c; 10'h067:font_rom=8'h06; 10'h06b:font_rom=8'h3f;
            10'h075:font_rom=8'h0c; 10'h076:font_rom=8'h0c; 10'h078:font_rom=8'h60; 10'h079:font_rom=8'h30; 10'h07a:font_rom=8'h18; 10'h07b:font_rom=8'h0c;
            10'h07c:font_rom=8'h06; 10'h07d:font_rom=8'h03; 10'h07e:font_rom=8'h01; 10'h080:font_rom=8'h3e; 10'h081:font_rom=8'h63; 10'h082:font_rom=8'h73;
            10'h083:font_rom=8'h7b; 10'h084:font_rom=8'h6f; 10'h085:font_rom=8'h67; 10'h086:font_rom=8'h3e; 10'h088:font_rom=8'h0c; 10'h089:font_rom=8'h0e;
            10'h08a:font_rom=8'h0c; 10'h08b:font_rom=8'h0c; 10'h08c:font_rom=8'h0c; 10'h08d:font_rom=8'h0c; 10'h08e:font_rom=8'h3f; 10'h090:font_rom=8'h1e;
            10'h091:font_rom=8'h33; 10'h092:font_rom=8'h30; 10'h093:font_rom=8'h1c; 10'h094:font_rom=8'h06; 10'h095:font_rom=8'h33; 10'h096:font_rom=8'h3f;
            10'h098:font_rom=8'h1e; 10'h099:font_rom=8'h33; 10'h09a:font_rom=8'h30; 10'h09b:font_rom=8'h1c; 10'h09c:font_rom=8'h30; 10'h09d:font_rom=8'h33;
            10'h09e:font_rom=8'h1e; 10'h0a0:font_rom=8'h38; 10'h0a1:font_rom=8'h3c; 10'h0a2:font_rom=8'h36; 10'h0a3:font_rom=8'h33; 10'h0a4:font_rom=8'h7f;
            10'h0a5:font_rom=8'h30; 10'h0a6:font_rom=8'h78; 10'h0a8:font_rom=8'h3f; 10'h0a9:font_rom=8'h03; 10'h0aa:font_rom=8'h1f; 10'h0ab:font_rom=8'h30;
            10'h0ac:font_rom=8'h30; 10'h0ad:font_rom=8'h33; 10'h0ae:font_rom=8'h1e; 10'h0b0:font_rom=8'h1c; 10'h0b1:font_rom=8'h06; 10'h0b2:font_rom=8'h03;
            10'h0b3:font_rom=8'h1f; 10'h0b4:font_rom=8'h33; 10'h0b5:font_rom=8'h33; 10'h0b6:font_rom=8'h1e; 10'h0b8:font_rom=8'h3f; 10'h0b9:font_rom=8'h33;
            10'h0ba:font_rom=8'h30; 10'h0bb:font_rom=8'h18; 10'h0bc:font_rom=8'h0c; 10'h0bd:font_rom=8'h0c; 10'h0be:font_rom=8'h0c; 10'h0c0:font_rom=8'h1e;
            10'h0c1:font_rom=8'h33; 10'h0c2:font_rom=8'h33; 10'h0c3:font_rom=8'h1e; 10'h0c4:font_rom=8'h33; 10'h0c5:font_rom=8'h33; 10'h0c6:font_rom=8'h1e;
            10'h0c8:font_rom=8'h1e; 10'h0c9:font_rom=8'h33; 10'h0ca:font_rom=8'h33; 10'h0cb:font_rom=8'h3e; 10'h0cc:font_rom=8'h30; 10'h0cd:font_rom=8'h18;
            10'h0ce:font_rom=8'h0e; 10'h0d1:font_rom=8'h0c; 10'h0d2:font_rom=8'h0c; 10'h0d5:font_rom=8'h0c; 10'h0d6:font_rom=8'h0c; 10'h0d9:font_rom=8'h0c;
            10'h0da:font_rom=8'h0c; 10'h0dd:font_rom=8'h0c; 10'h0de:font_rom=8'h0c; 10'h0df:font_rom=8'h06; 10'h0e0:font_rom=8'h18; 10'h0e1:font_rom=8'h0c;
            10'h0e2:font_rom=8'h06; 10'h0e3:font_rom=8'h03; 10'h0e4:font_rom=8'h06; 10'h0e5:font_rom=8'h0c; 10'h0e6:font_rom=8'h18; 10'h0ea:font_rom=8'h3f;
            10'h0ed:font_rom=8'h3f; 10'h0f0:font_rom=8'h06; 10'h0f1:font_rom=8'h0c; 10'h0f2:font_rom=8'h18; 10'h0f3:font_rom=8'h30; 10'h0f4:font_rom=8'h18;
            10'h0f5:font_rom=8'h0c; 10'h0f6:font_rom=8'h06; 10'h0f8:font_rom=8'h1e; 10'h0f9:font_rom=8'h33; 10'h0fa:font_rom=8'h30; 10'h0fb:font_rom=8'h18;
            10'h0fc:font_rom=8'h0c; 10'h0fe:font_rom=8'h0c; 10'h100:font_rom=8'h3e; 10'h101:font_rom=8'h63; 10'h102:font_rom=8'h7b; 10'h103:font_rom=8'h7b;
            10'h104:font_rom=8'h7b; 10'h105:font_rom=8'h03; 10'h106:font_rom=8'h1e; 10'h108:font_rom=8'h0c; 10'h109:font_rom=8'h1e; 10'h10a:font_rom=8'h33;
            10'h10b:font_rom=8'h33; 10'h10c:font_rom=8'h3f; 10'h10d:font_rom=8'h33; 10'h10e:font_rom=8'h33; 10'h110:font_rom=8'h3f; 10'h111:font_rom=8'h66;
            10'h112:font_rom=8'h66; 10'h113:font_rom=8'h3e; 10'h114:font_rom=8'h66; 10'h115:font_rom=8'h66; 10'h116:font_rom=8'h3f; 10'h118:font_rom=8'h3c;
            10'h119:font_rom=8'h66; 10'h11a:font_rom=8'h03; 10'h11b:font_rom=8'h03; 10'h11c:font_rom=8'h03; 10'h11d:font_rom=8'h66; 10'h11e:font_rom=8'h3c;
            10'h120:font_rom=8'h1f; 10'h121:font_rom=8'h36; 10'h122:font_rom=8'h66; 10'h123:font_rom=8'h66; 10'h124:font_rom=8'h66; 10'h125:font_rom=8'h36;
            10'h126:font_rom=8'h1f; 10'h128:font_rom=8'h7f; 10'h129:font_rom=8'h46; 10'h12a:font_rom=8'h16; 10'h12b:font_rom=8'h1e; 10'h12c:font_rom=8'h16;
            10'h12d:font_rom=8'h46; 10'h12e:font_rom=8'h7f; 10'h130:font_rom=8'h7f; 10'h131:font_rom=8'h46; 10'h132:font_rom=8'h16; 10'h133:font_rom=8'h1e;
            10'h134:font_rom=8'h16; 10'h135:font_rom=8'h06; 10'h136:font_rom=8'h0f; 10'h138:font_rom=8'h3c; 10'h139:font_rom=8'h66; 10'h13a:font_rom=8'h03;
            10'h13b:font_rom=8'h03; 10'h13c:font_rom=8'h73; 10'h13d:font_rom=8'h66; 10'h13e:font_rom=8'h7c; 10'h140:font_rom=8'h33; 10'h141:font_rom=8'h33;
            10'h142:font_rom=8'h33; 10'h143:font_rom=8'h3f; 10'h144:font_rom=8'h33; 10'h145:font_rom=8'h33; 10'h146:font_rom=8'h33; 10'h148:font_rom=8'h1e;
            10'h149:font_rom=8'h0c; 10'h14a:font_rom=8'h0c; 10'h14b:font_rom=8'h0c; 10'h14c:font_rom=8'h0c; 10'h14d:font_rom=8'h0c; 10'h14e:font_rom=8'h1e;
            10'h150:font_rom=8'h78; 10'h151:font_rom=8'h30; 10'h152:font_rom=8'h30; 10'h153:font_rom=8'h30; 10'h154:font_rom=8'h33; 10'h155:font_rom=8'h33;
            10'h156:font_rom=8'h1e; 10'h158:font_rom=8'h67; 10'h159:font_rom=8'h66; 10'h15a:font_rom=8'h36; 10'h15b:font_rom=8'h1e; 10'h15c:font_rom=8'h36;
            10'h15d:font_rom=8'h66; 10'h15e:font_rom=8'h67; 10'h160:font_rom=8'h0f; 10'h161:font_rom=8'h06; 10'h162:font_rom=8'h06; 10'h163:font_rom=8'h06;
            10'h164:font_rom=8'h46; 10'h165:font_rom=8'h66; 10'h166:font_rom=8'h7f; 10'h168:font_rom=8'h63; 10'h169:font_rom=8'h77; 10'h16a:font_rom=8'h7f;
            10'h16b:font_rom=8'h7f; 10'h16c:font_rom=8'h6b; 10'h16d:font_rom=8'h63; 10'h16e:font_rom=8'h63; 10'h170:font_rom=8'h63; 10'h171:font_rom=8'h67;
            10'h172:font_rom=8'h6f; 10'h173:font_rom=8'h7b; 10'h174:font_rom=8'h73; 10'h175:font_rom=8'h63; 10'h176:font_rom=8'h63; 10'h178:font_rom=8'h1c;
            10'h179:font_rom=8'h36; 10'h17a:font_rom=8'h63; 10'h17b:font_rom=8'h63; 10'h17c:font_rom=8'h63; 10'h17d:font_rom=8'h36; 10'h17e:font_rom=8'h1c;
            10'h180:font_rom=8'h3f; 10'h181:font_rom=8'h66; 10'h182:font_rom=8'h66; 10'h183:font_rom=8'h3e; 10'h184:font_rom=8'h06; 10'h185:font_rom=8'h06;
            10'h186:font_rom=8'h0f; 10'h188:font_rom=8'h1e; 10'h189:font_rom=8'h33; 10'h18a:font_rom=8'h33; 10'h18b:font_rom=8'h33; 10'h18c:font_rom=8'h3b;
            10'h18d:font_rom=8'h1e; 10'h18e:font_rom=8'h38; 10'h190:font_rom=8'h3f; 10'h191:font_rom=8'h66; 10'h192:font_rom=8'h66; 10'h193:font_rom=8'h3e;
            10'h194:font_rom=8'h36; 10'h195:font_rom=8'h66; 10'h196:font_rom=8'h67; 10'h198:font_rom=8'h1e; 10'h199:font_rom=8'h33; 10'h19a:font_rom=8'h07;
            10'h19b:font_rom=8'h0e; 10'h19c:font_rom=8'h38; 10'h19d:font_rom=8'h33; 10'h19e:font_rom=8'h1e; 10'h1a0:font_rom=8'h3f; 10'h1a1:font_rom=8'h2d;
            10'h1a2:font_rom=8'h0c; 10'h1a3:font_rom=8'h0c; 10'h1a4:font_rom=8'h0c; 10'h1a5:font_rom=8'h0c; 10'h1a6:font_rom=8'h1e; 10'h1a8:font_rom=8'h33;
            10'h1a9:font_rom=8'h33; 10'h1aa:font_rom=8'h33; 10'h1ab:font_rom=8'h33; 10'h1ac:font_rom=8'h33; 10'h1ad:font_rom=8'h33; 10'h1ae:font_rom=8'h3f;
            10'h1b0:font_rom=8'h33; 10'h1b1:font_rom=8'h33; 10'h1b2:font_rom=8'h33; 10'h1b3:font_rom=8'h33; 10'h1b4:font_rom=8'h33; 10'h1b5:font_rom=8'h1e;
            10'h1b6:font_rom=8'h0c; 10'h1b8:font_rom=8'h63; 10'h1b9:font_rom=8'h63; 10'h1ba:font_rom=8'h63; 10'h1bb:font_rom=8'h6b; 10'h1bc:font_rom=8'h7f;
            10'h1bd:font_rom=8'h77; 10'h1be:font_rom=8'h63; 10'h1c0:font_rom=8'h63; 10'h1c1:font_rom=8'h63; 10'h1c2:font_rom=8'h36; 10'h1c3:font_rom=8'h1c;
            10'h1c4:font_rom=8'h1c; 10'h1c5:font_rom=8'h36; 10'h1c6:font_rom=8'h63; 10'h1c8:font_rom=8'h33; 10'h1c9:font_rom=8'h33; 10'h1ca:font_rom=8'h33;
            10'h1cb:font_rom=8'h1e; 10'h1cc:font_rom=8'h0c; 10'h1cd:font_rom=8'h0c; 10'h1ce:font_rom=8'h1e; 10'h1d0:font_rom=8'h7f; 10'h1d1:font_rom=8'h63;
            10'h1d2:font_rom=8'h31; 10'h1d3:font_rom=8'h18; 10'h1d4:font_rom=8'h4c; 10'h1d5:font_rom=8'h66; 10'h1d6:font_rom=8'h7f; 10'h1d8:font_rom=8'h1e;
            10'h1d9:font_rom=8'h06; 10'h1da:font_rom=8'h06; 10'h1db:font_rom=8'h06; 10'h1dc:font_rom=8'h06; 10'h1dd:font_rom=8'h06; 10'h1de:font_rom=8'h1e;
            10'h1e0:font_rom=8'h03; 10'h1e1:font_rom=8'h06; 10'h1e2:font_rom=8'h0c; 10'h1e3:font_rom=8'h18; 10'h1e4:font_rom=8'h30; 10'h1e5:font_rom=8'h60;
            10'h1e6:font_rom=8'h40; 10'h1e8:font_rom=8'h1e; 10'h1e9:font_rom=8'h18; 10'h1ea:font_rom=8'h18; 10'h1eb:font_rom=8'h18; 10'h1ec:font_rom=8'h18;
            10'h1ed:font_rom=8'h18; 10'h1ee:font_rom=8'h1e; 10'h1f0:font_rom=8'h08; 10'h1f1:font_rom=8'h1c; 10'h1f2:font_rom=8'h36; 10'h1f3:font_rom=8'h63;
            10'h1ff:font_rom=8'hff; 10'h200:font_rom=8'h0c; 10'h201:font_rom=8'h0c; 10'h202:font_rom=8'h18; 10'h20a:font_rom=8'h1e; 10'h20b:font_rom=8'h30;
            10'h20c:font_rom=8'h3e; 10'h20d:font_rom=8'h33; 10'h20e:font_rom=8'h6e; 10'h210:font_rom=8'h07; 10'h211:font_rom=8'h06; 10'h212:font_rom=8'h06;
            10'h213:font_rom=8'h3e; 10'h214:font_rom=8'h66; 10'h215:font_rom=8'h66; 10'h216:font_rom=8'h3b; 10'h21a:font_rom=8'h1e; 10'h21b:font_rom=8'h33;
            10'h21c:font_rom=8'h03; 10'h21d:font_rom=8'h33; 10'h21e:font_rom=8'h1e; 10'h220:font_rom=8'h38; 10'h221:font_rom=8'h30; 10'h222:font_rom=8'h30;
            10'h223:font_rom=8'h3e; 10'h224:font_rom=8'h33; 10'h225:font_rom=8'h33; 10'h226:font_rom=8'h6e; 10'h22a:font_rom=8'h1e; 10'h22b:font_rom=8'h33;
            10'h22c:font_rom=8'h3f; 10'h22d:font_rom=8'h03; 10'h22e:font_rom=8'h1e; 10'h230:font_rom=8'h1c; 10'h231:font_rom=8'h36; 10'h232:font_rom=8'h06;
            10'h233:font_rom=8'h0f; 10'h234:font_rom=8'h06; 10'h235:font_rom=8'h06; 10'h236:font_rom=8'h0f; 10'h23a:font_rom=8'h6e; 10'h23b:font_rom=8'h33;
            10'h23c:font_rom=8'h33; 10'h23d:font_rom=8'h3e; 10'h23e:font_rom=8'h30; 10'h23f:font_rom=8'h1f; 10'h240:font_rom=8'h07; 10'h241:font_rom=8'h06;
            10'h242:font_rom=8'h36; 10'h243:font_rom=8'h6e; 10'h244:font_rom=8'h66; 10'h245:font_rom=8'h66; 10'h246:font_rom=8'h67; 10'h248:font_rom=8'h0c;
            10'h24a:font_rom=8'h0e; 10'h24b:font_rom=8'h0c; 10'h24c:font_rom=8'h0c; 10'h24d:font_rom=8'h0c; 10'h24e:font_rom=8'h1e; 10'h250:font_rom=8'h30;
            10'h252:font_rom=8'h30; 10'h253:font_rom=8'h30; 10'h254:font_rom=8'h30; 10'h255:font_rom=8'h33; 10'h256:font_rom=8'h33; 10'h257:font_rom=8'h1e;
            10'h258:font_rom=8'h07; 10'h259:font_rom=8'h06; 10'h25a:font_rom=8'h66; 10'h25b:font_rom=8'h36; 10'h25c:font_rom=8'h1e; 10'h25d:font_rom=8'h36;
            10'h25e:font_rom=8'h67; 10'h260:font_rom=8'h0e; 10'h261:font_rom=8'h0c; 10'h262:font_rom=8'h0c; 10'h263:font_rom=8'h0c; 10'h264:font_rom=8'h0c;
            10'h265:font_rom=8'h0c; 10'h266:font_rom=8'h1e; 10'h26a:font_rom=8'h33; 10'h26b:font_rom=8'h7f; 10'h26c:font_rom=8'h7f; 10'h26d:font_rom=8'h6b;
            10'h26e:font_rom=8'h63; 10'h272:font_rom=8'h1f; 10'h273:font_rom=8'h33; 10'h274:font_rom=8'h33; 10'h275:font_rom=8'h33; 10'h276:font_rom=8'h33;
            10'h27a:font_rom=8'h1e; 10'h27b:font_rom=8'h33; 10'h27c:font_rom=8'h33; 10'h27d:font_rom=8'h33; 10'h27e:font_rom=8'h1e; 10'h282:font_rom=8'h3b;
            10'h283:font_rom=8'h66; 10'h284:font_rom=8'h66; 10'h285:font_rom=8'h3e; 10'h286:font_rom=8'h06; 10'h287:font_rom=8'h0f; 10'h28a:font_rom=8'h6e;
            10'h28b:font_rom=8'h33; 10'h28c:font_rom=8'h33; 10'h28d:font_rom=8'h3e; 10'h28e:font_rom=8'h30; 10'h28f:font_rom=8'h78; 10'h292:font_rom=8'h3b;
            10'h293:font_rom=8'h6e; 10'h294:font_rom=8'h66; 10'h295:font_rom=8'h06; 10'h296:font_rom=8'h0f; 10'h29a:font_rom=8'h3e; 10'h29b:font_rom=8'h03;
            10'h29c:font_rom=8'h1e; 10'h29d:font_rom=8'h30; 10'h29e:font_rom=8'h1f; 10'h2a0:font_rom=8'h08; 10'h2a1:font_rom=8'h0c; 10'h2a2:font_rom=8'h3e;
            10'h2a3:font_rom=8'h0c; 10'h2a4:font_rom=8'h0c; 10'h2a5:font_rom=8'h2c; 10'h2a6:font_rom=8'h18; 10'h2aa:font_rom=8'h33; 10'h2ab:font_rom=8'h33;
            10'h2ac:font_rom=8'h33; 10'h2ad:font_rom=8'h33; 10'h2ae:font_rom=8'h6e; 10'h2b2:font_rom=8'h33; 10'h2b3:font_rom=8'h33; 10'h2b4:font_rom=8'h33;
            10'h2b5:font_rom=8'h1e; 10'h2b6:font_rom=8'h0c; 10'h2ba:font_rom=8'h63; 10'h2bb:font_rom=8'h6b; 10'h2bc:font_rom=8'h7f; 10'h2bd:font_rom=8'h7f;
            10'h2be:font_rom=8'h36; 10'h2c2:font_rom=8'h63; 10'h2c3:font_rom=8'h36; 10'h2c4:font_rom=8'h1c; 10'h2c5:font_rom=8'h36; 10'h2c6:font_rom=8'h63;
            10'h2ca:font_rom=8'h33; 10'h2cb:font_rom=8'h33; 10'h2cc:font_rom=8'h33; 10'h2cd:font_rom=8'h3e; 10'h2ce:font_rom=8'h30; 10'h2cf:font_rom=8'h1f;
            10'h2d2:font_rom=8'h3f; 10'h2d3:font_rom=8'h19; 10'h2d4:font_rom=8'h0c; 10'h2d5:font_rom=8'h26; 10'h2d6:font_rom=8'h3f; 10'h2d8:font_rom=8'h38;
            10'h2d9:font_rom=8'h0c; 10'h2da:font_rom=8'h0c; 10'h2db:font_rom=8'h07; 10'h2dc:font_rom=8'h0c; 10'h2dd:font_rom=8'h0c; 10'h2de:font_rom=8'h38;
            10'h2e0:font_rom=8'h18; 10'h2e1:font_rom=8'h18; 10'h2e2:font_rom=8'h18; 10'h2e4:font_rom=8'h18; 10'h2e5:font_rom=8'h18; 10'h2e6:font_rom=8'h18;
            10'h2e8:font_rom=8'h07; 10'h2e9:font_rom=8'h0c; 10'h2ea:font_rom=8'h0c; 10'h2eb:font_rom=8'h38; 10'h2ec:font_rom=8'h0c; 10'h2ed:font_rom=8'h0c;
            10'h2ee:font_rom=8'h07; 10'h2f0:font_rom=8'h6e; 10'h2f1:font_rom=8'h3b;
            10'h2f8:font_rom=8'h66; 10'h2f9:font_rom=8'hff; 10'h2fa:font_rom=8'hff; 10'h2fb:font_rom=8'hff; 10'h2fc:font_rom=8'h7e; 10'h2fd:font_rom=8'h3c; 10'h2fe:font_rom=8'h18;   // glyph 127: heart (lives)
            default:font_rom=8'h00;
        endcase end
    endfunction
    function [6:0] glyph;
        input [6:0] c;
        begin glyph=(c>=7'd32)?c-7'd32:7'd0; end
    endfunction


    // =====================================================================
    // Spell effect shapes (Yichun's v7 shaders, render() / fx_* in the model)
    // {alpha[1:0], hit, rgb[11:0]} for offsets dx,dy from the effect centre, ax,ay = |dx|,|dy|,
    // r = max + min/2. Later conditions override earlier ones, as in the original functions.
    // =====================================================================
    function signed [8:0] zig;input [2:0] v;
        case(v)3'd0:zig=-9'sd4;3'd1:zig=-9'sd2;3'd2:zig=9'sd0;3'd3:zig=9'sd2;3'd4:zig=9'sd4;3'd5:zig=9'sd2;
            3'd6:zig=9'sd0;default:zig=-9'sd2;endcase
    endfunction
    function [14:0] fx_proj;
        input [3:0] id;input [9:0] r;input [8:0] ax,ay;input signed [8:0] dx,dy;input [6:0] t;input rev;
        reg hit,tail;reg [1:0] a;reg [11:0] c;
        begin
            tail=rev?(dx>9'sd0):(dx<9'sd0);hit=0;a=0;c=12'hfff;
            case(id)
                4'd1:begin  // Spark: white-hot star, amber corona, broken gold wake
                    if(r<11)begin hit=1;a=(r<6)?2'd3:2'd1;c=(r<4)?12'hfff:12'hfc7;end
                    if((ax<2&&ay<16)||(ay<2&&ax<16)||(ax==ay&&ax<8))begin hit=1;a=3;c=12'hffe;end
                    if(tail&&ax<34&&ay<4&&dx[2:0]!=t[2:0])begin hit=1;a=(ax<20)?2'd2:2'd1;c=12'hfb5;end
                end
                4'd2:begin  // Fireball: round core, layered glow, flickering flame ribbons
                    if(r<18)begin hit=1;a=(r<11)?2'd3:(r<14)?2'd2:2'd1;
                        c=(r<5)?12'hfff:(r<9)?12'hffb:(r<13)?12'hfa4:12'hf52;end
                    if(tail&&ax<46&&ay<8&&((ax[2:0]^t[2:0])>ay[2:0]))begin hit=1;a=(ax<28)?2'd2:2'd1;
                        c=(ay<3)?12'hfc6:12'hf63;end
                end
                4'd3:begin  // Frost: crystalline six-axis shard, cyan halo, glints
                    if(ax+ay<16)begin hit=1;a=(ax+ay<11)?2'd2:2'd1;c=12'h6cf;end
                    if((ax<2&&ay<22)||(ay<2&&ax<18)||(ax==ay&&ax<13))begin hit=1;a=3;c=12'hdff;end
                    if((ax==8&&ay<4)||(ay==8&&ax<4)||(ax+ay==18&&ax[1:0]==t[1:0]))begin hit=1;a=2;c=12'h8ef;end
                end
                4'd4:begin  // Thunder: jagged electric arc, violet edge
                    if(ay<30&&dx>=zig(dy[4:2]^t[2:0])-3&&dx<=zig(dy[4:2]^t[2:0])+3)begin hit=1;a=(ax<5)?2'd3:2'd1;
                        c=t[0]?12'hfff:12'hc9f;end
                    if((ay==10||ay==11)&&ax<17)begin hit=1;a=2;c=12'hb8f;end
                    if(r<10)begin hit=1;a=1;c=12'h85e;end
                end
                4'd6:begin  // Hex: rotating diamond rune, orbiting sparks
                    if(ax+ay<12)begin hit=1;a=(ax+ay<6)?2'd3:2'd1;c=(ax+ay<4)?12'hfdf:12'ha4e;end
                    if((ax+ay>=16&&ax+ay<19)||(ax+ay==25&&(dx[2:0]^dy[2:0])==t[2:0]))begin hit=1;a=2;c=12'he8f;end
                    if((ax==0||ay==0)&&r<28)begin hit=1;a=1;c=12'hb5f;end
                end
                4'd7:begin  // Beam: hot core, coloured rails, wake
                    if(ax<58&&ay<10)begin hit=1;a=(ay<3)?2'd3:(ay<6)?2'd2:2'd1;
                        c=(ay<2)?12'hfff:(ay<5)?12'hfbf:12'hc5e;end
                    if(ax<48&&(ay==13||ay==14)&&dx[3:0]!=t[3:0])begin hit=1;a=1;c=12'hf8f;end
                end
                4'd12:begin // Stupefy (defence): red stunning bolt, Spark shape
                    if(r<11)begin hit=1;a=(r<6)?2'd3:2'd1;c=(r<4)?12'hfff:12'hf66;end
                    if((ax<2&&ay<16)||(ay<2&&ax<16)||(ax==ay&&ax<8))begin hit=1;a=3;c=12'hfcc;end
                    if(tail&&ax<34&&ay<4&&dx[2:0]!=t[2:0])begin hit=1;a=(ax<20)?2'd2:2'd1;c=12'hf33;end
                end
                4'd13:begin // Expelliarmus (defence): scarlet bolt, Fireball shape
                    if(r<18)begin hit=1;a=(r<11)?2'd3:(r<14)?2'd2:2'd1;
                        c=(r<5)?12'hfff:(r<9)?12'hfdd:(r<13)?12'hf66:12'hd22;end
                    if(tail&&ax<46&&ay<8&&((ax[2:0]^t[2:0])>ay[2:0]))begin hit=1;a=(ax<28)?2'd2:2'd1;
                        c=(ay<3)?12'hf88:12'hc22;end
                end
                4'd8:begin  // Meteor: faceted rock, incandescent rim, ember tail
                    if(r<22)begin hit=1;a=(r<14)?2'd3:(r<18)?2'd2:2'd1;
                        c=(r<7)?12'h975:(r<11)?12'hc96:(r<16)?12'hffc:12'hf73;end
                    if(tail&&ax<52&&ay<12&&((dx[2:0]^dy[2:0]^t[2:0])>ay[2:0]))begin hit=1;a=(ax<32)?2'd2:2'd1;
                        c=(ay<4)?12'hfd8:12'hf64;end
                end
                default:;
            endcase
            fx_proj={a,hit,c};
        end
    endfunction
    function [14:0] fx_impact;
        input [3:0] id;input [9:0] r;input [5:0] rad;input [8:0] ax,ay;input signed [8:0] dx,dy;input [6:0] t;
        reg hit;reg [1:0] a;reg [11:0] c;reg [9:0] rim;
        begin
            rim={4'd0,rad};hit=0;a=0;
            case(id)4'd1:c=12'hffc;4'd2:c=12'hf84;4'd3:c=12'h9ef;4'd4:c=12'hdbf;4'd6:c=12'he6f;4'd7:c=12'hf9f;
                4'd8:c=12'hfb6;FX_FIZZLE:c=12'h999;4'd12:c=12'hf66;4'd13:c=12'hf55;default:c=12'h8ef;endcase
            if(r+4>=rim&&r<rim+4)begin hit=1;a=(r+1>=rim&&r<rim+2)?2'd3:2'd1;end
            if(r<7&&rad<24)begin hit=1;a=3;c=12'hfff;end
            case(id)
                4'd3:if((ax<2||ay<2||ax==ay)&&r<rim+14)begin hit=1;a=2;c=12'hcff;end
                4'd4:if(ay<rim+12&&(dx==zig(dy[4:2])||dx==zig(dy[4:2])+1))begin hit=1;a=3;c=12'hfff;end
                4'd6:if((ax+ay>=rim&&ax+ay<rim+3)||(ax==ay&&r<rim))begin hit=1;a=2;end
                4'd7:if(ay<3&&ax<rim+24)begin hit=1;a=3;c=12'hfff;end
                default:if((ax==ay||ax<2||ay<2)&&r>rim&&r<rim+10)begin hit=1;a=2;end
            endcase
            // sparse ejected particles outside the main ring
            if(r>rim+5&&r<rim+20&&((dx[3:0]^t[3:0])==4'd0)&&(dy[2:0]==t[2:0]))begin hit=1;a=2;end
            fx_impact={a,hit,c};
        end
    endfunction
    function [14:0] fx_aura;
        input [3:0] id;input [9:0] r;input [8:0] ax,ay;input signed [8:0] dx,dy;input [6:0] t;
        reg hit;reg [1:0] a;reg [11:0] c;
        begin
            hit=0;a=0;c=12'h8ef;
            case(id)
                4'd0,FX_VICTORY:begin   // shield (cyan) / victory (gold): two rings, rotating glints
                    if((r>=48&&r<54)||(r>=60&&r<63))begin hit=1;a=(r>=49&&r<52)?2'd3:2'd1;
                        c=(id==4'd0)?12'h8ef:12'hfd6;end
                    if(r>=52&&r<61&&(dx[3:0]^dy[3:0])==t[3:0])begin hit=1;a=2;c=(id==4'd0)?12'hfff:12'hffe;end
                end
                4'd5:begin              // heal: cross, green orbit, rising motes
                    if((ax<5&&ay<31)||(ay<5&&ax<25))begin hit=1;a=3;c=12'hbfc;end
                    if(r>=42&&r<46)begin hit=1;a=1;c=12'h5f9;end
                    if(ax<43&&ay<62&&(dx[3:0]==4'd3||dx[3:0]==4'd4)&&((dy[3:0]+t[3:0])<2))begin hit=1;a=2;c=12'haff;end
                end
                4'd9:begin              // mana: blue globe, orbiting diamond sparks
                    if((r>=27&&r<33)||(r>=47&&r<50))begin hit=1;a=(r<31)?2'd2:2'd1;c=12'h8bf;end
                    if((ax+ay<12)||(ax+ay==44&&(dx[2:0]^t[2:0])==3'd0))begin hit=1;a=3;c=12'hcef;end
                end
                default:;
            endcase
            fx_aura={a,hit,c};
        end
    endfunction

    // =====================================================================
    // Pixel pipeline (12 stages)
    //   Q1  shaken x, background sample position, text address, menu/practice/defence regions,
    //       big-letter glyph position (menu title, defence banner, practice digit)
    //   Q2  local coordinates (background banks, sprites, shields, platforms, effect, curse orb),
    //       text read; defence: every slot's sprite box and badge box (8 in parallel)
    //   Q3  background addresses, sprite selection, effect offsets, distances; defence: front and
    //       back monster layer (first two slots hit), badge slot, rune digit glyph on the badge
    //   Q4  background reads, sprite address, effect radius, canvas reads; monster ROM addresses
    //       (tight packing: base + row*width + col), dissolve threshold, badge radius and HP pips
    //   Q5  bilinear step 1 (palette, horizontal), sprite reads, monster ROM reads (both BRAM
    //       ports), effect shape, curse orb shape, UI colour
    //   Q6  bilinear step 2 (vertical), sprite palette and tint, monster palette and dissolve
    //   Q7  glow / fire flicker / dark tint / flash, platforms, monster effects, layer choice
    //   Q8  sprites (alpha) and monsters  Q9  shields  Q10 spell effect (alpha), curse orb
    //   Q11 Patronum wave     Q12 interface panels (opaque or 3/4 see-through), vignette, text
    // =====================================================================
    // ---------------- Q1 ----------------
    wire signed [11:0] xsh=$signed({2'b00,x})-{{8{d_shk[3]}},d_shk};
    wire [9:0] xs_w=xsh[11]?10'd0:(xsh>12'sd639)?10'd639:xsh[9:0];
    wire [5:0] wv0=f_idle[6:1]+y[8:3];                              // menu lake: rippling reflection
    wire [5:0] wv=wv0[5]?6'd63-wv0:wv0;
    wire signed [11:0] xwv=$signed({2'b00,x})+$signed({10'd0,wv[4:3]})-12'sd2;
    wire [9:0] xw_w=xwv[11]?10'd0:(xwv>12'sd639)?10'd639:xwv[9:0];
    wire [6:0] vrow=y[8:2];
    wire vlast=(vrow==7'd119);
    reg [9:0] q1_x,q1_y,q1_xs,q1_bx;reg [10:0] q1_la;reg [5:0] q1_ye,q1_yo;reg [2:0] q1_fy;
    // menu, practice and defence regions, q1_rg (resolved in Q5)
    localparam [3:0] RG_NONE=4'd0,RG_TINT=4'd1,RG_OPT_DIM=4'd2,RG_OPT_FILL=4'd3,RG_TRANS=4'd4,
        RG_CANVAS=4'd5,RG_THUMB=4'd6,RG_BOX=4'd7,RG_FRAME=4'd8,RG_HEADER=4'd9,RG_BAND=4'd10,RG_LINE=4'd11,
        RG_DCANVAS=4'd12,RG_DFRAME=4'd13,RG_BOSS_ON=4'd14,RG_BOSS_OFF=4'd15;
    // defence banner: 32x32 px characters at y 176..207 from d_bx0
    wire bn_on=(d_bid!=4'd0)&&(y>=10'd176)&&(y<10'd208)&&(x>=d_bx0)&&(x<d_bx1);
    // v12 duel: see-through band behind the grade banner (not over the P1 status box)
    wire gb_on=scr_duel&&(d_bid!=4'd0)&&(y>=10'd168)&&(y<10'd216)&&!((x>=10'd352)&&(x<10'd608)&&(y>=10'd200));
    wire [9:0] bn_dx=x-d_bx0,bn_dy=y-10'd176;
    // menu option boxes x 40..599: Wizard Duel y 282..325, Rune Practice 330..373, Dark Arts Defence 378..421
    wire ob_x=(x>=10'd40)&&(x<10'd600),ob_xi=(x>=10'd42)&&(x<10'd598);
    wire ob_y0=(y>=10'd282)&&(y<10'd326),ob_y0i=(y>=10'd284)&&(y<10'd324);
    wire ob_y1=(y>=10'd330)&&(y<10'd374),ob_y1i=(y>=10'd332)&&(y<10'd372);
    wire ob_y2=(y>=10'd378)&&(y<10'd422),ob_y2i=(y>=10'd380)&&(y<10'd420);
    wire ob_sel=ob_y2?(f_sel==2'd2):ob_y1?(f_sel==2'd1):(f_sel==2'd0);
    // practice: canvas (28x28 cells of 12 px at (32,64)), result box, digit (8x8 glyph x12), thumbnail (x3),
    // see-through panels behind the status text
    wire pr_cvo=(x>=10'd30)&&(x<10'd370)&&(y>=10'd62)&&(y<10'd402),pr_cvi=(x>=10'd32)&&(x<10'd368)&&(y>=10'd64)&&(y<10'd400);
    wire pr_bxo=(x>=10'd400)&&(x<10'd512)&&(y>=10'd84)&&(y<10'd196),pr_bxi=(x>=10'd402)&&(x<10'd510)&&(y>=10'd86)&&(y<10'd194);
    wire pr_tho=(x>=10'd400)&&(x<10'd488)&&(y>=10'd322)&&(y<10'd410),pr_thi=(x>=10'd402)&&(x<10'd486)&&(y>=10'd324)&&(y<10'd408);
    wire pr_dig=(x>=10'd408)&&(x<10'd504)&&(y>=10'd92)&&(y<10'd188);
    wire pr_pnl=((x>=10'd392)&&(x<10'd632)&&(y>=10'd56)&&(y<10'd420))||((x>=10'd8)&&(x<10'd632)&&(y>=10'd424)&&(y<10'd472));
    wire [9:0] pr_ncx=x-10'd32,pr_ncy=y-10'd64,pr_ddx=x-10'd408,pr_ddy=y-10'd92,pr_tdx=x-10'd402,pr_tdy=y-10'd324;
    // defence: rune preview (28x28 cells of 3 px at (542,326), 2 px frame), boss HP bar (12 x 16 px at (400,20))
    wire df_cvi=(x>=10'd542)&&(x<10'd626)&&(y>=10'd326)&&(y<10'd410),df_cvo=(x>=10'd540)&&(x<10'd628)&&(y>=10'd324)&&(y<10'd412);
    wire [9:0] df_tdx=x-10'd542,df_tdy=y-10'd326,bb_dx=x-10'd400;
    wire df_bb=d_bossbar&&(y>=10'd20)&&(y<10'd28)&&(x>=10'd400)&&(x<10'd592);
    wire df_bgap=(bb_dx[3:0]>=4'd14);
    wire df_bon=({1'b0,bb_dx[7:4]}<{1'b0,d_bhp});
    // start menu: card of this x range (0: x<216, 1: x<424, 2), local position in it (selected card lifted
    // 16 px), twinkling stars, the gold divider under the title, key caps of the footer
    wire [1:0] mk=(x<10'd216)?2'd0:(x<10'd424)?2'd1:2'd2;
    wire mksel=(f_sel==mk);
    wire signed [10:0] m_lx=$signed({1'b0,x})-((mk==2'd0)?11'sd16:(mk==2'd1)?11'sd224:11'sd432);
    wire signed [10:0] m_ly=$signed({1'b0,y})-(mksel?11'sd96:11'sd112);
    reg [1:0] m_star,m_div;integer mi_;
    // UI kit: gold divider (2 px, diamond at x 320): menu footer 441, duel 21, practice 48, defence 33
    wire [9:0] div_y=scr_mc?10'd441:scr_set?10'd56:scr_duel?10'd21:scr_prac?10'd48:10'd33;
    // UI v3 plaque frame of a box [x0,x1)x[y0,y1): {inside, gold corner cap (cx+cy<=4), ring 0..2 (3 = fill)}
    function [3:0] ring3;input [9:0] px,py,x0,y0,x1,y1;
        reg [9:0] cx,cy;reg [1:0] m;
        begin
            cx=((px-x0)<(x1-10'd1-px))?px-x0:x1-10'd1-px;cy=((py-y0)<(y1-10'd1-py))?py-y0:y1-10'd1-py;
            m=((cx<10'd3)||(cy<10'd3))?((cx<cy)?cx[1:0]:cy[1:0]):2'd3;
            ring3={(px>=x0)&&(px<x1)&&(py>=y0)&&(py<y1),(cx+cy<=10'd4),m};
        end
    endfunction
    // parchment strip [x0,x1)x[y0,y1): {on (corners cut, cx+cy>=3), edge distance clipped to 15}
    // = st_m / st_d in Q2 from these Q1 parts: the distance to the nearer edge in x or y, clipped to 15
    function [3:0] edist;input [9:0] p,p0,p1;
        reg [9:0] c;
        begin c=((p-p0)<(p1-10'd1-p))?p-p0:p1-10'd1-p;edist=(c>10'd15)?4'd15:c[3:0]; end
    endfunction
    wire s_xin=(x>=10'd8)&&(x<10'd632),s_ymin=(y>=10'd324)&&(y<10'd372),s_ydin=(y>=10'd414)&&(y<10'd434);
    wire [3:0] s_cx=edist(x,10'd8,10'd632),s_cym=edist(y,10'd324,10'd372),s_cyd=edist(y,10'd414,10'd434);
    // v12 settings / manual parchment panel [32,608)x[24,456): the same clipped edge distances
    wire s_pin=(x>=10'd32)&&(x<10'd608)&&(y>=10'd24)&&(y<10'd456);
    wire [3:0] s_pcx=edist(x,10'd32,10'd608),s_pcy=edist(y,10'd24,10'd456);
    // v12 settings buttons (ui_pages.BTN_*): [176,464) x [138,182) and, in a game, [202,246); the selected
    // one crimson with a light gold edge, the other dark ink with a dark gold edge
    wire s_bk=(y>=10'd202);
    wire s_bin=scr_set&&!f_set_man&&(x>=10'd176)&&(x<10'd464)&&
               (((y>=10'd138)&&(y<10'd182))||(f_set_in&&(y>=10'd202)&&(y<10'd246)));
    wire [3:0] s_bcx=edist(x,10'd176,10'd464),s_bcy=s_bk?edist(y,10'd202,10'd246):edist(y,10'd138,10'd182);
    wire s_bsel=(s_bk==(f_set_in&&f_set_sel));
    // start menu card (192x224, lifted 16 px when selected): the same clipped edge distances
    wire [3:0] mc_x=(mk==2'd0)?edist(x,10'd16,10'd208):(mk==2'd1)?edist(x,10'd224,10'd416):edist(x,10'd432,10'd624);
    wire [3:0] mc_y=mksel?edist(y,10'd96,10'd320):edist(y,10'd112,10'd336);
    // Timing (v11.1): ring3() in one stage was 11-13 logic levels (WNS -0.42 ns). It is split in two:
    // Q1 registers ring3a() = {inside, cx and cy clipped to 7} per box, Q2 finishes with ring3b().
    // Clipping at 7 keeps every result of ring3() inside the box (corner needs cx+cy<=4, the ring
    // cx<3 or cy<3); q2_prs is only read on RG_FRAME pixels, which always lie inside a box.
    function [6:0] ring3a;input [9:0] px,py,x0,y0,x1,y1;
        reg [9:0] cx,cy;
        begin
            cx=((px-x0)<(x1-10'd1-px))?px-x0:x1-10'd1-px;cy=((py-y0)<(y1-10'd1-py))?py-y0:y1-10'd1-py;
            ring3a={(px>=x0)&&(px<x1)&&(py>=y0)&&(py<y1),(cx>10'd7)?3'd7:cx[2:0],(cy>10'd7)?3'd7:cy[2:0]};
        end
    endfunction
    function [3:0] ring3b;input [6:0] a;   // = ring3() from ring3a()
        reg [2:0] cx,cy;
        begin
            cx=a[5:3];cy=a[2:0];
            ring3b={a[6],({1'b0,cx}+{1'b0,cy}<=4'd4),((cx<3'd3)||(cy<3'd3))?((cx<cy)?cx[1:0]:cy[1:0]):2'd3};
        end
    endfunction
    wire [6:0] pr_a0=ring3a(x,y,10'd29,10'd61,10'd371,10'd403),pr_a1=ring3a(x,y,10'd399,10'd83,10'd513,10'd197),
               pr_a2=ring3a(x,y,10'd399,10'd321,10'd489,10'd411),pr_a3=ring3a(x,y,10'd392,10'd56,10'd632,10'd420),
               pr_a4=ring3a(x,y,10'd8,10'd424,10'd632,10'd472);
    // start menu title ROM (320x80 at (160,8)) and its 2 px shadow: addresses ty*320 + tx
    wire [9:0] tt_x=x-10'd160,tt_y=y-10'd8,ts_x=x-10'd162,ts_y=y-10'd10;
    wire tt_in=scr_menu&&(x>=10'd160)&&(x<10'd480)&&(y>=10'd8)&&(y<10'd88);
    wire ts_in=scr_menu&&(x>=10'd162)&&(x<10'd482)&&(y>=10'd10)&&(y<10'd90);
    wire [14:0] tt_a={tt_y[6:0],8'd0}+{2'd0,tt_y[6:0],6'd0}+{5'd0,tt_x};
    wire [14:0] ts_a={ts_y[6:0],8'd0}+{2'd0,ts_y[6:0],6'd0}+{5'd0,ts_x};
    // footer key caps (ui_v3_tables.py): cap x0 and width by x range, 20 px high from y 446
    // Timing (v11.1): this chain was 15 logic levels in one stage (WNS -1.19 ns). Q1 now registers the
    // distances to the cap's left and right edge and the clipped y distance; Q2 computes kc_cx, kc_on, kc_edge and
    // q2_key (same latency as before: q2_key belongs to the same pixel as q2_star).
    reg [9:0] k_x0,k_xe;reg k_any;
    always @*begin
        k_x0=10'd1023;k_xe=10'd126;k_any=1'b0;          // first and last pixel of the cap
        if(x<10'd22);
        else if(x<10'd83)begin k_x0=10'd22;k_xe=10'd82;k_any=1'b1;end
        else if(x<10'd156);
        else if(x<10'd207)begin k_x0=10'd156;k_xe=10'd206;k_any=1'b1;end
        else if(x<10'd264);
        else if(x<10'd333)begin k_x0=10'd264;k_xe=10'd332;k_any=1'b1;end
        else if(x<10'd396);
        else if(x<10'd445)begin k_x0=10'd396;k_xe=10'd444;k_any=1'b1;end
        else if(x<10'd510);
        else if(x<10'd555)begin k_x0=10'd510;k_xe=10'd554;k_any=1'b1;end
    end
    // kc_xr = (width-1) - local x, modulo 128 as before
    wire [9:0] kc_x=x-k_x0,kc_xr=k_xe-x,kc_y=y-10'd446;
    wire [4:0] kc_cy=(kc_y[4:0]<5'd19-kc_y[4:0])?kc_y[4:0]:5'd19-kc_y[4:0];
    wire kc_in=scr_mc&&k_any&&(y>=10'd446)&&(y<10'd466);
    // UI kit: corner zones (10 px) of the framed panels, where the frame turns gold
    function czone;input [9:0] px,py,x0,y0,x1,y1;
        czone=(px>=x0)&&(px<x1)&&(py>=y0)&&(py<y1)&&((px<x0+10'd10)||(px>=x1-10'd10))&&((py<y0+10'd10)||(py>=y1-10'd10));
    endfunction
    wire k_corn=scr_def&&czone(x,y,10'd540,10'd324,10'd628,10'd412);
    // UI kit: bevelled bars (lit top row, shaded bottom row, 25/50/75% ticks on the HP bars)
    wire k_btop=scr_duel?((y==10'd228)||(y==10'd52)||(y==10'd244)||(y==10'd68)):(y==10'd20);
    wire k_bbot=scr_duel?((y==10'd235)||(y==10'd59)||(y==10'd251)||(y==10'd75)):(y==10'd27);
    wire [9:0] k_hx=(y<10'd128)?x-10'd64:x-10'd400;
    wire k_tick=scr_duel&&(((y>=10'd228)&&(y<10'd236))||((y>=10'd52)&&(y<10'd60)))&&
                ((k_hx==10'd36)||(k_hx==10'd72)||(k_hx==10'd108));
    reg signed [10:0] sdx,sdy,kx,ky,kcx,kcy;reg [10:0] mdd;
    always @*begin
        m_star=2'd0;
        for(mi_=0;mi_<8;mi_=mi_+1)begin
            case(mi_)0:begin sdx=$signed({1'b0,x})-11'sd40;sdy=$signed({1'b0,y})-11'sd20;end
                1:begin sdx=$signed({1'b0,x})-11'sd600;sdy=$signed({1'b0,y})-11'sd14;end
                2:begin sdx=$signed({1'b0,x})-11'sd28;sdy=$signed({1'b0,y})-11'sd58;end
                3:begin sdx=$signed({1'b0,x})-11'sd612;sdy=$signed({1'b0,y})-11'sd52;end
                4:begin sdx=$signed({1'b0,x})-11'sd560;sdy=$signed({1'b0,y})-11'sd92;end
                5:begin sdx=$signed({1'b0,x})-11'sd84;sdy=$signed({1'b0,y})-11'sd96;end
                6:begin sdx=$signed({1'b0,x})-11'sd520;sdy=$signed({1'b0,y})-11'sd30;end
                default:begin sdx=$signed({1'b0,x})-11'sd40;sdy=$signed({1'b0,y})-11'sd100;end
            endcase
            if(d_ssz[mi_]!=2'd0&&(((sdx==0)&&(sdy>=-$signed({9'd0,d_ssz[mi_]}))&&(sdy<=$signed({9'd0,d_ssz[mi_]})))||
                                  ((sdy==0)&&(sdx>=-$signed({9'd0,d_ssz[mi_]}))&&(sdx<=$signed({9'd0,d_ssz[mi_]})))))
                m_star=(sdx==0&&sdy==0)?2'd2:2'd1;
        end
        mdd=((x>=10'd320)?{1'b0,x}-11'd320:11'd320-{1'b0,x})+((y>=div_y)?{1'b0,y}-{1'b0,div_y}:{1'b0,div_y}-{1'b0,y});
        m_div=(mdd<=11'd2)?2'd3:(mdd<=11'd6)?2'd2:(((y==div_y)||(y==div_y-10'd1))&&(x>=10'd64)&&(x<10'd576))?2'd1:2'd0;
    end
    reg [1:0] q1_mk,q1_star,q1_div;reg [6:0] q1_kx,q1_kxr;reg [4:0] q1_kcy;reg q1_kin;
    reg q1_bin,q1_bsel;reg [3:0] q1_bcx,q1_bcy;
    reg q1_sxin,q1_symin,q1_sydin,q1_spin;reg [3:0] q1_scx,q1_scym,q1_scyd,q1_mcx,q1_mcy,q1_spcx,q1_spcy;reg q1_msel,q1_corn,q1_btop,q1_bbot,q1_btick;reg signed [10:0] q1_mlx,q1_mly;
    reg [6:0] q1_pa0,q1_pa1,q1_pa2,q1_pa3,q1_pa4;reg [14:0] q1_tta,q1_tsa;reg q1_tin,q1_sin;reg [1:0] q1_ttc;
    always @(posedge clk)if(ce)begin
        q1_pa0<=pr_a0;q1_pa1<=pr_a1;q1_pa2<=pr_a2;q1_pa3<=pr_a3;q1_pa4<=pr_a4;q1_tta<=tt_a;q1_tsa<=ts_a;q1_tin<=tt_in;q1_sin<=ts_in;
        q1_ttc<=(tt_y<10'd30)?2'd0:(tt_y<10'd58)?2'd1:2'd2;
        q1_mk<=mk;q1_msel<=mksel&&scr_mc;q1_mlx<=m_lx;q1_mly<=m_ly;
        q1_star<=scr_mc?m_star:2'd0;q1_div<=m_div;
        q1_kx<=kc_x[6:0];q1_kxr<=kc_xr[6:0];q1_kcy<=kc_cy;q1_kin<=kc_in;
        q1_mcx<=mc_x;q1_mcy<=mc_y;
        q1_sxin<=s_xin;q1_symin<=s_ymin;q1_sydin<=s_ydin;q1_scx<=s_cx;q1_scym<=s_cym;q1_scyd<=s_cyd;
        q1_spin<=s_pin;q1_spcx<=s_pcx;q1_spcy<=s_pcy;
        q1_bin<=s_bin;q1_bsel<=s_bsel;q1_bcx<=s_bcx;q1_bcy<=s_bcy;
        q1_corn<=k_corn;q1_btop<=k_btop;q1_bbot<=k_bbot;q1_btick<=k_tick;
    end
    reg [3:0] q1_rg;reg q1_rgf,q1_ttl,q1_dig,q1_bn,q1_vig,q1_gb;reg [4:0] q1_tci;reg [3:0] q1_tgx,q1_tgy;
    reg [8:0] q1_ncx,q1_ncy;reg [6:0] q1_ddx,q1_ddy,q1_tdx,q1_tdy;reg signed [11:0] q1_cdx,q1_cdy;
    always @(posedge clk)if(ce)begin
        q1_x<=x;q1_y<=y;q1_xs<=xs_w;q1_la<={y[4],x};
        q1_bx<=((scr_mc||scr_def||scr_set)&&(y>=10'd256))?xw_w:xs_w;
        q1_ye<=vrow[6:1]+{5'd0,vrow[0]&&!vlast};q1_yo<=vrow[6:1];
        q1_fy<=vlast?3'd4:vrow[0]?3'd4-{1'b0,y[1:0]}:{1'b0,y[1:0]};
        if(scr_mc)                                          // dark sky behind the title, footer band
            q1_rg<=((y<10'd56)||(y>=10'd440))?RG_BAND:(y<10'd104)?RG_TINT:RG_NONE;
        else if(scr_set)                                    // settings / manual: the castle behind a dark veil
            q1_rg<=RG_BAND;
        else if(scr_prac)
            q1_rg<=pr_cvi?RG_CANVAS:pr_thi?RG_THUMB:pr_bxi?RG_BOX:     // RG_FRAME is decided in Q2
                   pr_pnl?RG_TRANS:(y<10'd48)?RG_HEADER:RG_NONE;
        else if(scr_def)
            q1_rg<=(df_bb&&!df_bgap)?(df_bon?RG_BOSS_ON:RG_BOSS_OFF):(y<10'd32)?RG_BAND:
                   (y>=10'd416)?RG_TRANS:((d_bid!=4'd0)&&(y>=10'd168)&&(y<10'd216))?RG_TRANS:
                   df_cvi?RG_DCANVAS:df_cvo?RG_DFRAME:RG_NONE;
        else q1_rg<=RG_NONE;
        q1_rgf<=scr_prac&&!pr_cvi&&!pr_thi&&!pr_bxi;        // a practice frame ring may override q1_rg
        q1_ttl<=bn_on;q1_bn<=bn_on;
        q1_tci<=bn_dx[9:5];
        q1_tgx<=bn_dx[4:1];q1_tgy<=bn_dy[4:1];            // 16x16 font at x2
        q1_dig<=scr_prac&&pr_dig;q1_ddx<=pr_ddx[6:0];q1_ddy<=pr_ddy[6:0];
        q1_ncx<=pr_ncx[8:0];q1_ncy<=pr_ncy[8:0];
        q1_tdx<=scr_def?df_tdx[6:0]:pr_tdx[6:0];q1_tdy<=scr_def?df_tdy[6:0]:pr_tdy[6:0];
        q1_cdx<=$signed({2'b00,x})-$signed({2'b00,d_cux});q1_cdy<=$signed({2'b00,y})-$signed({2'b00,d_cuy});
        q1_vig<=d_vig&&((x<10'd12)||(x>=10'd628)||(y<10'd12)||(y>=10'd468));q1_gb<=gb_on;
    end

    // ---------------- Q2 ----------------
    function [4:0] div12;   // v/12 = (v*171)>>11 for v < 336
        input [8:0] v;
        reg [16:0] m;
        begin m={8'd0,v}*17'd171;div12=m[15:11]; end
    endfunction
    function [4:0] div3;    // v/3 = (v*171)>>9 for v < 84
        input [6:0] v;
        reg [14:0] m;
        begin m={8'd0,v}*15'd171;div3=m[13:9]; end
    endfunction
    function arm;            // cursor cross arm: offsets -10..-3 and 2..9
        input signed [11:0] v;
        arm=((v>=-12'sd10)&&(v<=-12'sd3))||((v>=12'sd2)&&(v<=12'sd9));
    endfunction
    function arm_s;          // small cursor (defence rune preview): offsets -4..-2 and 2..4
        input signed [11:0] v;
        arm_s=((v>=-12'sd4)&&(v<=-12'sd2))||((v>=12'sd2)&&(v<=12'sd4));
    endfunction
    function [6:0] banner_char;
        input [3:0] b;input [4:0] i;
        reg [135:0] t;
        begin
            case(b)4'd1:t="DEFEND THE CASTLE";4'd2:t={"DARK WIZARD!",40'h2020202020};4'd3:t={"VICTORY!",72'h202020202020202020};
                4'd5:t={"PERFECT!",72'h202020202020202020};4'd6:t={"EXCELLENT!",56'h20202020202020};
                4'd7:t={"GOOD",104'h20202020202020202020202020};4'd8:t={"FAIL",104'h20202020202020202020202020};
                default:t={"GAME OVER",64'h2020202020202020};endcase
            banner_char=(i<5'd17)?t[8*(16-i)+:7]:7'h20;
        end
    endfunction
    wire [14:0] dgxm={8'd0,q1_ddx}*15'd171,dgym={8'd0,q1_ddy}*15'd171;
    wire [3:0] dgx=dgxm[13:10],dgy=dgym[13:10];          // 16x16 glyph at x6: v/6 = (v*171)>>10, v < 96
    wire signed [11:0] sx2={2'b00,q1_xs},sy2={2'b00,q1_y};
    wire [7:0] ucol=q1_bx[9:2];
    wire ulast=(ucol==8'd159);
    wire [9:0] mpx=(q1_x>=10'd352)?q1_x-10'd400:q1_x-10'd64;
    reg [9:0] q2_x,q2_y,q2_xs;reg [14:0] q2_lb,q2_plb;reg [3:0] q2_fy4;   // line buffer entry {colour,char,col} at x and x-1
    reg [6:0] q2_xe,q2_xo;reg [2:0] q2_fx,q2_fy;reg [13:0] q2_re,q2_ro;
    reg signed [11:0] q2_l1x,q2_l1y,q2_l2x,q2_l2y,q2_b0x,q2_b0y,q2_b1x,q2_b1y,q2_fdx,q2_fdy;
    reg [10:0] q2_s0x,q2_s0y,q2_s1x,q2_s1y,q2_p0y,q2_p1y;
    reg q2_ui,q2_top,q2_b0o,q2_b0i,q2_b1o,q2_b1i,q2_hb0,q2_hb1,q2_hl0,q2_hl1,q2_mb,q2_mo,q2_mi,q2_no,q2_ni;reg [9:0] q2_mpx;
    // large glyphs drawn through the text path: character, colour and glyph position
    wire [6:0] s_ch1=q1_bn?banner_char(d_bid,q1_tci):d_dch;   // big glyph character
    reg [3:0] q2_sw;reg [4:0] q2_sof;
    reg [3:0] q2_rg;reg q2_sub,q2_cur,q2_vig,q2_gb;reg [6:0] q2_sch;reg [3:0] q2_scl;reg [3:0] q2_sgx,q2_sgy;
    reg [8:0] q2_ncx,q2_ncy;reg [4:0] q2_cx,q2_cy,q2_tx,q2_ty;
    // defence: slots hit (sprite box / badge box), local sprite column (flipped) and row, badge offsets
    reg [7:0] q2_hs,q2_hb,q2_bgl;reg [5:0] q2_col[0:7],q2_row[0:7];reg [4:0] q2_blx[0:7],q2_bly[0:7],q2_bgx[0:7];
    reg [10:0] q2_ox,q2_oy;reg q2_osp;reg [1:0] q2_wa;reg q2_wsp;
    wire signed [10:0] wdy=$signed({1'b0,q1_y})-d_wy;
    wire [9:0] odx=q1_xs-d_ocx,ody=q1_y-d_ocy;
    wire [3:0] pr_r0=ring3b(q1_pa0),pr_r1=ring3b(q1_pa1),pr_r2=ring3b(q1_pa2),pr_r3=ring3b(q1_pa3),pr_r4=ring3b(q1_pa4);
    wire pr_ring=(pr_r0[3]&&pr_r0[1:0]!=2'd3)||(pr_r1[3]&&pr_r1[1:0]!=2'd3)||(pr_r2[3]&&pr_r2[1:0]!=2'd3)||
                 (pr_r3[3]&&pr_r3[1:0]!=2'd3)||(pr_r4[3]&&pr_r4[1:0]!=2'd3);
    wire [3:0] pr_rs=(pr_r0[3]&&pr_r0[1:0]!=2'd3)?pr_r0:(pr_r1[3]&&pr_r1[1:0]!=2'd3)?pr_r1:
                     (pr_r2[3]&&pr_r2[1:0]!=2'd3)?pr_r2:(pr_r3[3]&&pr_r3[1:0]!=2'd3)?pr_r3:pr_r4;
    always @(posedge clk)if(ce)begin
        q2_rg<=(q1_rgf&&pr_ring)?RG_FRAME:q1_rg;q2_vig<=q1_vig;q2_gb<=q1_gb;
        q2_sub<=q1_ttl||q1_dig;
        q2_sch<=s_ch1;q2_sw<=fw[s_ch1];q2_sof<=(5'd16-{1'b0,fw[s_ch1]})>>1;
        q2_scl<=q1_bn?(((d_bid==4'd4)||(d_bid==4'd8))?T_BAD:(d_bid==4'd6)?T_CYAN:(d_bid==4'd7)?T_WHITE:
                       q1_tgy[3]?T_TITLE_LO:T_GOLD):d_dcl;
        q2_sgx<=q1_ttl?q1_tgx:dgx;q2_sgy<=q1_ttl?q1_tgy:dgy;
        q2_ncx<=q1_ncx;q2_ncy<=q1_ncy;q2_cx<=div12(q1_ncx);q2_cy<=div12(q1_ncy);
        q2_tx<=div3(q1_tdx);q2_ty<=div3(q1_tdy);
        q2_cur<=d_cur_en&&(d_curs?((arm_s(q1_cdx)&&(q1_cdy==12'sd0))||(arm_s(q1_cdy)&&(q1_cdx==12'sd0))):
                          ((arm(q1_cdx)&&((q1_cdy==-12'sd1)||(q1_cdy==12'sd0)))||
                           (arm(q1_cdy)&&((q1_cdx==-12'sd1)||(q1_cdx==12'sd0)))));
        // curse orb distance parts, spark pattern; Patronum wave alpha and sparkles
        q2_ox<=absd($signed({2'b00,q1_xs})-$signed({2'b00,d_ocx}));q2_oy<=absd(sy2-$signed({2'b00,d_ocy}));
        q2_osp<=((odx[2:0]^ody[2:0]^d_ot)==3'd0);
        q2_wa<=(d_wave&&(q1_y<10'd416)&&(wdy>=11'sd0)&&(wdy<11'sd32))?((wdy<11'sd8)?2'd3:(wdy<11'sd20)?2'd2:2'd1):2'd0;
        q2_wsp<=d_wave&&(q1_y<10'd416)&&(wdy>=-11'sd24)&&(wdy<11'sd0)&&(((q1_xs^{q1_y[8:0],1'b0})&10'd15)=={6'd0,d_wt});
    end
    // start menu card: inside (chamfered corners), frame, corner ornament, title separator, header tint,
    // glow outside the selected card, icon address (bobbing on the selected card), badge offsets
    wire m_in=scr_mc&&(q1_mlx>=0)&&(q1_mlx<11'sd192)&&(q1_mly>=0)&&(q1_mly<11'sd224);
    // Timing (v11.1): card edge distances come clipped to 15 from Q1 (q1_mcx / q1_mcy)
    wire [4:0] m_cs={1'b0,q1_mcx}+{1'b0,q1_mcy};
    wire m_card=m_in&&(m_cs>=5'd6);
    wire signed [10:0] m_ox=(q1_mlx<0)?-q1_mlx:(q1_mlx>11'sd191)?q1_mlx-11'sd191:11'sd0;
    wire signed [10:0] m_oy=(q1_mly<0)?-q1_mly:(q1_mly>11'sd223)?q1_mly-11'sd223:11'sd0;
    wire signed [10:0] m_dg=(m_ox>m_oy)?m_ox:m_oy;
    wire signed [10:0] m_ix=q1_mlx-11'sd64,m_iy=q1_mly-11'sd36+((q1_msel&&d_ibob)?11'sd2:11'sd0);
    wire [3:0] m_mm=(q1_mcx<q1_mcy)?q1_mcx:q1_mcy;          // min distance, clipped to 15
    wire [10:0] m_rd=absd({q1_mlx[10],q1_mlx}-12'sd96)+absd({q1_mly[10],q1_mly}-12'sd132);
    wire [10:0] m_dyc=absd($signed({q1_mly,1'b0})-12'sd435)>>1;     // ribbon: |2ly-435|/2
    wire [3:0] q_h=({1'b0,q1_x[4:1]}*4'd7)+(q1_y[4:1]*4'd11)+((q1_x[7:4]^q1_y[7:4])*4'd5);   // paper grain hash
    wire [3:0] d_r0=ring3(q1_x,q1_y,10'd352,10'd200,10'd608,10'd264),d_r1=ring3(q1_x,q1_y,10'd16,10'd24,10'd272,10'd88),
               d_r2=ring3(q1_x,q1_y,10'd8,10'd380,10'd632,10'd480);
    // Timing (v11.1): strip() of q1_x / q1_y fed q2_pon (+0.21 ns). The edge distances (clipped to 15,
    // which keeps on and the clipped minimum exact) are now registered in Q1 from x / y.
    wire [6:0] kc_cxa=(q1_kx<q1_kxr)?q1_kx:q1_kxr;
    wire kc_on=q1_kin&&({1'b0,kc_cxa}+{3'd0,q1_kcy}>=8'd2);
    wire kc_edge=(kc_cxa==7'd0)||(q1_kcy==5'd0)||({1'b0,kc_cxa}+{3'd0,q1_kcy}==8'd2);
    wire [3:0] st_cm=(q1_scx<q1_scym)?q1_scx:q1_scym,st_cd=(q1_scx<q1_scyd)?q1_scx:q1_scyd;
    wire [4:0] st_m={q1_sxin&&q1_symin&&({1'b0,q1_scx}+{1'b0,q1_scym}>=5'd3),st_cm},
               st_d={q1_sxin&&q1_sydin&&({1'b0,q1_scx}+{1'b0,q1_scyd}>=5'd3),st_cd};
    wire [3:0] st_cp=(q1_spcx<q1_spcy)?q1_spcx:q1_spcy;
    wire [4:0] st_p={q1_spin&&({1'b0,q1_spcx}+{1'b0,q1_spcy}>=5'd3),st_cp};
    wire [4:0] bt_s={1'b0,q1_bcx}+{1'b0,q1_bcy};
    reg q2_bon,q2_bedge,q2_bsel,q3_bon,q3_bedge,q3_bsel,q4_bon,q4_bedge,q4_bsel;
    always @(posedge clk)if(ce)begin
        q2_bon<=q1_bin&&(bt_s>=5'd3);q2_bedge<=(q1_bcx<4'd2)||(q1_bcy<4'd2)||(bt_s<5'd5);q2_bsel<=q1_bsel;
        q3_bon<=q2_bon;q3_bedge<=q2_bedge;q3_bsel<=q2_bsel;q4_bon<=q3_bon;q4_bedge<=q3_bedge;q4_bsel<=q3_bsel;
    end
    reg q2_corn,q2_btop,q2_bbot,q2_btick;
    reg q2_mcard,q2_msel,q2_ion,q2_mshd,q2_rule,q2_rib,q2_ribe;reg [1:0] q2_mglow,q2_mk,q2_star,q2_key,q2_div;
    reg [13:0] q2_iaddr;reg [10:0] q2_gbx,q2_gby;
    reg [1:0] q2_tcov,q2_tscov,q2_ttc,q2_pt;reg [3:0] q2_prs,q2_rp0,q2_rp1,q2_rp2;reg q2_pon;reg [3:0] q2_pm;reg q2_tin,q2_sin;
    always @(posedge clk)if(ce)begin
        q2_mcard<=m_card;q2_msel<=q1_msel;q2_mk<=q1_mk;
        q2_mglow<=(q1_msel&&!m_in&&(m_dg>=11'sd1)&&(m_dg<=$signed({7'd0,d_reach})))?((m_dg<=11'sd2)?2'd2:2'd1):2'd0;
        q2_mshd<=scr_mc&&!m_card&&(q1_mlx>=11'sd5)&&(q1_mlx<11'sd197)&&(q1_mly>=11'sd6)&&(q1_mly<11'sd230);
        q2_rule<=(m_mm==4'd7)||((q1_mly==11'sd132)&&(q1_mlx>=11'sd48)&&(q1_mlx<11'sd144))||(m_rd<=11'd3);
        q2_rib<=q1_msel&&(q1_mly>=11'sd206)&&(q1_mly<11'sd230)&&
                ($signed({q1_mlx[10],q1_mlx})>=12'sd30-$signed({1'b0,m_dyc}))&&($signed({q1_mlx[10],q1_mlx})<12'sd162+$signed({1'b0,m_dyc}));
        q2_ribe<=(q1_mly==11'sd206)||(q1_mly==11'sd229);
        q2_ion<=scr_menu&&(m_ix>=0)&&(m_ix<11'sd64)&&(m_iy>=0)&&(m_iy<11'sd64);
        q2_iaddr<={q1_mk,m_iy[5:0],m_ix[5:0]};
        q2_gbx<=absd({q1_mlx[10],q1_mlx}-12'sd24);q2_gby<=absd({q1_mly[10],q1_mly}-12'sd23);
        // title (both ROM ports), practice / duel rings, parchment of this screen (card, message strip)
        q2_tcov<=title_rom[q1_tta];q2_tscov<=title_rom[q1_tsa];q2_tin<=q1_tin;q2_sin<=q1_sin;q2_ttc<=q1_ttc;
        q2_prs<=pr_rs;q2_rp0<=d_r0;q2_rp1<=d_r1;q2_rp2<=d_r2;
        q2_pt<=(q_h<4'd2)?2'd2:(q_h<4'd5)?2'd1:2'd0;
        q2_pon<=scr_mc?m_card:scr_duel?st_m[4]:scr_set?st_p[4]:scr_def&&st_d[4];
        q2_pm<=scr_mc?m_mm:scr_duel?st_m[3:0]:scr_set?st_p[3:0]:st_d[3:0];
        q2_star<=q1_star;q2_key<=!kc_on?2'd0:kc_edge?2'd2:2'd1;q2_div<=q1_div;
        q2_corn<=q1_corn;q2_btop<=q1_btop;q2_bbot<=q1_bbot;q2_btick<=q1_btick;
    end
    integer qi;
    always @(posedge clk)if(ce)for(qi=0;qi<8;qi=qi+1)begin
        q2_hs[qi]<=d_sv[qi]&&({1'b0,q1_xs}>=d_sx0[qi])&&({1'b0,q1_xs}<d_sx1[qi])&&
                   ($signed({1'b0,q1_y})>=d_sy0[qi])&&($signed({1'b0,q1_y})<d_sy1[qi]);
        q2_hb[qi]<=d_bv[qi]&&({1'b0,q1_xs}>=d_bxa[qi])&&({1'b0,q1_xs}<d_bxb[qi])&&
                   ($signed({1'b0,q1_y})>=d_bya[qi])&&($signed({1'b0,q1_y})<d_byb[qi])&&(q1_y>=10'd32);
        q2_col[qi]<=d_flp[qi]?d_wm1[qi]-col_of(q1_xs,d_sx0[qi]):col_of(q1_xs,d_sx0[qi]);
        q2_row[qi]<=row_of(q1_y,d_sy0[qi]);
        q2_blx[qi]<=q1_xs[4:0]-d_bxa[qi][4:0];q2_bly[qi]<=q1_y[4:0]-d_bya[qi][4:0];
        // Timing (v11.1): badge glyph test and centred glyph column per slot (was after the slot select in Q3)
        q2_bgl[qi]<=((q1_xs[4:0]-d_bxa[qi][4:0])>=5'd3)&&((q1_xs[4:0]-d_bxa[qi][4:0])<5'd19)&&
                    ((q1_y[4:0]-d_bya[qi][4:0])>=5'd4)&&((q1_y[4:0]-d_bya[qi][4:0])<5'd20);
        q2_bgx[qi]<={1'b0,bgx4(q1_xs[4:0],d_bxg[qi])}-d_bof[qi];
    end
    function [3:0] bgx4;input [4:0] xs,x0;reg [4:0] d;begin d=xs-x0;bgx4=d[3:0];end endfunction
    function [5:0] col_of;input [9:0] xs;input [10:0] x0;reg [10:0] d;begin d={1'b0,xs}-x0;col_of=d[6:1];end endfunction
    function [5:0] row_of;input [9:0] yy;input signed [10:0] y0;reg [10:0] d;begin d={1'b0,yy}-y0;row_of=d[6:1];end endfunction
    always @(posedge clk)if(ce)begin
        q2_x<=q1_x;q2_y<=q1_y;q2_xs<=q1_xs;
        q2_lb<=lbuf[q1_la];q2_plb<=(q1_x==10'd0)?15'd0:q2_lb;q2_fy4<=q1_y[3:0];
        // background: even/odd neighbour columns and rows, bilinear weights (Yichun's sampler)
        q2_xe<={1'b0,ucol[7:1]}+{6'd0,ucol[0]&&!ulast};q2_xo<={1'b0,ucol[7:1]};
        q2_fx<=ulast?3'd4:ucol[0]?3'd4-{1'b0,q1_bx[1:0]}:{1'b0,q1_bx[1:0]};q2_fy<=q1_fy;
        q2_re<=d_sbase+{2'd0,q1_ye,6'b0}+{4'd0,q1_ye,4'b0};q2_ro<=d_sbase+{2'd0,q1_yo,6'b0}+{4'd0,q1_yo,4'b0};
        // sprites, effect, shields and platforms (shaken x)
        q2_l1x<=sx2-$signed({2'b00,d_p1x});q2_l1y<=sy2-$signed({2'b00,d_p1y});
        q2_l2x<=sx2-$signed({2'b00,d_p2x});q2_l2y<=sy2-$signed({2'b00,d_p2y});
        q2_b0x<=$signed({2'b00,q1_x})-12'sd24;q2_b0y<=sy2-$signed({2'b00,d_by0});
        q2_b1x<=$signed({2'b00,q1_x})-12'sd488;q2_b1y<=sy2-$signed({2'b00,d_by1});
        q2_fdx<=sx2-$signed({2'b00,d_fcx});q2_fdy<=sy2-$signed({2'b00,d_fcy});
        q2_s0x<=absd(sx2-$signed({2'b00,d_s0cx}));q2_s0y<=absd(sy2-$signed({2'b00,d_s0cy}));
        q2_s1x<=absd(sx2-$signed({2'b00,d_s1cx}));q2_s1y<=absd(sy2-$signed({2'b00,d_s1cy}));
        q2_p0y<=absd(sy2-12'sd312);q2_p1y<=absd(sy2-12'sd188);
        // duel interface
        q2_ui<=(q1_y>=10'd320);q2_top<=(q1_y<10'd20);
        q2_b0o<=(q1_x>=10'd352)&&(q1_x<10'd608)&&(q1_y>=10'd200)&&(q1_y<10'd264);
        q2_b0i<=(q1_x>=10'd354)&&(q1_x<10'd606)&&(q1_y>=10'd202)&&(q1_y<10'd262);
        q2_b1o<=(q1_x>=10'd16)&&(q1_x<10'd272)&&(q1_y>=10'd24)&&(q1_y<10'd88);
        q2_b1i<=(q1_x>=10'd18)&&(q1_x<10'd270)&&(q1_y>=10'd26)&&(q1_y<10'd86);
        q2_hb0<=(q1_x>=10'd400)&&(q1_x<10'd544)&&(q1_y>=10'd228)&&(q1_y<10'd236);
        q2_hb1<=(q1_x>=10'd64)&&(q1_x<10'd208)&&(q1_y>=10'd52)&&(q1_y<10'd60);
        q2_hl0<=(q1_x-10'd400)<{2'b00,d_fill0};q2_hl1<=(q1_x-10'd64)<{2'b00,d_fill1};
        q2_mb<=((q1_x>=10'd400)&&(q1_x<10'd540)&&(q1_y>=10'd244)&&(q1_y<10'd252))||
               ((q1_x>=10'd64)&&(q1_x<10'd204)&&(q1_y>=10'd68)&&(q1_y<10'd76));
        q2_mpx<=mpx;
        q2_mo<=(q1_x>=10'd8)&&(q1_x<10'd632)&&(q1_y>=10'd324)&&(q1_y<10'd372);
        q2_mi<=(q1_x>=10'd10)&&(q1_x<10'd630)&&(q1_y>=10'd326)&&(q1_y<10'd370);
        q2_no<=(q1_x>=10'd8)&&(q1_x<10'd632)&&(q1_y>=10'd380);
        q2_ni<=(q1_x>=10'd10)&&(q1_x<10'd630)&&(q1_y>=10'd382)&&(q1_y<10'd478);
    end

    // ---------------- Q3 ----------------
    function [10:0] dmax;input [10:0] a,b;dmax=(a>b)?a:b;endfunction
    function [10:0] dmin;input [10:0] a,b;dmin=(a>b)?b:a;endfunction
    function [6:0] ew1;input [3:0] d;   // platform half widths (ellipse 96 x 16, P1)
        case(d)4'd0,4'd1:ew1=96;4'd2:ew1=95;4'd3:ew1=94;4'd4:ew1=93;4'd5:ew1=91;4'd6:ew1=89;4'd7:ew1=86;
            4'd8:ew1=83;4'd9:ew1=79;4'd10:ew1=75;4'd11:ew1=70;4'd12:ew1=63;4'd13:ew1=56;4'd14:ew1=46;default:ew1=33;endcase
    endfunction
    function [6:0] ew2;input [3:0] d;   // ellipse 72 x 12 (P2, further away)
        case(d)4'd0,4'd1:ew2=72;4'd2:ew2=71;4'd3:ew2=70;4'd4:ew2=68;4'd5:ew2=65;4'd6:ew2=62;4'd7:ew2=58;
            4'd8:ew2=54;4'd9:ew2=48;4'd10:ew2=40;default:ew2=29;endcase
    endfunction
    function [2:0] enc8;input [7:0] h;   // index of a one-hot byte
        enc8={|(h&8'hF0),|(h&8'hCC),|(h&8'hAA)};
    endfunction
    wire in1=scr_duel&&!d_hide0&&(q2_l1x>=0)&&(q2_l1x<12'sd112)&&(q2_l1y>=0)&&(q2_l1y<12'sd176)&&(q2_y<10'd312);
    wire in2=((scr_duel&&!d_hide1)||scr_def)&&(q2_l2x>=0)&&(q2_l2x<12'sd84)&&(q2_l2y>=0)&&(q2_l2y<12'sd132)&&(q2_y<d_clip2);
    wire inb0=scr_mc&&(q2_b0x>=0)&&(q2_b0x<12'sd128)&&(q2_b0y>=0)&&(q2_b0y<12'sd64);
    wire inb1=scr_mc&&(q2_b1x>=0)&&(q2_b1x<12'sd128)&&(q2_b1y>=0)&&(q2_b1y<12'sd64);
    wire [16:0] m2x={10'd0,q2_l2x[6:0]}*17'd683,m2y={9'd0,q2_l2y[7:0]}*17'd683;   // P2 at 3/4: *4/3
    wire [6:0] w1=ew1(q2_p0y[3:0]),w2=ew2(q2_p1y[3:0]);
    wire pl1=scr_duel&&(q2_p0y<11'd16)&&(q2_s0x<{4'd0,w1}),pl2=scr_duel&&(q2_p1y<11'd12)&&(q2_s1x<{4'd0,w2});
    wire signed [11:0] fdxm=q2_fdx+12'sd96,fdym=q2_fdy+12'sd96;
    // defence: front layer = lowest slot hit, back layer = next one; badge = lowest slot whose badge box holds the pixel
    wire [7:0] hs_f=q2_hs&(~q2_hs+8'd1),hs_r=q2_hs&~hs_f,hs_b=hs_r&(~hs_r+8'd1),hb_f=q2_hb&(~q2_hb+8'd1);
    wire [2:0] i_f=enc8(hs_f),i_b=enc8(hs_b),i_g=enc8(hb_f);
    wire [4:0] g_blx=q2_blx[i_g],g_bly=q2_bly[i_g];
    wire bglyph=(hb_f!=8'd0)&&q2_bgl[i_g];
    wire [4:0] g_gy=g_bly-5'd4;
    // centred glyph: column = cell column - (16 - width)/2 (badge: per slot from Q2, see q2_bgx)
    wire mono=q2_sub||bglyph;
    wire [6:0] mo_ch=q2_sub?q2_sch:d_bch[i_g];
    wire [3:0] mo_gy=q2_sub?q2_sgy:g_gy[3:0];
    wire [3:0] mo_w=q2_sub?q2_sw:d_bw[i_g];
    wire [4:0] mo_gx=q2_sub?{1'b0,q2_sgx}-q2_sof:q2_bgx[i_g];   // bit 4 set: left of the glyph
    reg [13:0] q3_a0,q3_a1,q3_a2,q3_a3;reg [2:0] q3_fx,q3_fy;
    reg q3_sin;reg [1:0] q3_sid;reg [6:0] q3_sx;reg [7:0] q3_sy;
    reg [1:0] q3_pl;
    reg [10:0] q3_s0mx,q3_s0mn,q3_s1mx,q3_s1mn,q3_omx,q3_omn;reg q3_osp;
    reg q3_fbox;reg [8:0] q3_fax,q3_fay,q3_fdx,q3_fdy;
    reg [9:0] q3_x,q3_y,q3_xs;reg [3:0] q3_tcl;reg [14:0] q3_fa,q3_sa;reg q3_tv,q3_sv;
    reg q3_ui,q3_top,q3_b0o,q3_b0i,q3_b1o,q3_b1i,q3_hb0,q3_hb1,q3_hl0,q3_hl1,q3_mo,q3_mi,q3_no,q3_ni,q3_mbon,q3_mlit;
    reg q3_fv,q3_bvl,q3_gv;reg [2:0] q3_ft,q3_bt,q3_gt;reg [5:0] q3_fcol,q3_frow,q3_bcol,q3_brow;
    reg [1:0] q3_fst,q3_bst;reg [4:0] q3_ftt,q3_btt;reg [3:0] q3_ffx,q3_bfx,q3_fhp,q3_bhp,q3_ghp;reg [4:0] q3_gx,q3_gy;
    reg q3_gdanger;reg [1:0] q3_wa;reg q3_wsp,q3_vig,q3_gb;
    reg q3_corn,q3_btop,q3_bbot,q3_btick;
    reg q3_mcard,q3_msel,q3_ion,q3_mbin,q3_mshd,q3_rib,q3_ribe;reg [1:0] q3_mglow,q3_mk,q3_star,q3_key,q3_div,q3_icov;
    reg [10:0] q3_mbmx,q3_mbmn;
    reg [1:0] q3_tcov,q3_tscov,q3_ttc;reg [3:0] q3_prs,q3_rp0,q3_rp1,q3_rp2;reg q3_pon;reg [11:0] q3_pc;
    // parchment: paper tone (grain hash), burnt rim, scorched band, light scorch; card rules in gold / burnt
    wire [11:0] p_tone=(q2_pt==2'd2)?C_PARCH2:(q2_pt==2'd1)?C_PARCH1:C_PARCH0;
    wire [11:0] p_col=(q2_pm<4'd2)?C_BURNT_D:(q2_pm<4'd5)?blend(p_tone,C_BURNT,2'd2):(q2_pm<4'd10)?blend(p_tone,C_BURNT,2'd1):p_tone;
    always @(posedge clk)if(ce)begin
        q3_mcard<=q2_mcard;q3_msel<=q2_msel;q3_ion<=q2_ion;q3_mglow<=q2_mglow;q3_mshd<=q2_mshd;q3_rib<=q2_rib;q3_ribe<=q2_ribe;
        q3_mk<=q2_mk;q3_star<=q2_star;q3_key<=q2_key;q3_div<=q2_div;q3_icov<=icon_rom[q2_iaddr];
        q3_tcov<=q2_tin?q2_tcov:2'd0;q3_tscov<=q2_sin?q2_tscov:2'd0;q3_ttc<=q2_ttc;
        q3_prs<=q2_prs;q3_rp0<=q2_rp0;q3_rp1<=q2_rp1;q3_rp2<=q2_rp2;q3_pon<=q2_pon;
        q3_pc<=(scr_mc&&q2_rule)?(q2_msel?C_GOLD_D:C_BURNT):p_col;
        q3_corn<=q2_corn;q3_btop<=q2_btop;q3_bbot<=q2_bbot;q3_btick<=q2_btick;
        q3_mbin<=scr_mc&&(q2_gbx<11'd16)&&(q2_gby<11'd16);   // wax seal box (octd < 14 inside)
        q3_mbmx<=dmax(q2_gbx,q2_gby);q3_mbmn<=dmin(q2_gbx,q2_gby);
    end
    wire [15:0] mseg_m={8'd0,q2_mpx[7:0]}*16'd147;
    wire [3:0] mseg=mseg_m[14:11];             // mpx/14 for mpx < 140
    wire [7:0] mrem=q2_mpx[7:0]-{mseg,3'b0}-{mseg,2'b0}-{mseg,1'b0};
    reg [3:0] q3_rg;reg q3_cur,q3_grid;reg [9:0] q3_ba,q3_tha;
    always @(posedge clk)if(ce)begin
        q3_rg<=q2_rg;q3_cur<=q2_cur;
        q3_grid<=(q2_ncx=={1'b0,q2_cx,3'b0}+{2'b0,q2_cx,2'b0})||(q2_ncy=={1'b0,q2_cy,3'b0}+{2'b0,q2_cy,2'b0});
        q3_ba<=d_def?{1'b0,q2_ty,4'b0}+{2'b0,q2_ty,3'b0}+{3'b0,q2_ty,2'b0}+{5'd0,q2_tx}:      // ty*28+tx
                     {1'b0,q2_cy,4'b0}+{2'b0,q2_cy,3'b0}+{3'b0,q2_cy,2'b0}+{5'd0,q2_cx};      // cy*28+cx
        q3_tha<={1'b0,q2_ty,4'b0}+{2'b0,q2_ty,3'b0}+{3'b0,q2_ty,2'b0}+{5'd0,q2_tx};
        // defence monsters and badges
        q3_fv<=(hs_f!=8'd0);q3_ft<=s_typ[i_f];q3_fcol<=q2_col[i_f];q3_frow<=q2_row[i_f];
        q3_fst<=s_st[i_f];q3_ftt<=s_t[i_f];q3_ffx<=s_fx[i_f];q3_fhp<=s_hp[i_f];
        q3_bvl<=(hs_b!=8'd0);q3_bt<=s_typ[i_b];q3_bcol<=q2_col[i_b];q3_brow<=q2_row[i_b];
        q3_bst<=s_st[i_b];q3_btt<=s_t[i_b];q3_bfx<=s_fx[i_b];q3_bhp<=s_hp[i_b];
        q3_gv<=(hb_f!=8'd0);q3_gt<=s_typ[i_g];q3_ghp<=s_hp[i_g];q3_gx<=g_blx;q3_gy<=g_bly;q3_gdanger<=d_danger[i_g];
        q3_omx<=dmax(q2_ox,q2_oy);q3_omn<=dmin(q2_ox,q2_oy);q3_osp<=q2_osp;
        q3_wa<=q2_wa;q3_wsp<=q2_wsp;q3_vig<=q2_vig;q3_gb<=q2_gb;
    end
    always @(posedge clk)if(ce)begin
        q3_x<=q2_x;q3_y<=q2_y;q3_xs<=q2_xs;
        q3_a0<=q2_re+{7'd0,q2_xe};q3_a1<=q2_re+{7'd0,q2_xo};q3_a2<=q2_ro+{7'd0,q2_xe};q3_a3<=q2_ro+{7'd0,q2_xo};
        q3_fx<=q2_fx;q3_fy<=q2_fy;
        q3_sin<=in1||in2||inb0||inb1;
        q3_sid<=in1?2'd0:in2?(scr_def?2'd0:2'd1):inb0?2'd2:2'd3;
        q3_sx<=in1?q2_l1x[6:0]:in2?(scr_def?m2x[15:9]:7'd111-m2x[15:9]):inb0?{1'b0,q2_b0x[6:1]}:{1'b0,q2_b1x[6:1]};
        q3_sy<=in1?q2_l1y[7:0]:in2?m2y[16:9]:inb0?{3'd0,q2_b0y[5:1]}:{3'd0,q2_b1y[5:1]};
        q3_pl<=pl2?((q2_s1x+11'd4>={4'd0,w2})||(q2_p1y>11'd9)?2'd3:2'd1):
               pl1?((q2_s0x+11'd4>={4'd0,w1})||(q2_p0y>11'd12)?2'd2:2'd1):2'd0;
        q3_s0mx<=dmax(q2_s0x,q2_s0y);q3_s0mn<=dmin(q2_s0x,q2_s0y);
        q3_s1mx<=dmax(q2_s1x,q2_s1y);q3_s1mn<=dmin(q2_s1x,q2_s1y);
        q3_fbox<=d_fe&&(q2_y<(d_def?10'd416:10'd320))&&(fdxm>=12'sd0)&&(fdxm<12'sd192)&&(fdym>=12'sd0)&&(fdym<12'sd192);
        q3_fax<=absd(q2_fdx);q3_fay<=absd(q2_fdy);q3_fdx<=q2_fdx[8:0];q3_fdy<=q2_fdy[8:0];
        // text: painter text, or a big glyph (title / banner / result digit), or the rune digit on a badge
        // text (UI v3): a centred big glyph (banner / result digit / badge digit) or the proportional
        // painter text from the line buffer; drop shadow = the glyph of pixel (x-1) one row higher
        if(mono)begin
            q3_fa<={mo_ch,mo_gy,mo_gx[3:0]};q3_tv<=(mo_ch>=7'd32)&&!mo_gx[4]&&(mo_gx[3:0]<mo_w);
            q3_tcl<=q2_sub?q2_scl:T_WHITE;q3_sv<=1'b0;
        end else begin
            q3_fa<={q2_lb[10:4],q2_fy4,q2_lb[3:0]};q3_tv<=(q2_lb[10:4]>=7'd32);q3_tcl<=q2_lb[14:11];
            q3_sv<=(q2_plb[10:4]>=7'd32)&&(q2_fy4!=4'd0)&&(q2_plb[14:11]!=T_CREAM);
        end
        q3_sa<={q2_plb[10:4],q2_fy4-4'd1,q2_plb[3:0]};
        q3_ui<=q2_ui;q3_top<=q2_top;q3_b0o<=q2_b0o;q3_b0i<=q2_b0i;q3_b1o<=q2_b1o;q3_b1i<=q2_b1i;
        q3_hb0<=q2_hb0;q3_hb1<=q2_hb1;q3_hl0<=q2_hl0;q3_hl1<=q2_hl1;
        q3_mo<=q2_mo;q3_mi<=q2_mi;q3_no<=q2_no;q3_ni<=q2_ni;
        q3_mbon<=q2_mb&&(mrem<8'd12);
        q3_mlit<=({1'b0,mseg}<{1'b0,(q2_x>=10'd352)?f_mp0:f_mp1});
    end

    // ---------------- Q4 ----------------
    function [4:0] bayer2;   // dissolve threshold: 4x4 Bayer matrix x2 + a coarse checker bit
        input [5:0] c,r;
        reg [3:0] b;
        begin
            case({r[1:0],c[1:0]})
                4'h0:b=0;4'h1:b=8;4'h2:b=2;4'h3:b=10;4'h4:b=12;4'h5:b=4;4'h6:b=14;4'h7:b=6;
                4'h8:b=3;4'h9:b=11;4'hA:b=1;4'hB:b=9;4'hC:b=15;4'hD:b=7;4'hE:b=13;default:b=5;
            endcase
            bayer2={b,c[2]^r[2]};
        end
    endfunction
    function stun_head;      // three-headed dog: head under column c is stunned (heads 0..2 at 0/18/32/46)
        input [5:0] c,r;input [3:0] hp;
        reg [1:0] h;
        begin
            h=(c<6'd18)?2'd0:(c<6'd32)?2'd1:(c<6'd46)?2'd2:2'd3;
            stun_head=(r<6'd20)&&({2'd0,h}<4'd3-hp);
        end
    endfunction
    function [11:0] rune_col;input [3:0] d;
        case(d)4'd1:rune_col=12'hF55;4'd2:rune_col=12'hF93;4'd3:rune_col=12'h6E6;4'd7:rune_col=12'hF6A;
            4'd8:rune_col=12'hFC4;default:rune_col=12'hBDF;endcase
    endfunction
    // Timing (v11.1): monster ROM row start dbase(t)+row*dw(t) from a 512-entry LUT table (type, row)
    // instead of a constant multiply and two adds in one stage (slack was +0.10 ns). Same values.
    (* rom_style = "distributed" *) reg [13:0] mrow_rom[0:511];
    integer mr_t,mr_r;
    initial for(mr_t=0;mr_t<8;mr_t=mr_t+1)for(mr_r=0;mr_r<64;mr_r=mr_r+1)
        mrow_rom[mr_t*64+mr_r]=dbase(mr_t[2:0])+mr_r[5:0]*dw(mr_t[2:0]);
    wire [13:0] mrow_a=mrow_rom[{q3_ft,q3_frow}],mrow_b=mrow_rom[{q3_bt,q3_brow}];
    reg [3:0] q4_p0,q4_p1,q4_p2,q4_p3;reg [2:0] q4_fx,q4_fy;
    reg q4_sin;reg [1:0] q4_sid;reg [15:0] q4_sa;reg [1:0] q4_pl;
    reg [11:0] q4_d0,q4_d1,q4_or;reg q4_osp;
    reg q4_fbox;reg [9:0] q4_fr;reg [8:0] q4_fax,q4_fay,q4_fdx,q4_fdy;
    reg [9:0] q4_x,q4_y,q4_xs;reg [1:0] q4_cov,q4_scov;reg q4_tv,q4_sv;reg [3:0] q4_tcl;
    reg q4_ui,q4_top,q4_b0o,q4_b0i,q4_b1o,q4_b1i,q4_hb0,q4_hb1,q4_hl0,q4_hl1,q4_mo,q4_mi,q4_no,q4_ni,q4_mbon,q4_mlit;
    reg [3:0] q4_rg;reg q4_cur,q4_grid,q4_ink,q4_thb;
    reg [13:0] q4_ma,q4_mb;reg q4_fv,q4_bvl;reg [2:0] q4_ft,q4_bt;reg [1:0] q4_fst,q4_bst;reg [4:0] q4_ftt,q4_btt;
    reg [3:0] q4_ffx,q4_bfx;reg [4:0] q4_fn5,q4_bn5;reg q4_fstun,q4_bstun;
    reg q4_corn,q4_btop,q4_bbot,q4_btick,q4_ptop,q4_pbot;
    reg q4_mcard,q4_msel,q4_mbin,q4_mshd,q4_rib,q4_ribe;reg [1:0] q4_mglow,q4_mk,q4_star,q4_key,q4_div;
    reg [11:0] q4_mbr;
    reg [1:0] q4_tcov,q4_tscov,q4_ttc;reg [3:0] q4_prs,q4_rp0,q4_rp1,q4_rp2;reg q4_pon;reg [11:0] q4_pc;
    always @(posedge clk)if(ce)begin
        q4_mcard<=q3_mcard;q4_msel<=q3_msel;q4_mglow<=q3_mglow;q4_mshd<=q3_mshd;q4_rib<=q3_rib;q4_ribe<=q3_ribe;
        q4_mk<=q3_mk;q4_star<=q3_star;q4_key<=q3_key;q4_div<=q3_div;q4_mbin<=q3_mbin;
        q4_tcov<=q3_tcov;q4_tscov<=q3_tscov;q4_ttc<=q3_ttc;q4_prs<=q3_prs;q4_rp0<=q3_rp0;q4_rp1<=q3_rp1;q4_rp2<=q3_rp2;q4_pon<=q3_pon;
        q4_pc<=(q3_ion&&q3_icov!=2'd0)?blend(q3_pc,C_ICON,q3_icov):q3_pc;      // card icon (2-bit coverage)
        q4_corn<=q3_corn;q4_btop<=q3_btop;q4_bbot<=q3_bbot;q4_btick<=q3_btick;
        q4_ptop<=(q3_gy==5'd24);q4_pbot<=(q3_gy==5'd27);
        q4_mbr<={1'b0,q3_mbmx}+{3'b0,q3_mbmn[10:2]}+{4'b0,q3_mbmn[10:3]};
    end
    reg q4_gv;reg [5:0] q4_gr;reg [1:0] q4_pip;reg [11:0] q4_gring;reg [1:0] q4_wa;reg q4_wsp,q4_vig,q4_gb;
    wire [14:0] srow=q3_sid[1]?{4'd0,q3_sy[4:0],6'b0}:{q3_sy,7'b0}-{3'd0,q3_sy,4'b0};   // y*64 (boats) / y*112
    wire [15:0] sbase=(q3_sid==2'd0)?16'd0:(q3_sid==2'd1)?16'd19712:(q3_sid==2'd2)?16'd39424:16'd41472;
    // badge geometry relative to its centre: bdx = blx-11 (-11..10), bdy = bly-12 (-12..15)
    wire signed [5:0] g_dx=$signed({1'b0,q3_gx})-6'sd11,g_dy=$signed({1'b0,q3_gy})-6'sd12;
    wire [4:0] g_ax=g_dx[5]?-g_dx[4:0]:g_dx[4:0],g_ay=g_dy[5]?-g_dy[4:0]:g_dy[4:0];
    wire [4:0] g_mx=(g_ax>g_ay)?g_ax:g_ay,g_mn=(g_ax>g_ay)?g_ay:g_ax;
    wire signed [7:0] g_px=$signed({{2{g_dx[5]}},g_dx})+$signed({2'b00,dmaxhp(q3_gt),2'b00})-8'sd1;  // HP pips
    wire g_pipon=(q3_gt!=3'd6)&&(q3_gy>=5'd24)&&(g_px>=8'sd0)&&(g_px<$signed({1'b0,dmaxhp(q3_gt),3'b000})-8'sd2)&&(g_px[2:0]<3'd6);
    always @(posedge clk)if(ce)begin
        q4_p0<=bg0[q3_a0];q4_p1<=bg1[q3_a1];q4_p2<=bg2[q3_a2];q4_p3<=bg3[q3_a3];q4_fx<=q3_fx;q4_fy<=q3_fy;
        q4_sin<=q3_sin;q4_sid<=q3_sid;q4_sa<=sbase+{1'b0,srow}+{9'd0,q3_sx};q4_pl<=q3_pl;
        q4_d0<={1'b0,q3_s0mx}+{3'b0,q3_s0mn[10:2]}+{4'b0,q3_s0mn[10:3]};
        q4_d1<={1'b0,q3_s1mx}+{3'b0,q3_s1mn[10:2]}+{4'b0,q3_s1mn[10:3]};
        q4_or<={1'b0,q3_omx}+{3'b0,q3_omn[10:2]}+{4'b0,q3_omn[10:3]};q4_osp<=q3_osp;
        q4_fbox<=q3_fbox;q4_fr<=(q3_fax>q3_fay)?{1'b0,q3_fax}+{2'd0,q3_fay[8:1]}:{1'b0,q3_fay}+{2'd0,q3_fax[8:1]};
        // defence bolts fly upwards: the projectile shape is turned by swapping x and y
        q4_fax<=d_frot?q3_fay:q3_fax;q4_fay<=d_frot?q3_fax:q3_fay;q4_fdx<=d_frot?q3_fdy:q3_fdx;q4_fdy<=d_frot?q3_fdx:q3_fdy;
        q4_x<=q3_x;q4_y<=q3_y;q4_xs<=q3_xs;
        q4_cov<=font16[q3_fa];q4_scov<=font16[q3_sa];q4_tv<=q3_tv;q4_sv<=q3_sv;q4_tcl<=q3_tcl;
        q4_ui<=q3_ui;q4_top<=q3_top;q4_b0o<=q3_b0o;q4_b0i<=q3_b0i;q4_b1o<=q3_b1o;q4_b1i<=q3_b1i;
        q4_hb0<=q3_hb0;q4_hb1<=q3_hb1;q4_hl0<=q3_hl0;q4_hl1<=q3_hl1;
        q4_mo<=q3_mo;q4_mi<=q3_mi;q4_no<=q3_no;q4_ni<=q3_ni;q4_mbon<=q3_mbon;q4_mlit<=q3_mlit;
        q4_rg<=q3_rg;q4_cur<=q3_cur;q4_grid<=q3_grid;
        q4_ink<=(q3_rg==RG_CANVAS||q3_rg==RG_DCANVAS)?bitmap[q3_ba]:1'b0;
        q4_thb<=cnn_mem[q3_tha];
        // monsters: ROM addresses (two layers), dissolve threshold, stunned dog heads
        q4_ma<=mrow_a+{8'd0,q3_fcol};q4_mb<=mrow_b+{8'd0,q3_bcol};
        q4_fv<=q3_fv;q4_ft<=q3_ft;q4_fst<=q3_fst;q4_ftt<=q3_ftt;q4_ffx<=q3_ffx;
        q4_bvl<=q3_bvl;q4_bt<=q3_bt;q4_bst<=q3_bst;q4_btt<=q3_btt;q4_bfx<=q3_bfx;
        q4_fn5<=bayer2(q3_fcol,q3_frow);q4_bn5<=bayer2(q3_bcol,q3_brow);
        q4_fstun<=(q3_ft==3'd1)&&stun_head(q3_fcol,q3_frow,q3_fhp);q4_bstun<=(q3_bt==3'd1)&&stun_head(q3_bcol,q3_brow,q3_bhp);
        // badge: radius, HP pips (lit / empty), ring colour (blinks red near the castle)
        q4_gv<=q3_gv;q4_gr<={1'b0,g_mx}+{3'd0,g_mn[4:2]}+{4'd0,g_mn[4:3]};
        q4_pip<=!g_pipon?2'd0:({1'b0,g_px[6:3]}<{1'b0,q3_ghp})?2'd1:2'd2;
        q4_gring<=(q3_gdanger&&f_idle[3])?12'hE33:rune_col(dweak(q3_gt));
        q4_wa<=q3_wa;q4_wsp<=q3_wsp;q4_vig<=q3_vig;q4_gb<=q3_gb;
    end

    // ---------------- Q5 ----------------
    function [6:0] lerp;    // a*(4-f)+b*f, f = 0..4
        input [3:0] a,b;input [2:0] f;
        lerp={3'd0,a}*(7'd4-{4'd0,f})+{3'd0,b}*{4'd0,f};
    endfunction
    wire [11:0] k0=bgpal[{d_scene,q4_p0}],k1=bgpal[{d_scene,q4_p1}],k2=bgpal[{d_scene,q4_p2}],k3=bgpal[{d_scene,q4_p3}];
    wire act0=(f_player==1'b0)&&!f_over,act1=(f_player==1'b1)&&!f_over;
    reg [6:0] q5_h0r,q5_h0g,q5_h0b,q5_h1r,q5_h1g,q5_h1b;reg [2:0] q5_fy;
    reg q5_sin;reg [1:0] q5_sid;reg [3:0] q5_pen;reg [1:0] q5_cov;reg [1:0] q5_pl;
    reg q5_s0f,q5_s0r,q5_s1f,q5_s1r;
    reg q5_fx;reg [1:0] q5_fa;reg [11:0] q5_fc;
    reg [9:0] q5_y;reg [1:0] q5_ta,q5_sha;reg [3:0] q5_tcl;reg q5_parch;reg pm;
    reg [1:0] q5_um;reg [11:0] q5_uc;     // interface: mode 0 none, 1 see-through (3/4 colour), 2 opaque
    reg [1:0] um;reg [11:0] uc;reg [14:0] fxv;
    reg [3:0] q5_pa,q5_pb;reg q5_fv,q5_bvl;reg [2:0] q5_ft,q5_bt;reg [1:0] q5_fst,q5_bst;reg [4:0] q5_ftt,q5_btt;
    reg [3:0] q5_ffx,q5_bfx;reg [4:0] q5_fn5,q5_bn5;reg q5_fstun,q5_bstun;
    reg [1:0] q5_oa,q5_wa;reg [11:0] q5_oc;reg q5_wsp,q5_vig;
    reg [1:0] oa;reg [11:0] oc;
    function [11:0] bevel;   // UI kit bar shading: lit top row, shaded bottom row, darker tick
        input [11:0] c;input top,bot,tick;
        reg [11:0] b;
        begin b=top?blend(c,12'hFFF,2'd1):bot?blend(c,12'h000,2'd1):c;bevel=tick?blend(b,12'h000,2'd2):b; end
    endfunction
    // plaque frame colour from a ring3() code: gold corner cap, ring 0 state colour, 1 deep ink, 2 gold, else fill
    function [11:0] plaque;input [3:0] r;input [11:0] outer,fill;
        plaque=r[2]?C_GOLD_L:(r[1:0]==2'd0)?outer:(r[1:0]==2'd1)?C_INK_DEEP:(r[1:0]==2'd2)?C_GOLD:fill;
    endfunction
    wire dith=((q4_xs[0]^q4_y[0])==1'b0);
    wire arena4=(q4_y<(d_def?10'd416:10'd320));
    wire [11:0] orad={7'd0,d_orad};
    always @*begin
        um=2'd0;uc=12'd0;pm=1'b0;
        if(scr_duel)begin
            if(q4_gb)begin um=2'd1;uc=C_UI_BG;end              // v12 band behind the grade banner
            if(q4_top)begin um=2'd1;uc=C_BAND;end
            if(q4_ui)begin um=2'd1;uc=C_UI_BG;end
            if(q4_rp0[3])begin um=(q4_rp0[1:0]==2'd3)?2'd1:2'd2;uc=plaque(q4_rp0,act0?C_P1:C_FRAME_DIM,C_BOX_FILL);end
            if(q4_rp1[3])begin um=(q4_rp1[1:0]==2'd3)?2'd1:2'd2;uc=plaque(q4_rp1,act1?C_P2:C_FRAME_DIM,C_BOX_FILL);end
            if(q4_hb0)begin um=2'd2;uc=bevel(q4_hl0?d_hpc0:C_BAR_EMPTY,q4_btop,q4_bbot,q4_btick);end
            if(q4_hb1)begin um=2'd2;uc=bevel(q4_hl1?d_hpc1:C_BAR_EMPTY,q4_btop,q4_bbot,q4_btick);end
            if(q4_mbon)begin um=2'd2;uc=bevel(q4_mlit?C_MP:C_BAR_EMPTY,q4_btop,q4_bbot,1'b0);end
            if(q4_pon)begin um=2'd2;uc=q4_pc;pm=1'b1;end          // message line on parchment
            if(q4_rp2[3]&&q4_rp2[1:0]!=2'd3)begin um=2'd2;uc=plaque(q4_rp2,(f_ready&&!f_over)?(f_player?C_P2:C_P1):C_FRAME_DIM,12'd0);end
        end else case(q4_rg)
            RG_TINT:begin um=2'd3;uc=C_BAND;end
            RG_OPT_DIM:begin um=2'd2;uc=C_FRAME_DIM;end
            RG_OPT_FILL:begin um=2'd1;uc=C_OPT_FILL;end
            RG_TRANS:begin um=2'd1;uc=C_UI_BG;end
            RG_CANVAS:begin um=2'd2;uc=q4_cur?C_CURSOR:q4_ink?C_INK:q4_grid?C_GRID:C_CANVAS;end
            RG_THUMB:begin um=2'd2;uc=q4_thb?C_INK:C_CANVAS;end
            RG_BOX:begin um=2'd2;uc=C_CANVAS;end
            RG_FRAME:begin um=2'd2;uc=plaque(q4_prs,C_FRAME,12'd0);end
            RG_HEADER:begin um=2'd1;uc=C_HEADER;end
            RG_BAND:begin um=2'd1;uc=C_BAND;end
            RG_LINE:begin um=2'd2;uc=C_BAND_LINE;end
            RG_DCANVAS:begin um=(q4_cur||q4_ink)?2'd2:2'd1;uc=q4_cur?C_CURSOR:q4_ink?C_INK:C_CANVAS;end
            RG_DFRAME:begin um=2'd2;uc=q4_corn?C_GOLD_L:(f_dready&&!f_dover)?C_GOLD:C_FRAME_DIM;end
            RG_BOSS_ON:begin um=2'd2;uc=bevel(C_BOSS_BAR,q4_btop,q4_bbot,1'b0);end
            RG_BOSS_OFF:begin um=2'd2;uc=bevel(C_BAR_EMPTY,q4_btop,q4_bbot,1'b0);end
            default:;
        endcase
        if(scr_def&&q4_pon)begin um=2'd2;uc=q4_pc;pm=1'b1;end   // defence message line on parchment
        if(scr_set&&q4_pon)begin um=2'd2;uc=q4_pc;pm=1'b1;end   // v12 settings / manual parchment panel
        if(q4_bon)begin um=2'd2;pm=1'b0;                         // v12 settings buttons
            uc=q4_bedge?(q4_bsel?C_GOLD_L:C_GOLD_D):(q4_bsel?C_CRIMSON:C_UI_BG);end
        if(scr_mc)begin                                   // render_menu_ui() of the model, same order
            if(q4_star!=2'd0)begin um=2'd2;uc=q4_star[1]?C_WHITE:C_ORN_HI;end
            if(q4_mshd)begin um=2'd1;uc=12'h000;end           // drop shadow of the card
            if(q4_mglow!=2'd0)begin um=q4_mglow[1]?2'd1:2'd3;uc=C_GOLD_L;end
            if(q4_mcard||q4_rib)begin                         // parchment card: icon, dimmed if not selected, seal, ribbon
                um=2'd2;pm=q4_mcard&&!q4_rib&&!(q4_mbin&&q4_mbr<12'd14);
                uc=q4_rib?(q4_ribe?C_CRIMSON_D:C_CRIMSON):
                   (q4_mbin&&q4_mbr<12'd14)?((q4_mbr>=12'd12)?C_CRIMSON_D:q4_msel?C_CRIMSON:C_SEAL_DIM):
                   q4_msel?q4_pc:blend(q4_pc,C_BAND,2'd1);
            end
            if(q4_key!=2'd0)begin um=2'd2;uc=(q4_key==2'd2)?C_GOLD_D:C_KEYCAP;end
            if(q4_tscov!=2'd0)begin um=q4_tscov[1]?2'd1:2'd3;uc=12'h000;end     // title shadow
            if(q4_tcov!=2'd0)begin                                               // title
                um=(q4_tcov==2'd3)?2'd2:(q4_tcov==2'd2)?2'd1:2'd3;
                uc=(q4_ttc==2'd0)?C_TTL_HI:(q4_ttc==2'd1)?C_TTL_LO:C_TTL_SUB;
            end
        end
        if(q4_gv)begin                                    // rune badge and HP pips over everything else
            if(q4_gr<6'd11)begin um=2'd2;uc=q4_gring;end
            if(q4_gr<6'd9)begin um=2'd2;uc=C_BADGE_FILL;end
            if(q4_pip!=2'd0)begin um=2'd2;uc=bevel(q4_pip[0]?C_HP_GOOD:C_BAR_EMPTY,q4_ptop,q4_pbot,1'b0);end
        end
        if(q4_div!=2'd0)begin um=2'd2;uc=(q4_div==2'd3)?C_WHITE:(q4_div==2'd2)?C_ORN_HI:C_ORN;end   // UI kit divider
        case(d_fk)
            FK_PROJ:fxv=fx_proj(d_fid,q4_fr,q4_fax,q4_fay,q4_fdx,q4_fdy,d_ft,d_frev);
            FK_IMPACT:fxv=fx_impact(d_fid,q4_fr,d_frad,q4_fax,q4_fay,q4_fdx,q4_fdy,d_ft);
            default:fxv=fx_aura(d_fid,q4_fr,q4_fax,q4_fay,q4_fdx,q4_fdy,d_ft);
        endcase
        // dark curse orb: sparks, glow, rim, core (later ones win)
        oa=2'd0;oc=12'd0;
        if(q4_or>=orad+12'd4&&q4_or<orad+12'd14&&q4_osp)begin oa=2'd2;oc=C_ORB_SPARK;end
        if(q4_or<orad+12'd4)begin oa=2'd1;oc=C_ORB_GLOW;end
        if(q4_or<orad)begin oa=2'd3;oc=(q4_or+12'd3<=orad)?C_ORB_CORE:C_ORB;end
        if(!d_orb||!arena4)oa=2'd0;
    end
    always @(posedge clk)if(ce)begin
        q5_h0r<=lerp(k0[11:8],k1[11:8],q4_fx);q5_h1r<=lerp(k2[11:8],k3[11:8],q4_fx);
        q5_h0g<=lerp(k0[7:4],k1[7:4],q4_fx);q5_h1g<=lerp(k2[7:4],k3[7:4],q4_fx);
        q5_h0b<=lerp(k0[3:0],k1[3:0],q4_fx);q5_h1b<=lerp(k2[3:0],k3[3:0],q4_fx);q5_fy<=q4_fy;
        q5_sin<=q4_sin;q5_sid<=q4_sid;q5_pen<=spr_rom[q4_sa];q5_cov<=cov_rom[q4_sa];q5_pl<=q4_pl;
        q5_s0f<=d_shon0&&arena4&&(q4_d0<12'd93)&&dith;
        q5_s0r<=(d_shon0||d_shfl0)&&arena4&&(q4_d0>=12'd93)&&(q4_d0<12'd97);
        q5_s1f<=d_shon1&&arena4&&(q4_d1<12'd69)&&dith;
        q5_s1r<=(d_shon1||d_shfl1)&&arena4&&(q4_d1>=12'd69)&&(q4_d1<12'd73);
        q5_fx<=q4_fbox&&fxv[12];q5_fa<=fxv[14:13];q5_fc<=fxv[11:0];
        q5_y<=q4_y;q5_ta<=q4_tv?q4_cov:2'd0;q5_sha<=!q4_sv?2'd0:q4_scov[1]?2'd2:q4_scov;q5_tcl<=q4_tcl;q5_parch<=pm;
        q5_um<=um;q5_uc<=uc;
        q5_pa<=mon_rom[q4_ma];q5_pb<=mon_rom[q4_mb];
        q5_fv<=q4_fv;q5_ft<=q4_ft;q5_fst<=q4_fst;q5_ftt<=q4_ftt;q5_ffx<=q4_ffx;q5_fn5<=q4_fn5;q5_fstun<=q4_fstun;
        q5_bvl<=q4_bvl;q5_bt<=q4_bt;q5_bst<=q4_bst;q5_btt<=q4_btt;q5_bfx<=q4_bfx;q5_bn5<=q4_bn5;q5_bstun<=q4_bstun;
        q5_oa<=oa;q5_oc<=oc;q5_wa<=q4_wa;q5_wsp<=q4_wsp;q5_vig<=q4_vig;
    end

    // ---------------- Q6 ----------------
    function [3:0] vlerp;   // (h0*(4-f)+h1*f+8)>>4
        input [6:0] h0,h1;input [2:0] f;
        reg [8:0] s;
        begin s={2'd0,h0}*(9'd4-{6'd0,f})+{2'd0,h1}*{6'd0,f}+9'd8;vlerp=s[7:4]; end
    endfunction
    wire [11:0] scol=spal[{q5_sid,q5_pen}];
    wire [2:0] stint=(q5_sid==2'd0)?d_ti0:(q5_sid==2'd1)?d_ti1:3'd0;
    reg [11:0] q6_bg,q6_sc;reg [1:0] q6_sa,q6_pl;reg [9:0] q6_y;
    reg q6_s0f,q6_s0r,q6_s1f,q6_s1r,q6_fx;reg [1:0] q6_fa;reg [11:0] q6_fc,q6_tc;reg [1:0] q6_ta,q6_sha;
    reg [1:0] q6_um;reg [11:0] q6_uc;
    reg [11:0] q6_ca,q6_cb;reg q6_va,q6_vb;reg [1:0] q6_fst,q6_bst;reg q6_ft1,q6_bt1;reg [3:0] q6_ffx,q6_bfx;reg q6_fstun,q6_bstun;
    reg [1:0] q6_oa,q6_wa;reg [11:0] q6_oc;reg q6_wsp,q6_vig;
    always @(posedge clk)if(ce)begin
        q6_bg<={vlerp(q5_h0r,q5_h1r,q5_fy),vlerp(q5_h0g,q5_h1g,q5_fy),vlerp(q5_h0b,q5_h1b,q5_fy)};
        q6_sc<=(stint!=3'd0)?avg(scol,tint_colour(stint)):scol;q6_sa<=q5_sin?q5_cov:2'd0;q6_pl<=q5_pl;q6_y<=q5_y;
        q6_s0f<=q5_s0f;q6_s0r<=q5_s0r;q6_s1f<=q5_s1f;q6_s1r<=q5_s1r;q6_fx<=q5_fx;q6_fa<=q5_fa;q6_fc<=q5_fc;
        q6_tc<=q5_parch?inkpal[q5_tcl]:txtpal[q5_tcl];q6_ta<=q5_ta;q6_sha<=q5_parch?2'd0:q5_sha;q6_um<=q5_um;q6_uc<=q5_uc;
        // monsters: palette, visible unless transparent or dissolved
        q6_ca<=mpal[{q5_ft,q5_pa}];q6_cb<=mpal[{q5_bt,q5_pb}];
        q6_va<=q5_fv&&(q5_pa!=4'd0)&&!((q5_fst==2'd2)&&(q5_fn5<q5_ftt));
        q6_vb<=q5_bvl&&(q5_pb!=4'd0)&&!((q5_bst==2'd2)&&(q5_bn5<q5_btt));
        q6_fst<=q5_fst;q6_bst<=q5_bst;q6_ft1<=q5_ftt[1];q6_bt1<=q5_btt[1];q6_ffx<=q5_ffx;q6_bfx<=q5_bfx;
        q6_fstun<=q5_fstun;q6_bstun<=q5_bstun;
        q6_oa<=q5_oa;q6_oc<=q5_oc;q6_wa<=q5_wa;q6_wsp<=q5_wsp;q6_vig<=q5_vig;
    end

    // ---------------- Q7: courtyard glow / library fire flicker / dark tint / flash, platforms, monster effects ----------------
    function [11:0] diss_col;input [3:0] f;
        case(f)4'd0:diss_col=12'h8EF;4'd1:diss_col=12'hF55;4'd2:diss_col=12'hF93;4'd3:diss_col=12'hB7F;4'd7:diss_col=12'hF6A;
            4'd8:diss_col=12'hFC6;4'd9:diss_col=12'hDEF;4'd10:diss_col=12'hF22;default:diss_col=12'h566;endcase
    endfunction
    function [11:0] mon_fx;   // dissolving (spell colour) / hit flash (blinking white) / frozen / stunned dog head
        input [11:0] c;input [1:0] s;input t1;input [3:0] f;input stun;input ice;
        mon_fx=(s==2'd2)?avg(c,diss_col(f)):(s==2'd1&&!t1)?avg(c,12'hFFF):ice?avg(c,C_ICE):stun?avg(c,C_STUN):c;
    endfunction
    wire glow_on=d_glow&&(q6_y>10'd224)&&({1'b0,q6_bg[3:0]}>{1'b0,q6_bg[11:8]}+5'd1)&&(q6_bg[7:4]>4'd3);
    wire fire_on=d_fire&&(q6_bg[11:8]>4'd9)&&(q6_bg[7:4]>4'd6)&&(q6_bg[3:0]<4'd7);
    wire [11:0] c_g=glow_on?blend(q6_bg,C_GLOW,2'd1):fire_on?blend(q6_bg,C_FIRE,2'd1):q6_bg;
    wire [11:0] c_d=d_dk?avg(c_g,C_DARK):c_g;
    wire [11:0] c_f=d_flash?avg(c_d,C_FLASH):c_d;
    reg [11:0] q7_c,q7_sc;reg [1:0] q7_sa;
    reg q7_s0f,q7_s0r,q7_s1f,q7_s1r,q7_fx;reg [1:0] q7_fa;reg [11:0] q7_fc,q7_tc;reg [1:0] q7_ta,q7_sha;
    reg [1:0] q7_um;reg [11:0] q7_uc;
    reg q7_mon;reg [11:0] q7_mc;reg [1:0] q7_oa,q7_wa;reg [11:0] q7_oc;reg q7_wsp,q7_vig;
    always @(posedge clk)if(ce)begin
        q7_c<=(q6_pl==2'd1)?C_PLAT_FILL:(q6_pl==2'd2)?C_PLAT1:(q6_pl==2'd3)?C_PLAT2:c_f;
        q7_sc<=q6_sc;q7_sa<=q6_sa;
        q7_s0f<=q6_s0f;q7_s0r<=q6_s0r;q7_s1f<=q6_s1f;q7_s1r<=q6_s1r;q7_fx<=q6_fx;q7_fa<=q6_fa;q7_fc<=q6_fc;
        q7_tc<=q6_tc;q7_ta<=q6_ta;q7_sha<=q6_sha;q7_um<=q6_um;q7_uc<=q6_uc;
        q7_mon<=q6_va||q6_vb;
        q7_mc<=q6_va?mon_fx(q6_ca,q6_fst,q6_ft1,q6_ffx,q6_fstun,d_ice):mon_fx(q6_cb,q6_bst,q6_bt1,q6_bfx,q6_bstun,d_ice);
        q7_oa<=q6_oa;q7_oc<=q6_oc;q7_wa<=q6_wa;q7_wsp<=q6_wsp;q7_vig<=q6_vig;
    end

    // ---------------- Q8: characters / boats (alpha), monsters on top ----------------
    reg [11:0] q8_c;
    reg q8_s0f,q8_s0r,q8_s1f,q8_s1r,q8_fx;reg [1:0] q8_fa;reg [11:0] q8_fc,q8_tc;reg [1:0] q8_ta,q8_sha;
    reg [1:0] q8_um;reg [11:0] q8_uc;reg [1:0] q8_oa,q8_wa;reg [11:0] q8_oc;reg q8_wsp,q8_vig;
    always @(posedge clk)if(ce)begin
        q8_c<=q7_mon?q7_mc:(q7_sa!=2'd0)?blend(q7_c,q7_sc,q7_sa):q7_c;
        q8_s0f<=q7_s0f;q8_s0r<=q7_s0r;q8_s1f<=q7_s1f;q8_s1r<=q7_s1r;q8_fx<=q7_fx;q8_fa<=q7_fa;q8_fc<=q7_fc;
        q8_tc<=q7_tc;q8_ta<=q7_ta;q8_sha<=q7_sha;q8_um<=q7_um;q8_uc<=q7_uc;
        q8_oa<=q7_oa;q8_oc<=q7_oc;q8_wa<=q7_wa;q8_wsp<=q7_wsp;q8_vig<=q7_vig;
    end

    // ---------------- Q9: shield bubbles (duel; defence: boss snake shield and Protego) ----------------
    reg [11:0] q9_c;
    reg q9_fx;reg [1:0] q9_fa;reg [11:0] q9_fc,q9_tc;reg [1:0] q9_ta,q9_sha;
    reg [1:0] q9_um;reg [11:0] q9_uc;reg [1:0] q9_oa,q9_wa;reg [11:0] q9_oc;reg q9_wsp,q9_vig;
    always @(posedge clk)if(ce)begin
        q9_c<=q8_s0r?(d_shfl0?C_WHITE:d_s0ring):q8_s1r?(d_shfl1?C_WHITE:C_SHIELD_RING):
              (q8_s0f&&d_def)?avg(q8_c,C_BFILL):(q8_s0f||q8_s1f)?avg(q8_c,C_SHIELD_FILL):q8_c;
        q9_fx<=q8_fx;q9_fa<=q8_fa;q9_fc<=q8_fc;q9_tc<=q8_tc;q9_ta<=q8_ta;q9_sha<=q8_sha;q9_um<=q8_um;q9_uc<=q8_uc;
        q9_oa<=q8_oa;q9_oc<=q8_oc;q9_wa<=q8_wa;q9_wsp<=q8_wsp;q9_vig<=q8_vig;
    end

    // ---------------- Q10: spell effect (alpha), dark curse orb ----------------
    wire [11:0] c10=q9_fx?blend(q9_c,q9_fc,q9_fa):q9_c;
    reg [11:0] q10_c,q10_tc;reg [1:0] q10_ta,q10_sha;reg [1:0] q10_um,q10_wa;reg [11:0] q10_uc;reg q10_wsp,q10_vig;
    always @(posedge clk)if(ce)begin
        q10_c<=(q9_oa!=2'd0)?blend(c10,q9_oc,q9_oa):c10;
        q10_tc<=q9_tc;q10_ta<=q9_ta;q10_sha<=q9_sha;q10_um<=q9_um;q10_uc<=q9_uc;q10_wa<=q9_wa;q10_wsp<=q9_wsp;q10_vig<=q9_vig;
    end

    // ---------------- Q11: Patronum wave ----------------
    reg [11:0] q11_c,q11_tc;reg [1:0] q11_ta,q11_sha;reg [1:0] q11_um;reg [11:0] q11_uc;reg q11_vig;
    always @(posedge clk)if(ce)begin
        q11_c<=(q10_wa!=2'd0)?blend(q10_c,C_WAVE,q10_wa):q10_wsp?C_WHITE:q10_c;
        q11_tc<=q10_tc;q11_ta<=q10_ta;q11_sha<=q10_sha;q11_um<=q10_um;q11_uc<=q10_uc;q11_vig<=q10_vig;
    end

    // ---------------- Q12: interface panels, damage vignette, then text ----------------
    wire [11:0] c12=(q11_um==2'd2)?q11_uc:(q11_um==2'd1)?blend(q11_c,q11_uc,2'd2):(q11_um==2'd3)?blend(q11_c,q11_uc,2'd1):q11_c;
    wire [11:0] c12v=q11_vig?blend(c12,C_VIG,2'd2):c12;
    reg [11:0] q12_c,q12_tc;reg [1:0] q12_ta,q12_sha;
    always @(posedge clk)if(ce)begin q12_c<=c12v;q12_tc<=q11_tc;q12_ta<=q11_ta;q12_sha<=q11_sha;end
    // ---------------- Q13: text drop shadow (1/4 or 3/4 black), then the glyph by its coverage ----------------
    wire [11:0] c13=(q12_sha!=2'd0)?blend(q12_c,12'h000,q12_sha):q12_c;
    always @(posedge clk)if(ce)rgb<=(q12_ta!=2'd0)?blend(c13,q12_tc,q12_ta):c13;
endmodule
