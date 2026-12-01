`timescale 1ns/1ps
// =============================================================================
// defence_ctrl - rules of the Dark Arts Defence mode (one player, Magic-Touch style)
//
// Monsters fall towards the castle. Each one carries a rune badge with the digit of the spell
// it is weak to; drawing that digit casts the spell at every monster that is weak to it:
//   1 Stupefy   troll (HP 2), three-headed dog (HP 3, one head is stunned per hit)
//   2 Incendio  acromantula (HP 2)        8 Bombarda          basilisk (HP 3)
//   9 Expecto Patronum: every dementor at once     3 Vipera Evanesca: the boss's snakes
//   7 Expelliarmus: the dark wizard (HP 12), only while no snake shields him
//   0 Protego: 3 s shield that stops a monster breaking through or a curse (and reflects it)
// A monster that reaches the castle costs lives (basilisk 2, others 1); 5 lives.
// After 10 kills the monsters flee, the sky darkens and a dark wizard arrives (cutscene request
// to def_anim): no more monsters fall, he summons 4 snakes (3 more at half HP), and every 7.5 s
// charges a curse (2 s warning) that costs a life unless Protego is up (then it is reflected at him).
// Defeating him wins level 3.
//
// One-time items (SW0 / SW1 in the top level), queued until the game is ready:
//   Freeze (Glacius): for 300 ticks no monster falls or breaks through, nothing spawns, the boss
//     neither sways nor charges his curse, and the sway clock (mt) stops, so they stand still.
//   Destroy all (Bombarda Maxima): every monster and snake on screen dies at once (Bombarda
//     dissolve), with score and kills as usual; the dark wizard himself is immune. 24-tick flash.
// Both are refilled by a restart.
//
// v12 three levels (stage, chosen on the level select screen; read while the game is held in reset):
//   stage 1 Easy        difficulty 1 (slow, at most 3 monsters, a new one every 4 s); clear after 8 kills
//   stage 2 Hard        difficulty 4 (fall speed +3/16 px per tick, at most 6, a new one every 2.8 s); 12 kills
//   stage 3 Boss Battle difficulty 2; after 10 kills the dark wizard arrives (as before); beating him wins
// A cleared level dissolves the monsters left (phase P_DONE) and ends with over + won (VICTORY); losing
// every life ends with over and not won (GAME OVER). restart (BTNC / middle click) plays the same level
// again; the top level goes back to the level select on a left click.
// pause (v12, SW7 settings): the 60 Hz tick stops, so nothing moves, falls, spawns or charges.
//
// Bit-exact model: training/defence_model.py (Defence). sim/tb_defence_ctrl.sv compares the
// display state after every tick against it.
//
// Timing: one 60 Hz tick is processed by a small sequential machine, one slot per two clocks
// (about 60 of the 1.67 million clocks per tick), so no wide parallel logic is needed: in the
// first clock the slot's operands (type, position, next position) are registered, in the
// second the rules act on registered values, so every path is at most one add or compare
// deep after a register. Boss and wand positions are registered as well. Recognised digits that
// arrive while a tick is being processed wait until it is done. The display outputs are a
// snapshot taken when a tick (or a cast) has been fully processed, so the VGA never samples a
// half-updated state.
// =============================================================================
module defence_ctrl #(parameter TICK_CYCLES = 1666667)(
    input  wire        clk,
    input  wire        rst,
    input  wire        active,          // 1 = Dark Arts Defence screen; 0 = held in its start state
    input  wire        rec_done,        // pulse: a drawing was recognised
    input  wire [3:0]  rec_digit,
    input  wire        restart,         // pulse: play again (only after game over)
    input  wire        item_frz,        // pulse: Freeze requested (v11.1)
    input  wire        item_boom,       // pulse: Destroy all requested
    input  wire [1:0]  stage,           // v12 level 1 Easy, 2 Hard, 3 Boss Battle (read in reset)
    input  wire        pause,           // v12 settings open: tick stopped
    output wire [1:0]  items_left,      // {Freeze, Destroy all} still unused (LED0 / LED1)
    output wire        tick_out,        // 60 Hz tick (def_anim counts it)
    output wire        restart_now,     // resets def_anim together with the game
    output reg         cut_req,         // cutscene request to def_anim ...
    output reg  [1:0]  cut_id,
    input  wire        cut_done,        // ... and its completion (one tick pulse)
    output wire        ready,           // drawing allowed (input lock for the top level)
    output wire        over_now,
    // display snapshot (vga_display; widths as in training/vga_reference.DEF_FIELDS)
    output reg  [319:0] d_slots,
    output reg  [2:0]  d_hearts,
    output reg  [16:0] d_score,         // binary; converted to BCD by score_bcd below
    output reg  [19:0] d_score_bcd,
    output reg  [3:0]  d_kills,
    output reg  [3:0]  d_level,
    output reg         d_boss,
    output reg  [3:0]  d_boss_hp,
    output reg         d_dark,
    output reg         d_shielded,
    output reg  [3:0]  d_shf,
    output reg  [7:0]  d_prot,
    output reg  [4:0]  d_hurt,
    output reg  [1:0]  d_kind,
    output reg  [3:0]  d_sp,
    output reg  [5:0]  d_sp_t,
    output reg  [9:0]  d_px,
    output reg  [9:0]  d_py,
    output reg  [1:0]  d_curse,
    output reg  [8:0]  d_curse_t,
    output reg  [9:0]  d_cx,
    output reg  [9:0]  d_cy,
    output reg  [4:0]  d_msg,
    output reg  [3:0]  d_msg_sp,
    output reg  [2:0]  d_msg_mon,
    output reg  [6:0]  d_msg_v,
    output reg         d_over,
    output reg         d_ready,
    output reg         d_frz,           // monsters frozen (blinks in the last second)
    output reg  [4:0]  d_boom,          // Destroy-all flash, ticks left
    output reg         d_won,           // v12 the level was cleared (with d_over)
    output reg  [3:0]  d_goal           // kills needed (level 1 / 2: to win, level 3: for the boss)
);
    // ---------------- tables ----------------
    localparam [2:0] T_TROLL=3'd0, T_DOG=3'd1, T_SPIDER=3'd2, T_BASILISK=3'd3, T_DEMENTOR=3'd4, T_SNAKE=3'd5, T_BOSS=3'd6;
    localparam [2:0] P_START=3'd0, P_NORMAL=3'd1, P_CLEAR=3'd2, P_INTRO=3'd3, P_FIGHT=3'd4, P_WIN=3'd5, P_DONE=3'd6;
    localparam [1:0] S_ALIVE=2'd0, S_FLASH=2'd1, S_DYING=2'd2;
    localparam [1:0] K_NONE=2'd0, K_PROJ=2'd1, K_FIZZLE=2'd2;
    localparam [1:0] CUT_START=2'd1, CUT_BOSS=2'd2, CUT_WIN=2'd3;
    localparam [4:0] DM_START=5'd0, DM_HIT=5'd1, DM_KILL=5'd2, DM_MISS=5'd3, DM_UNKNOWN=5'd4, DM_PROTEGO=5'd5,
                     DM_BLOCK=5'd6, DM_BREACH=5'd7, DM_DARK=5'd8, DM_BOSS=5'd9, DM_SNAKES=5'd10, DM_SHIELDED=5'd11,
                     DM_CURSE=5'd12, DM_CURSED=5'd13, DM_REFLECT=5'd14, DM_BOSSHIT=5'd15, DM_PHASE2=5'd16,
                     DM_WIN=5'd17, DM_OVER=5'd18, DM_LEVEL=5'd19, DM_FREEZE=5'd20, DM_BOOM=5'd21, DM_CLEARED=5'd22;
    // v12 level table: difficulty (spawn period, monsters at once, fall speed bonus) and kills goal
    function [3:0] f_diff;input [1:0] st; case(st)2'd2:f_diff=4'd4;2'd3:f_diff=4'd2;default:f_diff=4'd1;endcase endfunction
    function [3:0] f_goal;input [1:0] st; case(st)2'd2:f_goal=4'd12;2'd3:f_goal=4'd10;default:f_goal=4'd8;endcase endfunction
    localparam [8:0] FREEZE_T=9'd300;
    localparam [4:0] BOOM_T=5'd24;
    localparam [3:0] FX_STRUCK=4'd10, FX_SMOKE=4'd11;
    localparam [9:0] WAND_X=10'd300, WAND_Y=10'd330, DEF_CX=10'd320, DEF_CY=10'd346;
    localparam [9:0] GROUND=10'd412;
    localparam signed [9:0] BOSS_Y=10'sd64;

    function [5:0] f_w;    input [2:0] t; case(t)3'd0:f_w=47;3'd1:f_w=58;3'd2:f_w=44;3'd3:f_w=36;3'd4:f_w=36;3'd5:f_w=26;default:f_w=46;endcase endfunction
    function [6:0] f_h;    input [2:0] t; case(t)3'd0:f_h=34;3'd1:f_h=32;3'd2:f_h=29;3'd3:f_h=34;3'd4:f_h=33;3'd5:f_h=12;default:f_h=64;endcase endfunction
    function [3:0] f_weak; input [2:0] t; case(t)3'd0,3'd1:f_weak=1;3'd2:f_weak=2;3'd3:f_weak=8;3'd4:f_weak=9;3'd5:f_weak=3;default:f_weak=7;endcase endfunction
    function [3:0] f_maxhp;input [2:0] t; case(t)3'd0:f_maxhp=2;3'd1:f_maxhp=3;3'd2:f_maxhp=2;3'd3:f_maxhp=3;3'd6:f_maxhp=12;default:f_maxhp=1;endcase endfunction
    function [3:0] f_speed;input [2:0] t; case(t)3'd0,3'd1:f_speed=5;3'd2:f_speed=7;3'd3:f_speed=4;3'd4:f_speed=6;3'd5:f_speed=8;default:f_speed=0;endcase endfunction
    function [1:0] f_strike;input [2:0] t; f_strike=(t==3'd3)?2'd2:2'd1; endfunction
    function [6:0] f_points;input [2:0] t; case(t)3'd0,3'd2:f_points=10;3'd1:f_points=15;3'd3:f_points=20;3'd4:f_points=8;3'd5:f_points=5;default:f_points=100;endcase endfunction
    function [2:0] f_spawn_type;input [2:0] r; case(r)3'd0,3'd5:f_spawn_type=0;3'd1:f_spawn_type=1;3'd2,3'd6:f_spawn_type=2;3'd3:f_spawn_type=3;default:f_spawn_type=4;endcase endfunction
    function [2:0] f_spawn_lane;input [2:0] r; case(r)3'd5:f_spawn_lane=1;3'd6:f_spawn_lane=2;3'd7:f_spawn_lane=3;default:f_spawn_lane=r;endcase endfunction
    function [9:0] f_lane;  input [2:0] l; case(l)3'd0:f_lane=24;3'd1:f_lane=120;3'd2:f_lane=216;3'd3:f_lane=312;default:f_lane=408;endcase endfunction
    function [7:0] f_tri256;input [8:0] v; f_tri256=v[8]?~v[7:0]:v[7:0]; endfunction
    function [3:0] f_tri16; input [4:0] v; f_tri16=v[4]?~v[3:0]:v[3:0]; endfunction
    function [8:0] f_spawn_period;input [3:0] lv; case(lv)4'd1:f_spawn_period=240;4'd2:f_spawn_period=216;4'd3:f_spawn_period=192;
        4'd4:f_spawn_period=168;4'd5:f_spawn_period=144;default:f_spawn_period=120;endcase endfunction

    // ---------------- 60 Hz tick ----------------
    reg [31:0] tick_count;reg tick;
    always @(posedge clk)
        if (rst || !active) begin tick_count <= 0; tick <= 1'b0; end
        else if (pause) tick <= 1'b0;                       // settings open: time stands still
        else if (tick_count == TICK_CYCLES - 1) begin tick_count <= 0; tick <= 1'b1; end
        else begin tick_count <= tick_count + 1'b1; tick <= 1'b0; end
    assign tick_out = tick;

    // ---------------- state ----------------
    reg [7:0] act, flip;
    reg [2:0] typ [0:7];
    reg [9:0] xb [0:7];
    reg signed [13:0] yf [0:7];         // 1/16 px
    reg [3:0] hp [0:7];
    reg [1:0] st [0:7];
    reg [4:0] tt [0:7];
    reg [3:0] fx [0:7];
    reg [2:0] hearts;reg [16:0] score;reg [3:0] kills, level, goal;reg [2:0] phase;reg over, won;reg [1:0] stg;
    reg [15:0] tick_n, lfsr;reg [8:0] spawn_t;
    reg [8:0] boss_t;reg signed [9:0] boss_y;reg phase2;reg [3:0] shf_t;
    reg [1:0] curse_st;reg [8:0] curse_t;
    reg signed [16:0] cpx, cpy;reg signed [10:0] cdx, cdy;     // curse orb, 1/32 px
    reg [7:0] prot_t;reg [4:0] hurt_t;
    reg [1:0] kind;reg [3:0] sp;reg [5:0] sp_t;
    reg signed [15:0] ppx, ppy;reg signed [10:0] pdx, pdy;     // projectile, 1/16 px
    reg [4:0] msg;reg [3:0] msg_sp;reg [2:0] msg_mon;reg [6:0] msg_v;
    // items (v11.1)
    reg [8:0] frz_t;reg [4:0] boom_t;reg frz_left, boom_left, frz_pend, boom_pend, frz_l;reg [6:0] boom_n;
    reg [15:0] mt;                      // motion clock: tick_n that stops while the monsters are frozen
    assign items_left = {frz_left & ~frz_pend, boom_left & ~boom_pend};   // LED off as soon as the switch is flipped

    // ---------------- per-slot position (as on screen) ----------------
    function [9:0] slot_x;
        input [2:0] i;input [2:0] t;input [1:0] s;input [9:0] base;input [15:0] tn;input [8:0] bt;
        reg [4:0] v;
        begin
            v = tn[6:2] + {i, 2'b00} + {2'b00, i};
            if (t == T_BOSS) slot_x = 10'd144 + {2'b00, f_tri256(bt + 9'd128)};
            else if ((t == T_SPIDER || t == T_DEMENTOR) && s != S_DYING) slot_x = base + {6'd0, f_tri16(v)} - 10'd8;
            else slot_x = base;
        end
    endfunction
    function signed [9:0] slot_y;
        input [2:0] t;input signed [13:0] y16;input signed [9:0] by;input [15:0] tn;
        slot_y = (t == T_BOSS) ? by + {9'd0, tn[5]} : y16[13:4];
    endfunction

    wire [6:0] snake_live;
    genvar g;
    generate for (g = 0; g < 7; g = g + 1) begin : gs
        assign snake_live[g] = act[g] && typ[g] == T_SNAKE && st[g] != S_DYING;
    end endgenerate
    wire shielded = |snake_live;
    wire boss_alive = act[7] && st[7] != S_DYING;
    assign ready = !over && (phase == P_NORMAL || phase == P_CLEAR || phase == P_FIGHT) && !(kind == K_PROJ && sp_t < 6'd16);
    assign over_now = over;
    // lowest free slot 0..6
    reg [2:0] free_i;reg free_ok;
    integer fi;
    always @* begin
        free_i = 3'd0; free_ok = 1'b0;
        for (fi = 6; fi >= 0; fi = fi - 1) if (!act[fi]) begin free_i = fi[2:0]; free_ok = 1'b1; end
    end
    // boss position and wand
    // registered every clock; the states that use them wait one clock first (ph)
    reg [9:0] boss_x, wand_x;reg signed [9:0] boss_sy, wand_y;
    always @(posedge clk) begin
        boss_x <= slot_x(3'd7, T_BOSS, S_ALIVE, 10'd0, mt, boss_t);
        boss_sy <= boss_y + {9'd0, mt[5]};
        wand_x <= slot_x(3'd7, T_BOSS, S_ALIVE, 10'd0, mt, boss_t) + 10'd88;
        wand_y <= boss_y + {9'd0, mt[5]} + 10'sd36;
    end
    // spawn: alive count, lane occupancy
    reg [2:0] alive_n;
    integer ai;
    always @* begin alive_n = 0; for (ai = 0; ai < 7; ai = ai + 1) alive_n = alive_n + act[ai]; end
    wire [2:0] max_alive = (level >= 4'd4) ? 3'd6 : level[2:0] + 3'd2;
    wire [2:0] sp_lane0 = f_spawn_lane(lfsr[6:4]);
    wire [2:0] sp_lane1 = (sp_lane0 == 3'd4) ? 3'd0 : sp_lane0 + 3'd1;
    reg lane_busy0, lane_busy1;
    integer li;
    always @* begin
        lane_busy0 = 1'b0; lane_busy1 = 1'b0;
        for (li = 0; li < 7; li = li + 1) begin
            if (act[li] && xb[li] == f_lane(sp_lane0) && $signed(yf[li][13:4]) < 10'sd60) lane_busy0 = 1'b1;
            if (act[li] && xb[li] == f_lane(sp_lane1) && $signed(yf[li][13:4]) < 10'sd60) lane_busy1 = 1'b1;
        end
    end

    // ---------------- sequential tick processing ----------------
    localparam [3:0] F_IDLE=4'd0, F_SPELL=4'd1, F_IMPACT=4'd2, F_SLOT=4'd3, F_PHASE=4'd4, F_SNAKE=4'd5, F_CURSE=4'd6,
                     F_SPAWN=4'd7, F_SNAP=4'd8, F_TARGET=4'd9, F_AIM=4'd10, F_BOOM=4'd12;
    reg [3:0] fsm, after_snake;
    reg [2:0] i;                        // slot being processed
    reg done_l, shield_l, restart_pend, cast_pend;reg [3:0] cast_d;
    reg [1:0] sn_k, sn_n;               // snakes: index, count-1
    reg [3:0] tgt;                      // target scan: best slot (8 = none)
    reg signed [10:0] tgt_bottom;
    // a tick (and def_anim's done, which comes with it) is latched, so a tick that arrives while a
    // cast is still being processed is handled right after it instead of being lost
    reg tick_pend, done_pend;
    wire tick_now = tick || tick_pend;
    wire done_now = (tick && cut_done) || done_pend;
    wire restart_fire = (fsm == F_IDLE) && tick_now && restart_pend && over;
    assign restart_now = restart_fire;

    // the slot being processed: operands registered in the first clock of each slot step (ph=0)
    reg ph;
    reg [2:0] ci_t;reg signed [13:0] y_next;reg signed [9:0] ci_y;reg [9:0] ci_x;
    wire [3:0] bonus = (level > 4'd5) ? 4'd4 : level - 4'd1;
    always @(posedge clk) begin
        ci_t <= typ[i];
        y_next <= yf[i] + {9'd0, f_speed(typ[i]) + bonus};
        ci_y <= slot_y(typ[i], yf[i], boss_y, mt);
        ci_x <= slot_x(i, typ[i], st[i], xb[i], mt, boss_t);
    end
    wire signed [10:0] bottom_next = {y_next[13], y_next[13:4]} + {3'd0, f_h(ci_t), 1'b0};
    wire signed [10:0] ci_bottom = {ci_y[9], ci_y} + {3'd0, f_h(ci_t), 1'b0};
    // snakes around the boss
    reg signed [10:0] sn_ofs;
    always @* case ({sn_n == 2'd2, sn_k})
        3'b000: sn_ofs = -11'sd80;  3'b001: sn_ofs = -11'sd20; 3'b010: sn_ofs = 11'sd60; 3'b011: sn_ofs = 11'sd120;
        3'b100: sn_ofs = -11'sd60;  3'b101: sn_ofs = 11'sd40;  default: sn_ofs = 11'sd140;
    endcase
    wire signed [10:0] sn_x0 = $signed({1'b0, boss_x}) + sn_ofs;
    wire [9:0] sn_x = (sn_x0 < 11'sd16) ? 10'd16 : (sn_x0 > 11'sd476) ? 10'd476 : sn_x0[9:0];
    wire signed [9:0] sn_y = boss_sy + 10'sd40 + {4'd0, sn_k, 4'd0};

    integer k;
    task spawn_slot;     // (slot, type, x, y in px, flip)
        input [2:0] s;input [2:0] t;input [9:0] x;input signed [9:0] y;input f;
        begin
            act[s] <= 1'b1; typ[s] <= t; xb[s] <= x; yf[s] <= {y, 4'd0}; hp[s] <= f_maxhp(t);
            st[s] <= S_ALIVE; tt[s] <= 5'd0; fx[s] <= 4'd0; flip[s] <= f;
        end
    endtask
    task set_msg;
        input [4:0] m;input [3:0] s;input [2:0] mo;input [6:0] v;
        begin msg <= m; msg_sp <= s; msg_mon <= mo; msg_v <= v; end
    endtask
    task add_score;
        input [6:0] pts10;
        reg [17:0] sum;
        begin
            sum = {1'b0, score} + {pts10, 3'b000} + {pts10, 1'b0};
            score <= (sum > 18'd99999) ? 17'd99999 : sum[16:0];
        end
    endtask
    task lose;           // lives lost; returns via `over`
        input [1:0] n;
        begin
            hearts <= (hearts > {1'b0, n}) ? hearts - {1'b0, n} : 3'd0;
            hurt_t <= 5'd24;
            if (hearts <= {1'b0, n}) begin over <= 1'b1; set_msg(DM_OVER, 0, 0, 0); end
        end
    endtask
    task boss_hit;       // hurt_boss() of the model
        begin
            if (hp[7] == 4'd1) begin
                hp[7] <= 4'd0; st[7] <= S_DYING; tt[7] <= 5'd0; fx[7] <= 4'd7;
                add_score(7'd100); set_msg(DM_WIN, 0, 0, 0);
                phase <= P_WIN; cut_req <= 1'b1; cut_id <= CUT_WIN; curse_st <= 2'd0; curse_t <= 9'd0;
                for (k = 0; k < 7; k = k + 1)
                    if (act[k] && st[k] != S_DYING) begin st[k] <= S_DYING; tt[k] <= 5'd0; fx[k] <= FX_SMOKE; end
            end else begin
                hp[7] <= hp[7] - 4'd1; st[7] <= S_FLASH; tt[7] <= 5'd0;
                set_msg(DM_BOSSHIT, 4'd7, T_BOSS, {3'd0, hp[7] - 4'd1});
            end
        end
    endtask
    task full_reset;
        begin
            act <= 8'd0; flip <= 8'd0;
            for (k = 0; k < 8; k = k + 1) begin
                typ[k] <= 3'd0; xb[k] <= 10'd0; yf[k] <= 14'sd0; hp[k] <= 4'd0; st[k] <= 2'd0; tt[k] <= 5'd0; fx[k] <= 4'd0;
            end
            stg <= (stage == 2'd0) ? 2'd1 : stage;
            hearts <= 3'd5; score <= 17'd0; kills <= 4'd0; level <= f_diff(stage); goal <= f_goal(stage);
            phase <= P_START; over <= 1'b0; won <= 1'b0;
            tick_n <= 16'd0; lfsr <= 16'hACE1; spawn_t <= 9'd0;
            boss_t <= 9'd0; boss_y <= 10'sd0; phase2 <= 1'b0; shf_t <= 4'd0;
            curse_st <= 2'd0; curse_t <= 9'd0; cpx <= 17'sd0; cpy <= 17'sd0; cdx <= 11'sd0; cdy <= 11'sd0;
            prot_t <= 8'd0; hurt_t <= 5'd0; kind <= K_NONE; sp <= 4'd0; sp_t <= 6'd0;
            ppx <= 16'sd0; ppy <= 16'sd0; pdx <= 11'sd0; pdy <= 11'sd0;
            msg <= DM_START; msg_sp <= 4'd0; msg_mon <= 3'd0; msg_v <= 7'd0;
            cut_req <= 1'b1; cut_id <= CUT_START;
            fsm <= F_SNAP; i <= 3'd0; done_l <= 1'b0; shield_l <= 1'b0; restart_pend <= 1'b0; cast_pend <= 1'b0;
            ph <= 1'b0; tick_pend <= 1'b0; done_pend <= 1'b0; cast_d <= 4'd0; sn_k <= 2'd0; sn_n <= 2'd0; tgt <= 4'd8; tgt_bottom <= 11'sd0; after_snake <= F_CURSE;
            frz_t <= 9'd0; boom_t <= 5'd0; frz_left <= 1'b1; boom_left <= 1'b1; frz_pend <= 1'b0; boom_pend <= 1'b0;
            frz_l <= 1'b0; boom_n <= 7'd0; mt <= 16'd0;
        end
    endtask

    always @(posedge clk) begin
        if (rst || !active) full_reset;
        else begin
            if (rec_done) begin cast_pend <= 1'b1; cast_d <= rec_digit; end
            if (tick && fsm != F_IDLE) begin tick_pend <= 1'b1; done_pend <= cut_done; end
            if (restart) restart_pend <= 1'b1;
            if (item_frz && frz_left) frz_pend <= 1'b1;      // items wait until the game is ready
            if (item_boom && boom_left) boom_pend <= 1'b1;
            case (fsm)
                // ---------------- idle: a tick, or a pending cast ----------------
                F_IDLE:
                    if (tick_now) begin
                        tick_pend <= 1'b0; done_pend <= 1'b0;
                        done_l <= done_now;
                        if (restart_pend && over) full_reset;
                        else if (!over) begin
                            restart_pend <= 1'b0;
                            tick_n <= tick_n + 16'd1;
                            lfsr <= {1'b0, lfsr[15:1]} ^ (lfsr[0] ? 16'hB400 : 16'h0000);
                            if (prot_t != 0) prot_t <= prot_t - 8'd1;
                            if (hurt_t != 0) hurt_t <= hurt_t - 5'd1;
                            if (shf_t != 0) shf_t <= shf_t - 4'd1;
                            frz_l <= (frz_t != 9'd0);              // frozen in this tick
                            if (frz_t != 9'd0) frz_t <= frz_t - 9'd1; else mt <= mt + 16'd1;
                            if (boom_t != 5'd0) boom_t <= boom_t - 5'd1;
                            if (done_now) cut_req <= 1'b0;
                            fsm <= F_SPELL;
                        end else restart_pend <= 1'b0;
                    end else if (cast_pend) begin
                        cast_pend <= 1'b0;
                        if (ready) begin
                            if (cast_d == 4'd0) begin prot_t <= 8'd180; set_msg(DM_PROTEGO, 0, 0, 0); fsm <= F_SNAP; end
                            else if (cast_d == 4'd4 || cast_d == 4'd5 || cast_d == 4'd6 || cast_d > 4'd9) begin
                                kind <= K_FIZZLE; sp <= cast_d; sp_t <= 6'd0; set_msg(DM_UNKNOWN, cast_d, 0, 0); fsm <= F_SNAP;
                            end else begin i <= 3'd0; tgt <= 4'd8; tgt_bottom <= -11'sd1; fsm <= F_TARGET; end
                        end
                    end else if (ready && frz_pend) begin            // Freeze
                        frz_pend <= 1'b0; frz_left <= 1'b0; frz_t <= FREEZE_T; set_msg(DM_FREEZE, 0, 0, 0); fsm <= F_SNAP;
                    end else if (ready && boom_pend) begin           // Destroy all: one slot per two clocks
                        boom_pend <= 1'b0; boom_left <= 1'b0; boom_t <= BOOM_T; boom_n <= 7'd0; i <= 3'd0; fsm <= F_BOOM;
                    end
                F_BOOM: if (!ph) ph <= 1'b1; else begin            // ph=0: the slot's type registered
                    ph <= 1'b0;
                    if (act[i] && st[i] != S_DYING) begin
                        hp[i] <= 4'd0; st[i] <= S_DYING; tt[i] <= 5'd0; fx[i] <= 4'd8;
                        add_score(f_points(ci_t));
                        if (ci_t < T_SNAKE && phase == P_NORMAL && kills < goal) kills <= kills + 4'd1;
                    end
                    if (i == 3'd6) begin                         // the boss (slot 7) is immune
                        set_msg(DM_BOOM, 4'd8, 3'd0, boom_n + {6'd0, act[i] && st[i] != S_DYING});
                        fsm <= F_SNAP;
                    end else begin
                        boom_n <= boom_n + {6'd0, act[i] && st[i] != S_DYING};
                        i <= i + 3'd1;
                    end
                end
                // ---------------- cast: find the matching monster closest to the castle ----------------
                F_TARGET: if (!ph) ph <= 1'b1; else begin
                    ph <= 1'b0;
                    if (act[i] && st[i] != S_DYING && f_weak(ci_t) == cast_d && ci_bottom > tgt_bottom) begin
                        tgt <= {1'b0, i}; tgt_bottom <= ci_bottom;
                    end
                    if (i == 3'd7) fsm <= F_AIM; else i <= i + 3'd1;
                end
                F_AIM: begin
                    i <= tgt[2:0];
                    if (tgt[3]) begin kind <= K_FIZZLE; sp <= cast_d; sp_t <= 6'd0; set_msg(DM_MISS, cast_d, 0, 0); fsm <= F_SNAP; end
                    else fsm <= F_AIM + 4'd1;    // F_AIM2 below: i now holds the target
                end
                4'd11: if (!ph) ph <= 1'b1; else begin   // F_AIM2 (ph=0: target's position registered)
                    ph <= 1'b0;
                    kind <= K_PROJ; sp <= cast_d; sp_t <= 6'd0;
                    ppx <= {2'b00, WAND_X, 4'd0}; ppy <= {2'b00, WAND_Y, 4'd0};
                    pdx <= $signed({1'b0, ci_x}) + $signed({5'd0, f_w(ci_t)}) - $signed({1'b0, WAND_X});
                    pdy <= $signed({ci_y[9], ci_y}) + $signed({4'd0, f_h(ci_t)}) - $signed({1'b0, WAND_Y});
                    fsm <= F_SNAP;
                end
                // ---------------- step_spell ----------------
                F_SPELL: begin
                    fsm <= F_SLOT; i <= 3'd0;
                    if (kind == K_PROJ) begin
                        if (sp_t < 6'd16) begin ppx <= ppx + pdx; ppy <= ppy + pdy; end
                        sp_t <= sp_t + 6'd1;
                        if (sp_t == 6'd15) begin fsm <= F_IMPACT; shield_l <= shielded; end
                        if (sp_t == 6'd41) begin kind <= K_NONE; sp_t <= 6'd0; end
                    end else if (kind == K_FIZZLE) begin
                        sp_t <= sp_t + 6'd1;
                        if (sp_t == 6'd23) begin kind <= K_NONE; sp_t <= 6'd0; end
                    end
                end
                F_IMPACT: if (!ph) ph <= 1'b1; else begin
                    ph <= 1'b0;
                    if (act[i] && st[i] != S_DYING && f_weak(ci_t) == sp) begin
                        if (ci_t == T_BOSS) begin
                            if (shield_l) begin shf_t <= 4'd12; set_msg(DM_SHIELDED, 0, 0, 0); end
                            else boss_hit;
                        end else if (sp == 4'd9 || hp[i] == 4'd1) begin
                            hp[i] <= 4'd0; st[i] <= S_DYING; tt[i] <= 5'd0; fx[i] <= sp;
                            add_score(f_points(ci_t));
                            if (ci_t < T_SNAKE && phase == P_NORMAL && kills < goal) kills <= kills + 4'd1;
                            set_msg(DM_KILL, sp, ci_t, f_points(ci_t));
                        end else begin
                            hp[i] <= hp[i] - 4'd1; st[i] <= S_FLASH; tt[i] <= 5'd0; yf[i] <= yf[i] - 14'sd192;
                            set_msg(DM_HIT, sp, ci_t, {3'd0, hp[i] - 4'd1});
                        end
                    end
                    if (i == 3'd7) begin fsm <= F_SLOT; i <= 3'd0; end else i <= i + 3'd1;
                end
                // ---------------- step_slots ----------------
                F_SLOT: if (!ph) ph <= 1'b1; else begin
                    ph <= 1'b0;
                    if (i == 3'd7) fsm <= F_PHASE; else i <= i + 3'd1;
                    if (act[i]) begin
                        if (st[i] == S_DYING) begin
                            if (ci_t != T_BOSS || tick_n[1:0] == 2'd0) begin
                                if (tt[i] == 5'd31) act[i] <= 1'b0; else tt[i] <= tt[i] + 5'd1;
                            end
                        end else begin
                            if (st[i] == S_FLASH) begin
                                if (tt[i] == 5'd15) begin st[i] <= S_ALIVE; tt[i] <= 5'd0; end else tt[i] <= tt[i] + 5'd1;
                            end
                            if (ci_t != T_BOSS && !frz_l) begin    // frozen: no fall, no breach
                                yf[i] <= y_next;
                                if (bottom_next >= $signed({1'b0, GROUND})) begin
                                    st[i] <= S_DYING; tt[i] <= 5'd0;
                                    if (prot_t != 0) begin fx[i] <= 4'd0; set_msg(DM_BLOCK, 0, ci_t, 0); end
                                    else begin
                                        fx[i] <= FX_STRUCK; set_msg(DM_BREACH, 0, ci_t, {5'd0, f_strike(ci_t)});
                                        lose(f_strike(ci_t));
                                        if (hearts <= {1'b0, f_strike(ci_t)}) fsm <= F_SNAP;   // game over: stop here
                                    end
                                end
                            end
                        end
                    end
                end
                // ---------------- step_phase ----------------
                F_PHASE: begin
                    fsm <= F_SPAWN;
                    case (phase)
                        P_START: if (done_l) begin phase <= P_NORMAL; spawn_t <= 9'd0; end
                        P_NORMAL: if (kills >= goal) begin
                            // level 1 / 2 cleared (P_DONE), level 3: the dark wizard comes (P_CLEAR)
                            phase <= (stg == 2'd3) ? P_CLEAR : P_DONE;
                            set_msg((stg == 2'd3) ? DM_DARK : DM_CLEARED, 0, 0, (stg == 2'd3) ? 7'd0 : {3'd0, goal});
                            for (k = 0; k < 8; k = k + 1)
                                if (act[k] && st[k] != S_DYING) begin st[k] <= S_DYING; tt[k] <= 5'd0; fx[k] <= FX_SMOKE; end
                        end
                        P_DONE: if (act == 8'd0) begin over <= 1'b1; won <= 1'b1; end   // VICTORY
                        P_CLEAR: if (act == 8'd0) begin
                            spawn_slot(3'd7, T_BOSS, 10'd0, 10'sd0, 1'b0);
                            boss_t <= 9'd0; boss_y <= -10'sd128; phase2 <= 1'b0;
                            phase <= P_INTRO; cut_req <= 1'b1; cut_id <= CUT_BOSS; set_msg(DM_BOSS, 0, 0, 0);
                        end
                        P_INTRO: begin
                            if (boss_y < BOSS_Y) boss_y <= boss_y + 10'sd1;
                            if (done_l) begin
                                phase <= P_FIGHT; curse_st <= 2'd0; curse_t <= 9'd0; set_msg(DM_SNAKES, 0, 0, 0);
                                sn_k <= 2'd0; sn_n <= 2'd3; after_snake <= F_SPAWN; fsm <= F_SNAKE;
                            end
                        end
                        P_FIGHT: begin
                            if (!frz_l) boss_t <= boss_t + 9'd1;
                            fsm <= F_CURSE;
                            if (hp[7] <= 4'd6 && !phase2) begin
                                phase2 <= 1'b1; set_msg(DM_PHASE2, 0, 0, 0);
                                sn_k <= 2'd0; sn_n <= 2'd2; after_snake <= F_CURSE; fsm <= F_SNAKE;
                            end
                        end
                        P_WIN: if (done_l) begin             // v12: beating the dark wizard wins level 3
                            act[7] <= 1'b0; over <= 1'b1; won <= 1'b1;
                        end
                        default: ;
                    endcase
                end
                F_SNAKE: if (!ph) ph <= 1'b1; else begin    // one snake per two clocks (boss position registered)
                    ph <= 1'b0;
                    if (free_ok) spawn_slot(free_i, T_SNAKE, sn_x, sn_y, sn_ofs < 0);
                    if (!free_ok || sn_k == sn_n) fsm <= after_snake; else sn_k <= sn_k + 2'd1;
                end
                // ---------------- step_curse ----------------
                F_CURSE: if (frz_l) fsm <= F_SPAWN;            // frozen: the curse charge pauses
                else if (!ph) ph <= 1'b1; else begin    // ph=0: wand position registered
                    ph <= 1'b0;
                    fsm <= F_SPAWN;
                    case (curse_st)
                        2'd0: if (curse_t == 9'd299) begin curse_st <= 2'd1; curse_t <= 9'd0; set_msg(DM_CURSE, 0, 0, 0); end
                              else curse_t <= curse_t + 9'd1;
                        2'd1: if (curse_t == 9'd119) begin
                                  curse_st <= 2'd2; curse_t <= 9'd0;
                                  cpx <= {2'b00, wand_x, 5'd0}; cpy <= {wand_y[9], wand_y[9], wand_y, 5'd0};
                                  cdx <= $signed({1'b0, DEF_CX}) - $signed({1'b0, wand_x});
                                  cdy <= $signed({1'b0, DEF_CY}) - $signed({wand_y[9], wand_y});
                              end else curse_t <= curse_t + 9'd1;
                        default: begin
                            cpx <= cpx + cdx; cpy <= cpy + cdy;
                            if (curse_t == 9'd31) begin
                                curse_st <= 2'd0; curse_t <= 9'd0;
                                if (prot_t != 0) begin
                                    set_msg(DM_REFLECT, 0, 0, 0);
                                    if (!shielded) boss_hit;
                                end else begin
                                    set_msg(DM_CURSED, 0, 0, 0);
                                    lose(2'd1);
                                end
                            end else curse_t <= curse_t + 9'd1;
                        end
                    endcase
                end
                // ---------------- step_spawn ----------------
                F_SPAWN: begin
                    fsm <= F_SNAP;
                    if (phase == P_NORMAL && !over && !frz_l) begin
                        if (spawn_t != 0) spawn_t <= spawn_t - 9'd1;
                        else if (alive_n < max_alive && !(lane_busy0 && lane_busy1)) begin
                            spawn_slot(free_i, f_spawn_type(lfsr[2:0]), f_lane(lane_busy0 ? sp_lane1 : sp_lane0),
                                       -$signed({2'b00, f_h(f_spawn_type(lfsr[2:0])), 1'b0}), lfsr[7]);
                            spawn_t <= f_spawn_period(level);
                        end
                    end
                end
                // ---------------- snapshot of the display state ----------------
                default: fsm <= F_IDLE;    // F_SNAP: outputs are registered from the state below
            endcase
        end
    end

    // display snapshot: copied in F_SNAP (after a tick or a cast was fully processed)
    integer si;
    always @(posedge clk) begin
        if (fsm == F_SNAP) begin
            for (si = 0; si < 8; si = si + 1) begin
                d_slots[40*si +: 40] <= act[si] ?
                    {flip[si], fx[si], tt[si], st[si], hp[si],
                     slot_y(typ[si], yf[si], boss_y, mt),
                     slot_x(si[2:0], typ[si], st[si], xb[si], mt, boss_t), typ[si], 1'b1} :
                    {flip[si], fx[si], tt[si], st[si], hp[si], 20'd0, typ[si], 1'b0};
            end
            d_hearts <= hearts; d_score <= score; d_kills <= kills; d_level <= {2'd0, stg};
            d_boss <= (phase == P_INTRO || phase == P_FIGHT || phase == P_WIN);
            d_boss_hp <= (phase == P_INTRO || phase == P_FIGHT || phase == P_WIN) ? hp[7] : 4'd0;
            d_dark <= (phase == P_CLEAR || phase == P_INTRO || phase == P_FIGHT || phase == P_WIN);
            d_shielded <= shielded && boss_alive;
            d_shf <= shf_t; d_prot <= prot_t; d_hurt <= hurt_t;
            d_kind <= kind; d_sp <= sp; d_sp_t <= sp_t; d_px <= ppx[13:4]; d_py <= ppy[13:4];
            d_curse <= curse_st; d_curse_t <= curse_t;
            d_cx <= (curse_st == 2'd1) ? wand_x : (curse_st == 2'd2) ? cpx[14:5] : 10'd0;
            d_cy <= (curse_st == 2'd1) ? wand_y : (curse_st == 2'd2) ? cpy[14:5] : 10'd0;
            d_msg <= msg; d_msg_sp <= msg_sp; d_msg_mon <= msg_mon; d_msg_v <= msg_v;
            d_over <= over; d_ready <= ready;
            d_frz <= (frz_t != 9'd0) && !(frz_t < 9'd60 && frz_t[3]);
            d_boom <= boom_t;
            d_won <= won; d_goal <= goal;
        end
    end

    // ---------------- score in BCD for the display (double dabble, 17 clocks after a change) ----------------
    reg [16:0] bcd_src, bcd_sh;reg [19:0] bcd_acc;reg [4:0] bcd_n;reg bcd_busy;
    integer bk;
    reg [19:0] bcd_adj;
    always @* begin
        bcd_adj = bcd_acc;
        for (bk = 0; bk < 5; bk = bk + 1) if (bcd_adj[4*bk +: 4] >= 4'd5) bcd_adj[4*bk +: 4] = bcd_adj[4*bk +: 4] + 4'd3;
    end
    always @(posedge clk) begin
        if (rst) begin bcd_src <= 17'd0; bcd_busy <= 1'b0; d_score_bcd <= 20'd0; bcd_n <= 5'd0; bcd_acc <= 20'd0; bcd_sh <= 17'd0; end
        else if (!bcd_busy) begin
            if (d_score != bcd_src) begin bcd_src <= d_score; bcd_sh <= d_score; bcd_acc <= 20'd0; bcd_n <= 5'd0; bcd_busy <= 1'b1; end
        end else begin
            {bcd_acc, bcd_sh} <= {bcd_adj, bcd_sh} << 1;
            if (bcd_n == 5'd16) begin bcd_busy <= 1'b0; d_score_bcd <= {bcd_adj[18:0], bcd_sh[16]}; end
            bcd_n <= bcd_n + 5'd1;
        end
    end
endmodule

// =============================================================================
// def_anim - cutscene sequencer of the display subsystem (request / completion handshake)
// The game controller raises req with an id (1 start banner, 2 boss entrance, 3 victory) and
// keeps it up; def_anim starts the cutscene on the next tick, counts its ticks (cut, cut_t go
// to vga_display, which draws banner, lightning, darkening and the victory burst from them)
// and pulses done in its last tick, when the controller drops req. The lengths live here,
// in the display subsystem, not in the game rules. Model: defence_model.AnimSeq.
// =============================================================================
module def_anim(
    input  wire       clk,
    input  wire       rst,
    input  wire       tick,
    input  wire       req,
    input  wire [1:0] req_id,
    output reg  [1:0] cut,
    output reg  [7:0] cut_t,
    output wire       done
);
    function [7:0] last_t;input [1:0] c; case(c)2'd1:last_t=8'd119;2'd2:last_t=8'd179;default:last_t=8'd149;endcase endfunction
    assign done = tick && (cut != 2'd0) && (cut_t == last_t(cut));
    always @(posedge clk) begin
        if (rst) begin cut <= 2'd0; cut_t <= 8'd0; end
        else if (tick) begin
            if (cut == 2'd0) begin
                if (req && req_id != 2'd0) begin cut <= req_id; cut_t <= 8'd0; end
            end else if (done) begin cut <= 2'd0; cut_t <= 8'd0; end
            else cut_t <= cut_t + 8'd1;
        end
    end
endmodule
