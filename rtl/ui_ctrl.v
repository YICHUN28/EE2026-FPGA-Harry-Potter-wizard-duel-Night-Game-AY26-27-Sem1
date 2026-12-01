`timescale 1ns/1ps
// =============================================================================
// ui_ctrl - screens, switches, settings and the PvP drawing time limit (v12, Chang Yichun)
//
// One place for every "what does this input do on this screen" decision, so the game modules stay
// unaware of the board's buttons and switches.
//
// Screens (screen): 0 start menu, 1 Wizard Duel (PvP), 2 Rune Practice, 3 Dark Arts Defence (PvE),
// 4 PvE level select. Power-up and btnR (rst) open the start menu.
//   start menu    mouse height / btnU (next) / btnD (back) choose; BTNC, middle click or a left click
//                 (on release) starts: Duel, Practice, or the level select for Dark Arts Defence
//   level select  the same controls choose Level 1 Easy / 2 Hard / 3 Boss Battle and start it
//   PvE game over BTNC / middle click: play the level again; left click: back to the level select
//
// Switches (sw_rise = synchronised rising edge, one clock; only while the settings are closed):
//   Wizard Duel   P1: SW15 / SW14 healing potion 1 / 2, SW13 / SW12 mana potion 1 / 2
//                 P2: SW0 / SW1 healing potion 1 / 2,   SW2 / SW3 mana potion 1 / 2   -> item_req[7:0]
//   Defence       SW0 Freeze (Time Freeze), SW1 Destroy all (Bomb)                   -> def_frz / def_boom
//   any screen    SW7 settings
// Only an OFF -> ON edge acts, and only on the screen it belongs to, so a switch left ON (or flipped on
// another screen) does nothing until it goes OFF and ON again. The one-time use is latched in the game
// modules (game_ctrl item_used, defence_ctrl frz_left / boom_left), which a new game clears.
//
// Settings (SW7 ON, highest priority): the game below is paused (pause), the canvas is locked and no
// button / click / switch reaches the game. List: "Instructions / Game Manual" (and "Exit Game" while a
// game runs). btnU / btnD / mouse height choose, BTNC / middle / left click confirm. Exit Game goes to
// the start menu (the list then shows only Instructions). Manual: btnU or left click next page, btnD or
// right click previous page, BTNC or middle click back to the list. SW7 OFF returns to the screen
// below, which goes on where it stopped.
//
// PvP drawing time limit: when the current player starts drawing (first left-button paint while the
// duel waits for the rune) DRAW_TICKS (120 = 2 s) start counting down at 60 Hz; the settings pause
// it. At 0 the canvas is locked (time_up) and auto_go submits the drawing once (the CNN time is not
// counted). It is cleared when the duel stops waiting (cast resolved, next turn). Only in the duel.
// =============================================================================
module ui_ctrl #(
    parameter TICK_CYCLES = 1666667,       // 60 Hz
    parameter [6:0] DRAW_TICKS = 7'd120,   // PvP drawing time: 2 s
    parameter [2:0] MAN_PAGES = 3'd6       // pages of the game manual
)(
    input  wire        clk,
    input  wire        rst,                // app reset (btnR) or power-up
    // buttons / mouse (one-clock pulses)
    input  wire        go,                 // BTNC or middle click
    input  wire        btn_next,           // btnU
    input  wire        btn_back,           // btnD (short press)
    input  wire        left_release,       // left button released
    input  wire        right_click,        // right button pressed
    input  wire        paint_start,        // a left-button mouse packet (drawing)
    input  wire [5:0]  cursor_y,
    input  wire [15:0] sw,                 // synchronised switch levels
    input  wire [15:0] sw_rise,            // synchronised rising edges
    // game status
    input  wire        duel_ready,         // game_ctrl waits for the rune
    input  wire        def_over,           // Dark Arts Defence ended (won or lost)
    input  wire        rec_busy,           // recognition running
    // screens
    output reg  [2:0]  screen,
    output reg  [1:0]  menu_sel,           // start menu card
    output reg  [1:0]  lvl_sel,            // level select card (0..2)
    output wire [1:0]  stage,              // level being played (1..3)
    output reg         start_game,         // pulse: a game screen was entered (clean canvas, OLED on)
    output wire        def_restart,        // pulse: play the PvE level again
    // settings and manual
    output wire        settings_on,
    output wire        set_ingame,         // "Exit Game" offered
    output reg         set_manual,         // 1 manual page shown, 0 the list
    output reg  [2:0]  set_page,
    output reg         set_sel,            // 0 Instructions, 1 Exit Game
    // switches routed to the game of this screen
    output wire [7:0]  item_req,
    output wire        def_frz,
    output wire        def_boom,
    // PvP drawing time limit
    output reg         draw_on,
    output reg  [6:0]  draw_t,             // ticks left
    output reg         time_up,            // canvas locked, drawing submitted
    output reg         auto_go,            // pulse: submit the drawing
    output wire        game_input          // buttons / clicks may reach the game (settings closed)
);
    localparam [2:0] SCR_MENU=3'd0, SCR_DUEL=3'd1, SCR_PRACTICE=3'd2, SCR_DEFENCE=3'd3, SCR_LEVEL=3'd4;
    assign settings_on = sw[7];
    assign game_input = !settings_on;
    assign set_ingame = (screen == SCR_DUEL) || (screen == SCR_PRACTICE) || (screen == SCR_DEFENCE);
    wire click = go || left_release;
    // stage follows the level card, so defence_ctrl (reset while inactive) already holds the new level
    // on the clock the game screen opens
    assign stage = lvl_sel + 2'd1;

    // ---------------- switches: the screen decides what an OFF -> ON edge means ----------------
    wire in_duel = (screen == SCR_DUEL) && game_input, in_def = (screen == SCR_DEFENCE) && game_input;
    assign item_req = in_duel ? {sw_rise[3], sw_rise[2], sw_rise[1], sw_rise[0],
                                 sw_rise[12], sw_rise[13], sw_rise[14], sw_rise[15]} : 8'd0;
    assign def_frz  = in_def && sw_rise[0];
    assign def_boom = in_def && sw_rise[1];
    assign def_restart = in_def && def_over && go;

    // ---------------- screens and settings ----------------
    reg [5:0] last_y;
    wire y_moved = (cursor_y != last_y);
    wire [1:0] y_third = (cursor_y >= 6'd42) ? 2'd2 : (cursor_y >= 6'd28) ? 2'd1 : 2'd0;
    always @(posedge clk) begin
        if (rst) begin
            screen <= SCR_MENU; menu_sel <= 2'd0; lvl_sel <= 2'd0; start_game <= 1'b0;
            set_manual <= 1'b0; set_page <= 3'd0; set_sel <= 1'b0; last_y <= cursor_y;
        end else begin
            start_game <= 1'b0; last_y <= cursor_y;
            if (sw_rise[7]) begin set_manual <= 1'b0; set_page <= 3'd0; set_sel <= 1'b0; end   // settings open on the list
            else if (settings_on) begin
                if (!set_manual) begin                                   // list
                    if (set_ingame && (btn_next || btn_back)) set_sel <= ~set_sel;
                    else if (set_ingame && y_moved) set_sel <= (cursor_y >= 6'd32);
                    if (click) begin
                        if (set_sel && set_ingame) begin                 // Exit Game
                            screen <= SCR_MENU; start_game <= 1'b1; set_sel <= 1'b0;
                        end else begin set_manual <= 1'b1; set_page <= 3'd0; end
                    end
                end else begin                                           // manual pages
                    if (go) set_manual <= 1'b0;
                    else if (btn_next || left_release) set_page <= (set_page == MAN_PAGES - 3'd1) ? 3'd0 : set_page + 3'd1;
                    else if (btn_back || right_click) set_page <= (set_page == 3'd0) ? MAN_PAGES - 3'd1 : set_page - 3'd1;
                end
                if (!set_ingame) set_sel <= 1'b0;
            end else case (screen)
                SCR_MENU:
                    if (click) begin
                        if (menu_sel == 2'd2) begin screen <= SCR_LEVEL; lvl_sel <= 2'd0; end
                        else begin screen <= (menu_sel == 2'd1) ? SCR_PRACTICE : SCR_DUEL; start_game <= 1'b1; end
                    end
                    else if (btn_next) menu_sel <= (menu_sel == 2'd2) ? 2'd0 : menu_sel + 2'd1;
                    else if (btn_back) menu_sel <= (menu_sel == 2'd0) ? 2'd2 : menu_sel - 2'd1;
                    else if (y_moved) menu_sel <= y_third;
                SCR_LEVEL:
                    if (click) begin screen <= SCR_DEFENCE; start_game <= 1'b1; end
                    else if (btn_next) lvl_sel <= (lvl_sel == 2'd2) ? 2'd0 : lvl_sel + 2'd1;
                    else if (btn_back) lvl_sel <= (lvl_sel == 2'd0) ? 2'd2 : lvl_sel - 2'd1;
                    else if (y_moved) lvl_sel <= y_third;
                SCR_DEFENCE:
                    if (def_over && left_release) screen <= SCR_LEVEL;
                default: ;
            endcase
        end
    end

    // ---------------- PvP drawing time limit ----------------
    reg [31:0] tick_count; reg tick;
    always @(posedge clk)
        if (rst) begin tick_count <= 0; tick <= 1'b0; end
        else if (tick_count == TICK_CYCLES - 1) begin tick_count <= 0; tick <= 1'b1; end
        else begin tick_count <= tick_count + 1'b1; tick <= 1'b0; end
    wire duel_wait = (screen == SCR_DUEL) && duel_ready;
    always @(posedge clk) begin
        if (rst || !duel_wait) begin draw_on <= 1'b0; draw_t <= DRAW_TICKS; time_up <= 1'b0; auto_go <= 1'b0; end
        else begin
            auto_go <= 1'b0;
            if (rec_busy) draw_on <= 1'b0;                               // submitted (BTNC / middle click)
            else if (!draw_on && !time_up && paint_start && game_input) begin draw_on <= 1'b1; draw_t <= DRAW_TICKS; end
            else if (draw_on && tick && game_input) begin                // the settings pause the countdown
                if (draw_t == 7'd1) begin draw_t <= 7'd0; draw_on <= 1'b0; time_up <= 1'b1; auto_go <= 1'b1; end
                else draw_t <= draw_t - 7'd1;
            end
        end
    end
endmodule
