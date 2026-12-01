`timescale 1ns/1ps
// 96x64 RGB565 UI renderer for the OLED (Yichun: OLED layout v2). Model: training/oled_reference.py,
// frame-exact test: sim/tb_oled_ui.sv.
//
//  +--------------------------------+------------+
//  | 28x28 drawing canvas (2x2 px    | mode chip  |  P1/P2 TURN, PRACTICE, DEFENCE, MENU, OVER
//  | cells at 4,4), cursor; frame    | * status   |  coloured dot + READY / BUSY / WAIT / EMPTY / NO USB
//  | colour = state: green ready,    | +--------+ |  (v11.1: after a recognition the status is the rune
//  |                                 |            |   similarity: SIM nn green, WEAK nn orange below 60)
//  | yellow recognising, red locked, | |  big   | |  framed recognised digit (gold frame when valid)
//  | grey menu;                     | | digit  | |
//  | gold corners                    | +--------+ |
//  |                                 | SPELL NAME |  duel / defence spell of the digit
//  |                                 | mini HUD   |  duel: both HP bars; defence: lives as hearts;
//  +--------------------------------+------------+  practice: SIM nnn
//  Menu: the canvas shows the selected number in gold; the right side lists the three modes with a
//  yellow highlight bar on the selected one, CLICK GO and the mouse state.
//  v12: the PvE level select is shown like the menu (1 EASY / 2 HARD / 3 BOSS); with the settings open
//  (SW7) the chip reads SETTINGS and the status PAUSED; after a recognition the status is the spell
//  grade (PERFECT gold, EXCELLNT green, GOOD yellow, FAIL red; thresholds of game_ctrl.v) and Rune
//  Practice shows "SIM nnn" on its bottom line; in the duel a bar under the canvas is the 2 s drawing
//  time (grey before the first stroke, yellow, red in the last 2/3 s; TIME UP when it ran out).
//
// 4-stage pipeline, every stage register-to-register (LATENCY = 4, UI_LATENCY in basys3_cnn_top.v):
//   stage 1: pixel_index -> (px,py)
//   stage 2: geometry, text character, glyph index; all non-text layers resolved to one colour
//   stage 3: canvas bitmap read and font lookups
//   stage 4: colour priority: big digit > text > cursor > ink > other layers
module oled_ui(
    input wire clk,input wire ce,
    input wire [12:0] pixel_index,input wire [783:0] bitmap,
    input wire [5:0] cursor_x,input wire [5:0] cursor_y,
    input wire mouse_ready,input wire busy,input wire result_valid,input wire empty,
    input wire [3:0] prediction,
    input wire game_player,input wire game_ready,input wire game_over,
    input wire [2:0] screen,input wire [1:0] menu_sel,  // screen 4 = PvE level select (menu_sel = level)
    input wire [6:0] hp_p1,input wire [6:0] hp_p2,input wire [2:0] lives,
    input wire [6:0] sim,                 // rune similarity of the last recognition, 0..100 %
    input wire settings,                  // v12: SW7 settings open
    input wire draw_on,input wire [6:0] draw_t,input wire time_up,   // v12: PvP drawing time (ticks left of 120)
    output reg [15:0] color
);
    localparam [15:0] C_GREEN=16'h07e0,C_YELLOW=16'hffe0,C_RED=16'hf800,C_P1=16'h665f,C_P2=16'hfccc,C_GREY=16'h4208,
        C_GOLD=16'hfe60,C_TEAL=16'h067f,C_PURPLE=16'ha81f,C_ORANGE=16'hfc00,C_DARK=16'h2104,C_WHITE=16'hffff,
        C_CYAN=16'h07ff,C_BLACK=16'h0000;
    function [63:0] spell_name;   // spell of a recognised digit (game_ctrl.v)
        input [3:0] d;
        case(d)
            4'd0:spell_name="SHIELD  ";4'd1:spell_name="SPARK   ";4'd2:spell_name="FIREBALL";4'd3:spell_name="FROST   ";
            4'd4:spell_name="THUNDER ";4'd5:spell_name="HEAL    ";4'd6:spell_name="HEX     ";4'd7:spell_name="BEAM    ";
            4'd8:spell_name="METEOR  ";default:spell_name="MANA    ";
        endcase
    endfunction
    function [63:0] def_spell_name;   // Dark Arts Defence spell of a recognised digit (defence_ctrl.v)
        input [3:0] d;
        case(d)
            4'd0:def_spell_name="PROTEGO ";4'd1:def_spell_name="STUPEFY ";4'd2:def_spell_name="INCENDIO";
            4'd3:def_spell_name="VIPERA  ";4'd7:def_spell_name="EXPELLI ";4'd8:def_spell_name="BOMBARDA";
            4'd9:def_spell_name="PATRONUM";default:def_spell_name="NO SPELL";
        endcase
    endfunction
    function [14:0] font;
        input [7:0] c;
        begin case(c)
            "0":font=15'b111_101_101_101_111;"1":font=15'b010_110_010_010_111;
            "2":font=15'b111_001_111_100_111;"3":font=15'b111_001_111_001_111;
            "4":font=15'b101_101_111_001_001;"5":font=15'b111_100_111_001_111;
            "6":font=15'b111_100_111_101_111;"7":font=15'b111_001_010_010_010;
            "8":font=15'b111_101_111_101_111;"9":font=15'b111_101_111_001_111;
            "A":font=15'b010_101_111_101_101;"B":font=15'b110_101_110_101_110;
            "C":font=15'b111_100_100_100_111;"D":font=15'b110_101_101_101_110;
            "E":font=15'b111_100_110_100_111;"F":font=15'b111_100_110_100_100;
            "G":font=15'b111_100_101_101_111;"H":font=15'b101_101_111_101_101;
            "I":font=15'b111_010_010_010_111;"K":font=15'b101_101_110_101_101;"L":font=15'b100_100_100_100_111;
            "M":font=15'b101_111_111_101_101;"N":font=15'b101_111_111_111_101;
            "O":font=15'b111_101_101_101_111;"P":font=15'b111_101_111_100_100;
            "R":font=15'b110_101_110_101_101;"S":font=15'b111_100_111_001_111;
            "T":font=15'b111_010_010_010_010;"U":font=15'b101_101_101_101_111;
            "V":font=15'b101_101_101_101_010;"W":font=15'b101_101_111_111_101;
            "X":font=15'b101_101_010_101_101;"Y":font=15'b101_101_010_010_010;
            "-":font=15'b000_000_111_000_000;default:font=0;
        endcase end
    endfunction

    function [7:0] text_char;
        input [63:0] word;input [2:0] index;
        text_char=word[8*(7-index)+:8];
    endfunction
    function heart;     // 5x5 heart, row hy, column hx
        input [2:0] hx,hy;
        reg [4:0] r;
        begin
            case(hy)3'd0:r=5'b01010;3'd1,3'd2:r=5'b11111;3'd3:r=5'b01110;default:r=5'b00100;endcase
            heart=r[3'd4-hx];
        end
    endfunction

    // ---------------- stage 1: index -> (px,py) ----------------
    // pixel_index = py*96+px and 96 = 3*32, so index/32 = 3*py + px/32.
    wire [7:0] index_hi=pixel_index[12:5];
    wire [7:0] index_hi_div3=index_hi/8'd3;
    wire [7:0] index_hi_mod3=index_hi%8'd3;
    reg [6:0] px;reg [5:0] py;
    always @(posedge clk)if(ce)begin
        py<=index_hi_div3[5:0];
        px<={index_hi_mod3[1:0],pixel_index[4:0]};
    end

    // ---------------- state (changes slowly) ----------------
    wire lvl=(screen==3'd4),menu=(screen==3'd0)||lvl,duel=(screen==3'd1),prac=(screen==3'd2),defs=(screen==3'd3);
    wire game_wait=(duel || defs) && !game_ready && !game_over;   // a spell animation / cutscene plays
    wire locked=(duel || defs) && game_over;
    reg [63:0] st_text;reg [15:0] st_col;
    // "SIM nnn" / "WEAK nn" (no leading zeros), 8 characters
    wire sim_h=(sim>=7'd100);
    wire [6:0] sim_r=sim_h?sim-7'd100:sim;
    wire [14:0] sim_m={8'd0,sim_r}*15'd205;
    wire [3:0] sim_t=sim_m[14:11],sim_o=sim_r-{sim_t,3'b0}-{sim_t,1'b0};   // tens, ones (sim_r < 100)
    wire [7:0] ch_t=8'h30+{4'd0,sim_t},ch_o=8'h30+{4'd0,sim_o};
    wire [23:0] sim_digits=sim_h?{8'h31,ch_t,ch_o}:(sim_r>=7'd10)?{ch_t,ch_o,8'h20}:{ch_o,16'h2020};
    wire [63:0] sim_text={"SIM ",sim_digits,8'h20};
    // grade of the similarity (game_ctrl.v GRADE_P / GRADE_E / GRADE_G)
    wire [63:0] grade_text=(sim>=7'd95)?"PERFECT ":(sim>=7'd80)?"EXCELLNT":(sim>=7'd60)?"GOOD    ":"FAIL    ";
    // the grade word takes the whole line (no status dot), so EXCELLNT fits
    wire st_wide=!settings && mouse_ready && !busy && !(duel && time_up) && !game_wait && !locked &&
                 !empty && result_valid;
    wire [15:0] grade_col=(sim>=7'd95)?C_GOLD:(sim>=7'd80)?C_GREEN:(sim>=7'd60)?C_YELLOW:C_RED;
    always @*begin
        if(settings)begin st_text="PAUSED  ";st_col=C_YELLOW;end
        else if(!mouse_ready)begin st_text="NO USB  ";st_col=C_RED;end
        else if(busy)begin st_text="BUSY    ";st_col=C_YELLOW;end
        else if(duel && time_up)begin st_text="TIME UP ";st_col=C_RED;end
        else if(game_wait)begin st_text="WAIT    ";st_col=C_RED;end
        else if(locked)begin st_text="OVER    ";st_col=C_RED;end
        else if(empty)begin st_text="EMPTY   ";st_col=C_ORANGE;end
        else if(result_valid)begin st_text=grade_text;st_col=grade_col;end
        else begin st_text="READY   ";st_col=C_GREEN;end
    end
    wire [63:0] hdr_text=settings?"SETTINGS":lvl?"LEVEL   ":menu?"MENU    ":defs?(game_over?"OVER    ":"DEFENCE "):
                         prac?"PRACTICE":game_over?"OVER    ":game_player?"P2 TURN ":"P1 TURN ";
    wire [15:0] hdr_col=(menu||settings)?C_GOLD:(game_over&&!prac)?C_GREY:defs?C_PURPLE:prac?C_TEAL:
                        game_player?C_P2:C_P1;
    wire [15:0] frame_col=menu?C_GREY:busy?C_YELLOW:(game_wait||locked||!mouse_ready)?C_RED:C_GREEN;
    wire [11:0] hp1_m={5'd0,hp_p1}*12'd39,hp2_m={5'd0,hp_p2}*12'd39;   // HP bar fill = hp*15/100
    wire [3:0] fill1=hp1_m[11:8],fill2=hp2_m[11:8];

    // ---------------- stage 2: geometry, text, other layers ----------------
    wire [5:0] canvas_x=(px-7'd4)>>1,canvas_y=(py-6'd4)>>1;
    wire [9:0] canvas_address=canvas_y*10'd28+canvas_x;
    wire canvas_region=px>=4 && px<60 && py>=4 && py<60;
    wire border=px>=3 && px<=60 && py>=3 && py<=60 && (px==3 || px==60 || py==3 || py==60);
    wire border_corner=(px<7 || px>56) && (py<7 || py>56);
    wire cursor=!menu && mouse_ready &&
        (((px==cursor_x+4) && (py>=cursor_y+3) && (py<=cursor_y+5)) ||
         ((py==cursor_y+4) && (px>=cursor_x+3) && (px<=cursor_x+5)));
    // text rows of the right column: word, first x, colour
    reg [63:0] text;reg [2:0] font_y;reg text_region;reg [15:0] text_color;reg [6:0] tx0;
    always @*begin
        text=0;font_y=0;text_region=0;text_color=C_GREEN;tx0=7'd64;
        if(py>=2 && py<7)begin text=hdr_text;font_y=py-2;text_region=1;text_color=C_BLACK;end
        else if(menu)begin
            if(py>=13 && py<18)begin text=lvl?"1 EASY  ":"1 DUEL  ";font_y=py-13;text_region=1;text_color=(menu_sel==2'd0)?C_BLACK:C_GREEN;end
            else if(py>=23 && py<28)begin text=lvl?"2 HARD  ":"2 RUNES ";font_y=py-23;text_region=1;text_color=(menu_sel==2'd1)?C_BLACK:C_GREEN;end
            else if(py>=33 && py<38)begin text=lvl?"3 BOSS  ":"3 DARK  ";font_y=py-33;text_region=1;text_color=(menu_sel==2'd2)?C_BLACK:C_GREEN;end
            else if(py>=46 && py<51)begin text="CLICK GO";font_y=py-46;text_region=1;text_color=C_GOLD;end
            else if(py>=57 && py<62)begin text=mouse_ready?"MOUSE   ":"NO USB  ";font_y=py-57;text_region=1;
                text_color=mouse_ready?C_GREEN:C_RED;end
        end else begin
            if(py>=11 && py<16)begin text=st_text;font_y=py-11;text_region=1;text_color=st_col;tx0=st_wide?7'd64:7'd68;end
            else if(py>=50 && py<55)begin
                text=result_valid?(defs?def_spell_name(prediction):spell_name(prediction)):"C GO    ";
                text_color=result_valid?C_WHITE:C_GREEN;
                font_y=py-50;text_region=1;
            end else if(py>=57 && py<62 && prac && result_valid)begin
                text=sim_text;font_y=py-57;text_region=1;text_color=grade_col;
            end
        end
    end
    wire [6:0] tdx=px-tx0;
    wire [2:0] character_index=tdx[4:2];
    wire [1:0] font_x=tdx[1:0];
    // big digit: game (recognised digit in the box) or menu (selected number in the canvas)
    wire large_on=menu?(px>=26 && px<38 && py>=22 && py<42):(px>=72 && px<84 && py>=23 && py<43);
    wire [6:0] lx=menu?px-7'd26:px-7'd72;
    wire [5:0] ly=menu?py-6'd22:py-6'd23;
    wire [3:0] large_index=4'd14-({1'b0,ly[4:2]}*4'd3+{2'd0,lx[3:2]});
    wire [7:0] large_char=menu?(8'd49+{6'd0,menu_sel}):result_valid?(8'd48+{4'd0,prediction}):8'h2d;
    wire [15:0] large_col=menu?C_GOLD:result_valid?C_WHITE:C_GREY;
    // other layers, highest first: hearts / HP bars, status dot, digit box, canvas frame, menu bar / header chip
    wire [4:0] hx5=px-7'd64;
    wire [10:0] hi11={6'd0,hx5}*11'd43;
    wire [2:0] hidx=hi11[10:8];
    wire [2:0] hcol=hx5-{hidx,1'b0}-{hidx,2'b00};
    // PvP drawing time bar under the canvas: 56 px for 120 ticks, length = (t*30)>>6
    wire [12:0] tb_m={6'd0,draw_t}*13'd30;
    wire [6:0] tb_len=tb_m[12:6];
    wire tbar=duel && game_ready && !game_over && py>=62 && px>=4 && px<60;
    wire [15:0] tbar_col=time_up?C_RED:!draw_on?C_GREY:(draw_t<7'd40)?C_RED:C_YELLOW;
    reg [15:0] bg;reg bg_on;
    always @*begin
        bg_on=1;bg=C_BLACK;
        if(tbar && (px-7'd4)<(time_up?7'd56:tb_len))bg=tbar_col;
        else if(!menu && defs && py>=57 && py<62 && px>=64 && px<94 && hcol<3'd5 && heart(hcol,py-6'd57))
            bg=({1'b0,hidx}<{1'b0,lives})?C_RED:C_DARK;
        else if(!menu && duel && py>=58 && py<62 && px>=64 && px<79)
            bg=((px-7'd64)<{3'd0,fill1})?C_P1:C_DARK;
        else if(!menu && duel && py>=58 && py<62 && px>=81 && px<96)
            bg=((px-7'd81)<{3'd0,fill2})?C_P2:C_DARK;
        else if(!menu && !st_wide && px>=64 && px<67 && py>=12 && py<15)bg=st_col;
        else if(!menu && px>=67 && px<=88 && py>=19 && py<=46 && (px==67 || px==88 || py==19 || py==46))
            bg=result_valid?C_GOLD:C_GREY;
        else if(border)bg=border_corner?C_GOLD:frame_col;
        else if(menu && px>=63 && ((py>=11 && py<20 && menu_sel==2'd0)||(py>=21 && py<30 && menu_sel==2'd1)||
                                   (py>=31 && py<40 && menu_sel==2'd2)))bg=C_YELLOW;
        else if(px>=63 && py<9)bg=hdr_col;
        else bg_on=0;
    end
    reg [9:0] s2_canvas_address;reg [7:0] s2_char,s2_large_char;reg [3:0] s2_glyph_index,s2_large_index;
    reg s2_canvas,s2_cursor,s2_text,s2_large,s2_bg;reg [15:0] s2_tcolor,s2_lcolor,s2_bgc;
    always @(posedge clk)if(ce)begin
        s2_canvas_address<=canvas_address;
        s2_canvas<=canvas_region;
        s2_cursor<=canvas_region && cursor;
        s2_text<=px>=tx0 && text_region && font_x<2'd3;
        s2_char<=text_char(text,character_index);
        s2_glyph_index<=4'd14-({1'b0,font_y}*4'd3+{2'd0,font_x});
        s2_tcolor<=text_color;
        s2_large<=large_on;s2_large_char<=large_char;s2_large_index<=large_index;s2_lcolor<=large_col;
        s2_bg<=bg_on;s2_bgc<=bg;
    end

    // ---------------- stage 3: bitmap and font lookups ----------------
    wire [14:0] text_glyph=font(s2_char);
    wire [14:0] large_glyph=font(s2_large_char);
    reg s3_canvas_bit,s3_text_bit,s3_large_bit;
    reg s3_canvas,s3_cursor,s3_text,s3_large,s3_bg;reg [15:0] s3_tcolor,s3_lcolor,s3_bgc;
    always @(posedge clk)if(ce)begin
        s3_canvas_bit<=bitmap[s2_canvas_address];
        s3_text_bit<=text_glyph[s2_glyph_index];
        s3_large_bit<=large_glyph[s2_large_index];
        s3_canvas<=s2_canvas;s3_cursor<=s2_cursor;s3_text<=s2_text;s3_large<=s2_large;s3_bg<=s2_bg;
        s3_tcolor<=s2_tcolor;s3_lcolor<=s2_lcolor;s3_bgc<=s2_bgc;
    end

    // ---------------- stage 4: colour priority ----------------
    always @(posedge clk)if(ce)begin
        if(s3_large && s3_large_bit)color<=s3_lcolor;
        else if(s3_text && s3_text_bit)color<=s3_tcolor;
        else if(s3_cursor)color<=C_CYAN;
        else if(s3_canvas && s3_canvas_bit)color<=C_WHITE;
        else if(s3_canvas)color<=C_BLACK;
        else if(s3_bg)color<=s3_bgc;
        else color<=C_BLACK;
    end
endmodule
