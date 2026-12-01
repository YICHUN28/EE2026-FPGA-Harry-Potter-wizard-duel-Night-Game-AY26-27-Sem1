`timescale 1ns/1ps
// ui_ctrl (v12): screens, switch routing, settings / manual, PvP drawing time limit.
// Checks every potion switch mapping, one action per OFF -> ON edge, switches isolated by mode
// (the same switch is a P2 potion in the duel, Freeze / Bomb in Dark Arts Defence, nothing in
// Rune Practice), settings priority (no game input, pause), Exit Game, manual paging, level select and
// PvE retry / back, and the 2 s drawing limit (start on the first stroke, pause, auto submit, reset).
module tb_ui_ctrl;
    reg clk=0;always #5 clk=~clk;
    localparam TICK=4;
    reg rst=1,go=0,btn_next=0,btn_back=0,left_release=0,right_click=0,paint_start=0;
    reg [5:0] cursor_y=0;reg [15:0] sw=0,sw_prev=0;wire [15:0] sw_rise=sw&~sw_prev;
    always @(posedge clk)sw_prev<=sw;
    reg duel_ready=0,def_over=0,rec_busy=0;
    wire [2:0] screen,set_page;wire [1:0] menu_sel,lvl_sel,stage;wire start_game,def_restart,settings_on,set_ingame,set_manual,set_sel;
    wire [7:0] item_req;wire def_frz,def_boom,draw_on,time_up,auto_go,game_input;wire [6:0] draw_t;
    ui_ctrl #(.TICK_CYCLES(TICK)) dut(.clk(clk),.rst(rst),.go(go),.btn_next(btn_next),.btn_back(btn_back),.left_release(left_release),
        .right_click(right_click),.paint_start(paint_start),.cursor_y(cursor_y),.sw(sw),.sw_rise(sw_rise),.duel_ready(duel_ready),
        .def_over(def_over),.rec_busy(rec_busy),.screen(screen),.menu_sel(menu_sel),.lvl_sel(lvl_sel),.stage(stage),
        .start_game(start_game),.def_restart(def_restart),.settings_on(settings_on),.set_ingame(set_ingame),.set_manual(set_manual),
        .set_page(set_page),.set_sel(set_sel),.item_req(item_req),.def_frz(def_frz),.def_boom(def_boom),
        .draw_on(draw_on),.draw_t(draw_t),.time_up(time_up),.auto_go(auto_go),
        .game_input(game_input));
    // pulse counters
    integer n_item[0:7],n_frz=0,n_boom=0,n_start=0,n_restart=0,n_auto=0,k;
    initial for(k=0;k<8;k++)n_item[k]=0;
    always @(posedge clk)begin
        for(k=0;k<8;k++)if(item_req[k])n_item[k]++;
        if(def_frz)n_frz++;if(def_boom)n_boom++;if(start_game)n_start++;if(def_restart)n_restart++;if(auto_go)n_auto++;
    end
    localparam P_GO=0,P_NEXT=1,P_BACK=2,P_LEFT=3,P_RIGHT=4,P_PAINT=5;
    task automatic pulse(input int which);
        @(negedge clk);
        case(which)P_GO:go=1;P_NEXT:btn_next=1;P_BACK:btn_back=1;P_LEFT:left_release=1;P_RIGHT:right_click=1;default:paint_start=1;endcase
        @(negedge clk);go=0;btn_next=0;btn_back=0;left_release=0;right_click=0;paint_start=0;repeat(2)@(negedge clk);
    endtask
    task automatic flip(input int s,input bit v);
        @(negedge clk);sw[s]=v;repeat(3)@(negedge clk);
    endtask
    task automatic expect_eq(input int got,input int want,input string what);
        if(got!==want)$fatal(1,"%s: got %0d expected %0d",what,got,want);
    endtask
    // the eight potion switches of the duel in item_req bit order
    function automatic int pot_sw(input int i);
        case(i)0:return 15;1:return 14;2:return 13;3:return 12;4:return 0;5:return 1;6:return 2;default:return 3;endcase
    endfunction
    int i,b4,ib4;
    function automatic int items_total();
        int t;t=0;for(int j=0;j<8;j++)t+=n_item[j];return t;
    endfunction
    initial begin
        repeat(4)@(negedge clk);rst=0;repeat(2)@(negedge clk);
        expect_eq(screen,0,"power-up: start menu");
        // ---- the same switches do nothing on the start menu
        for(i=0;i<16;i++)if(i!=7)begin flip(i,1);flip(i,0);end
        for(i=0;i<8;i++)expect_eq(n_item[i],0,"menu: no potion");
        expect_eq(n_frz+n_boom,0,"menu: no PvE item");
        // ---- menu: btnU / btnD / mouse height, start the duel
        pulse(P_NEXT);expect_eq(menu_sel,1,"btnU");pulse(P_BACK);pulse(P_BACK);expect_eq(menu_sel,2,"btnD wraps");
        @(negedge clk);cursor_y=10;repeat(2)@(negedge clk);expect_eq(menu_sel,0,"mouse up");
        b4=n_start;pulse(P_LEFT);expect_eq(screen,1,"click: Wizard Duel");expect_eq(n_start,b4+1,"start pulse");
        // ---- PvP potions: every switch maps to its own item, once per OFF->ON edge
        for(i=0;i<8;i++)begin
            flip(pot_sw(i),1);expect_eq(n_item[i],1,"potion switch maps to its own item");
            repeat(20)@(negedge clk);expect_eq(n_item[i],1,"a switch left ON fires once");
            flip(pot_sw(i),0);flip(pot_sw(i),1);expect_eq(n_item[i],2,"OFF->ON again: a new request");
            flip(pot_sw(i),0);
        end
        expect_eq(n_frz+n_boom,0,"duel: SW0 / SW1 are P2 potions, never Freeze / Bomb");
        flip(0,1);flip(0,0);
        expect_eq(n_item[4],3,"SW0 in the duel: P2 healing potion 1");
        ib4=items_total();flip(4,1);flip(4,0);flip(5,1);flip(5,0);flip(6,1);flip(6,0);
        expect_eq(items_total(),ib4,"SW4 / SW5 / SW6 are not potions");
        // ---- PvP drawing time: starts with the first stroke, 2 s at 60 Hz, auto submit, settings pause it
        @(negedge clk);duel_ready=1;repeat(10)@(negedge clk);
        expect_eq(draw_on,0,"no countdown b4 drawing");expect_eq(draw_t,120,"2 s");
        pulse(P_PAINT);expect_eq(draw_on,1,"first stroke starts the countdown");
        repeat(60*TICK)@(negedge clk);
        if(draw_t>62 || draw_t<58)$fatal(1,"after 1 s about 60 ticks left, got %0d",draw_t);
        flip(7,1);b4=draw_t;repeat(40*TICK)@(negedge clk);expect_eq(draw_t,b4,"settings pause the countdown");
        flip(7,0);
        b4=n_auto;
        while(!time_up)@(negedge clk);@(negedge clk);
        expect_eq(n_auto,b4+1,"time out: one auto submit");expect_eq(draw_t,0,"0 left");
        pulse(P_PAINT);repeat(20*TICK)@(negedge clk);expect_eq(n_auto,b4+1,"no second submit, canvas locked");
        @(negedge clk);duel_ready=0;@(negedge clk);duel_ready=1;repeat(2)@(negedge clk);
        expect_eq(time_up,0,"next turn: unlocked");expect_eq(draw_t,120,"next turn: 2 s again");expect_eq(draw_on,0,"next turn: waits for a stroke");
        pulse(P_PAINT);repeat(30*TICK)@(negedge clk);
        @(negedge clk);rec_busy=1;@(negedge clk);rec_busy=0;
        repeat(150*TICK)@(negedge clk);expect_eq(n_auto,b4+1,"submitted in time (BTNC): no auto submit");
        @(negedge clk);duel_ready=0;repeat(2)@(negedge clk);
        // ---- settings during the duel: game input blocked, Exit Game
        flip(7,1);expect_eq(settings_on,1,"SW7 opens the settings");expect_eq(game_input,0,"no game input");
        expect_eq(set_ingame,1,"in game: Exit offered");expect_eq(set_manual,0,"list first");
        ib4=items_total();flip(15,1);flip(15,0);flip(0,1);flip(0,0);expect_eq(items_total(),ib4,"potion switches ignored while the settings are open");
        pulse(P_NEXT);expect_eq(set_sel,1,"btnU: Exit Game");pulse(P_NEXT);expect_eq(set_sel,0,"btnU: Instructions");
        pulse(P_GO);expect_eq(set_manual,1,"BTNC: the manual");expect_eq(set_page,0,"page 1");
        pulse(P_NEXT);pulse(P_LEFT);expect_eq(set_page,2,"next page x2");
        pulse(P_BACK);expect_eq(set_page,1,"previous page");pulse(P_RIGHT);pulse(P_RIGHT);expect_eq(set_page,5,"wraps back to the last");
        pulse(P_NEXT);expect_eq(set_page,0,"wraps to the first");
        pulse(P_GO);expect_eq(set_manual,0,"BTNC: back to the list");expect_eq(screen,1,"still in the duel");
        flip(7,0);flip(7,1);expect_eq(set_sel,0,"reopened on the first item");
        pulse(P_BACK);b4=n_start;pulse(P_LEFT);
        expect_eq(screen,0,"Exit Game: start menu");expect_eq(n_start,b4+1,"clean canvas");expect_eq(set_ingame,0,"menu: no Exit");
        pulse(P_NEXT);expect_eq(set_sel,0,"menu: only Instructions");
        flip(7,0);
        // ---- Rune Practice: no switch except SW7 does anything
        pulse(P_NEXT);expect_eq(menu_sel,1,"menu: Rune Practice");pulse(P_GO);expect_eq(screen,2,"practice");
        flip(0,1);flip(1,1);flip(3,1);
        expect_eq(items_total(),ib4,"practice: no potions");expect_eq(n_frz+n_boom,0,"practice: no items");
        flip(7,1);expect_eq(set_ingame,1,"practice: Exit offered");pulse(P_NEXT);pulse(P_GO);expect_eq(screen,0,"exit from practice");
        flip(7,0);flip(0,0);flip(1,0);flip(3,0);
        // ---- Dark Arts Defence: level select, SW0 Freeze / SW1 Bomb, retry / back
        @(negedge clk);cursor_y=50;repeat(2)@(negedge clk);expect_eq(menu_sel,2,"mouse down: Defence");
        pulse(P_GO);expect_eq(screen,4,"level select first");expect_eq(n_start,b4+3,"no game yet (exit, practice, exit before)");
        pulse(P_NEXT);pulse(P_NEXT);expect_eq(lvl_sel,2,"Boss Battle");pulse(P_BACK);expect_eq(lvl_sel,1,"Hard");
        pulse(P_LEFT);expect_eq(screen,3,"Defence started");expect_eq(stage,2,"level 2");
        flip(0,1);expect_eq(n_frz,1,"SW0 = Freeze");flip(1,1);expect_eq(n_boom,1,"SW1 = Bomb");
        expect_eq(items_total(),ib4,"defence: SW0 / SW1 must not be potions");
        repeat(20)@(negedge clk);expect_eq(n_frz+n_boom,2,"left ON: nothing more");
        flip(0,0);flip(1,0);flip(0,1);expect_eq(n_frz,2,"OFF->ON: a new request (defence_ctrl allows one use)");flip(0,0);
        pulse(P_GO);expect_eq(n_restart,0,"no restart while playing");
        @(negedge clk);def_over=1;
        pulse(P_GO);expect_eq(n_restart,1,"game over: BTNC = retry");
        flip(7,1);pulse(P_GO);expect_eq(n_restart,1,"settings: no retry");flip(7,0);
        pulse(P_LEFT);expect_eq(screen,4,"game over: left click = level select");expect_eq(lvl_sel,1,"on the level just played");
        @(negedge clk);def_over=0;
        @(negedge clk);rst=1;@(negedge clk);rst=0;repeat(2)@(negedge clk);expect_eq(screen,0,"btnR: start menu");
        $display("PASS tb_ui_ctrl: 8 potion switches (one request per OFF->ON), mode isolation (menu / duel / practice / defence), settings priority + pause, Exit Game, manual paging, level select, retry / back, 2 s drawing limit");
        $finish;
    end
endmodule
