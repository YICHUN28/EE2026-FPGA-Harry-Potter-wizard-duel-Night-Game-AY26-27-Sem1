`timescale 1ns/1ps
// =============================================================================
// game_ctrl - Duel Night demo game controller (replaces duel_demo.v)
//
// A stand-in for the real game controller (Member 3) and combat module (Member 1),
// so the battle screen can be played on the board now. The drawn digit is the spell:
//
//   digit  spell     MP  cooldown  effect
//     1    Spark      1     0      8 damage
//     2    Fireball   3     1      18 damage
//     3    Frost      3     1      15 damage
//     4    Thunder    5     2      26 damage
//     5    Heal       4     2      +25 HP (max 100)
//     6    Hex        2     1      12 damage
//     7    Beam       4     1      20 damage
//     8    Meteor     7     3      40 damage
//     9    Mana       0     2      +4 MP (mana gathering, max 10)
//     0    Shield     2     1      blocks up to 20 damage of the next attack;
//                                  expires at the start of the owner's next turn
//
// Elements and traits (v11.1). Every attack has an element; the caster's elemental mark is the
// element of its last successful attack (Mana clears it, Heal / Shield keep it):
//   Fire 2 Fireball, 8 Meteor   Frost 3 Frost   Storm 1 Spark, 4 Thunder   Dark 6 Hex   Light 7 Beam
//   Fire > Frost > Storm > Fire: x1.5 (super effective) / x0.5 (resisted) against the target's mark;
//   Light <-> Dark: x1.5 both ways.
// v12 spell similarity grades. rec_sim (0..100 %, from the CNN logit margin, basys3_cnn_top.v) gives
// the grade of the cast (parameters below):
//   PERFECT   sim >= GRADE_P (95)  every amount of the spell x MUL_P/4 = 150 %
//   EXCELLENT sim >= GRADE_E (80)                           x MUL_E/4 = 100 %
//   GOOD      sim >= GRADE_G (60)                           x MUL_G/4 =  50 %
//   FAIL      sim <  GRADE_G, or an empty canvas: no spell, no MP, no cooldown, the turn passes.
// "Every amount" = damage, Burn per turn, Heal HP, Mana MP, Shield block (never the MP cost).
// Damage = base -> x grade -> x1.5 / x0.5 (element) -> /2 if the caster is cursed -> at most MAX_HIT
// (integer steps, in this order). MAX_HIT (50) keeps one PERFECT super-effective Meteor from ending a duel.
// Traits:  1 Spark    Static: the target's spells cost +1 MP in its next turn
//          2 Fireball Burn: 5 damage (x grade) at the start of the target's next 2 turns
//          3 Frost    Chill: the target regains only +1 MP at its next turn start
//          4 Thunder  Pierce: a shield blocks only half
//          5 Heal     Cleanse: also removes the caster's Burn and Curse
//          6 Hex      Curse: the target's attacks do half damage in its next turn
//          7 Beam     Pure: ignores shields (the shield stays)
//          8 Meteor   Recoil: the caster regains no MP at its next turn start
//          9 Mana     Focus: +4 MP (x grade), clears the caster's mark
//          0 Shield   Ward: blocks 20 (x grade) of the next hit
// Static and Curse end with the affected player's turn; Chill and Recoil are used up at its next
// turn start (Recoil wins over Chill). Burn can knock a player out at its turn start.
// Potions (v12): each player has two healing potions (+POT_HP = 30 HP) and two mana potions
// (+POT_MP = 5 MP) per duel, one switch each (top level: P1 SW15/SW14 HP, SW13/SW12 MP; P2 SW0/SW1 HP,
// SW2/SW3 MP). A switch's OFF -> ON edge uses the potion at once (item_used, its LED goes out); it is
// drunk the next time its owner waits for a rune (item_pend). At full HP / MP it gives nothing.
// pause (v12, SW7 settings): the 60 Hz tick stops, so no animation, HP drain or burn moves.
//
// Flow: turn start (+3 MP) -> wait for a recognised drawing -> cast request to
// mp_cooldown -> animation (input locked; the effect is applied at the impact tick)
// -> HP bars drain -> next player. A rejected cast (not enough MP / cooling down)
// plays a short fizzle and the same player draws again. An empty canvas passes the
// turn. HP 0 -> knock-out animation -> game over. After round 20 the higher HP wins.
// The duel runs while `active` is high (start menu choice Wizard Duel). While it is low
// the duel is held in its start state (full HP, start MP, no cooldowns), only the 60 Hz
// tick and idle_t (breathing, boats and water on the screens) keep running. btnR (the
// application reset) goes back to the start menu.
//
// All animation timing is in ticks of TICK_CYCLES clocks (60 per second on the
// board). The visual side of every animation lives in vga_display.v; both use the
// same IMPACT/LENGTH tables. Python model: Game in training/vga_reference.py.
// =============================================================================
module game_ctrl #(parameter TICK_CYCLES = 1666667)(
    input  wire        clk,
    input  wire        rst,
    input  wire        active,        // 1 = duel screen; 0 = hold the duel in its start state
    input  wire        rec_done,      // pulse: a drawing was recognised (draw mode only)
    input  wire [3:0]  rec_digit,
    input  wire        rec_blank,     // pulse: an empty canvas was submitted
    input  wire [6:0]  rec_sim,       // rune similarity 0..100 %, valid with rec_done
    input  wire        pause,         // settings open: animation tick stopped
    // potion switches (rising edge, one clock): {P2 MP2, P2 MP1, P2 HP2, P2 HP1, P1 MP2, P1 MP1, P1 HP2, P1 HP1}
    input  wire [7:0]  item_req,
    output wire        ready,         // waiting for the current player's drawing
    output reg         clear_canvas,  // pulse: give the player a clean canvas
    // state for vga_display / oled_ui
    output reg         player,
    output reg         over,
    output reg  [1:0]  winner,        // 1 P1, 2 P2, 3 draw
    output reg  [6:0]  hp0,           // displayed HP (drains towards the real value)
    output reg  [6:0]  hp1,
    output wire [3:0]  mp0,
    output wire [3:0]  mp1,
    output wire [29:0] cd0,
    output wire [29:0] cd1,
    output wire [9:0]  avail0,
    output wire [9:0]  avail1,
    output wire [39:0] cost,
    output reg         shield0,
    output reg         shield1,
    output reg  [4:0]  round,
    output reg  [1:0]  anim_kind,     // 0 none, 1 spell, 2 fizzle, 3 knock-out
    output reg  [3:0]  anim_spell,
    output reg         anim_caster,   // knock-out: the defeated player
    output reg  [6:0]  anim_t,
    output reg         anim_absorb,   // the attack hit a shield
    output reg  [7:0]  idle_t,
    output reg  [3:0]  msg_kind,
    output reg         msg_a,
    output reg  [3:0]  msg_spell,
    output reg  [6:0]  msg_v,
    output reg  [6:0]  msg_w,
    output reg  [1:0]  msg_e,         // last hit: 0 normal, 1 super effective, 2 resisted
    output reg  [1:0]  msg_grade,     // grade of the cast: 3 PERFECT, 2 EXCELLENT, 1 GOOD, 0 FAIL
    output reg  [6:0]  msg_sim,       // similarity of the cast
    output reg         msg_t,         // the spell's trait took effect (shown in the message)
    output reg  [2:0]  mark0,         // elemental mark of each player (E_*)
    output reg  [2:0]  mark1,
    output wire [5:0]  stat0,         // {curse, static, recoil, chill, burn turns[1:0]}
    output wire [5:0]  stat1,
    output wire [3:0]  pot0,          // potions left {healing 0..2, mana 0..2}
    output wire [3:0]  pot1,
    output wire [7:0]  items_left,    // unused potion switches (LEDs), bit order as item_req
    output wire        protocol_error
);
    localparam [1:0] A_NONE=2'd0, A_SPELL=2'd1, A_FIZZLE=2'd2, A_KO=2'd3;
    localparam [3:0] M_BEGIN=4'd0, M_CAST=4'd1, M_HIT=4'd2, M_HIT_SH=4'd3, M_HEAL=4'd4, M_MANA=4'd5,
                     M_SHIELD=4'd6, M_NO_MP=4'd7, M_COOL=4'd8, M_FAIL=4'd9, M_KO=4'd10, M_TIME=4'd11,
                     M_DRAW=4'd12, M_BURN=4'd13, M_POT_HP=4'd14, M_POT_MP=4'd15;
    // v12 tunable values (also listed in the game manual, training/text_rom.py)
    localparam [6:0] POT_HP=7'd30;            // healing potion
    localparam [3:0] POT_MP=4'd5;             // mana potion
    localparam [6:0] GRADE_P=7'd95, GRADE_E=7'd80, GRADE_G=7'd60;   // similarity thresholds (%)
    localparam [2:0] MUL_P=3'd6, MUL_E=3'd4, MUL_G=3'd2;           // grade multipliers in quarters
    localparam [6:0] MAX_HIT=7'd50;           // most damage one hit can do
    localparam [1:0] G_FAIL=2'd0, G_GOOD=2'd1, G_EXC=2'd2, G_PERF=2'd3;
    localparam [2:0] E_NONE=3'd0, E_FIRE=3'd1, E_FROST=3'd2, E_STORM=3'd3, E_DARK=3'd4, E_LIGHT=3'd5;
    localparam [6:0] BURN_DMG=7'd5;
    localparam [6:0] SHIELD_AMT=7'd20;
    localparam [6:0] HP_MAX=7'd100, HEAL_HP=7'd25, SHIELD_BLOCK=7'd20;
    localparam [3:0] MP_MAX=4'd10, MANA_MP=4'd4;
    localparam [4:0] ROUNDS=5'd20;
    localparam [6:0] FIZZLE_LEN=7'd40, FAIL_LEN=7'd90, KO_LEN=7'd48;
    localparam [2:0] R_NO_MP=3'd2;
    //                          spell:  9     8     7     6     5     4     3     2     1     0
    localparam [39:0] SPELL_COST = {4'd0, 4'd7, 4'd4, 4'd2, 4'd4, 4'd5, 4'd3, 4'd3, 4'd1, 4'd2};
    localparam [29:0] SPELL_CD   = {3'd2, 3'd3, 3'd1, 3'd1, 3'd2, 3'd2, 3'd1, 3'd1, 3'd0, 3'd1};
    // Mana's +4 MP is scaled by the grade here and added through mp_cooldown's bonus port
    localparam [39:0] SPELL_GAIN = 40'd0;
    assign cost = SPELL_COST;
    function [1:0] grade_of;     // similarity -> grade
        input [6:0] sim;
        grade_of = (sim >= GRADE_P) ? G_PERF : (sim >= GRADE_E) ? G_EXC : (sim >= GRADE_G) ? G_GOOD : G_FAIL;
    endfunction
    function [6:0] scaled;       // amount x grade multiplier / 4 (shift-and-add, no DSP)
        input [6:0] a;input [1:0] g;
        reg [9:0] m;
        begin
            m = {3'd0, a} * ((g == G_PERF) ? MUL_P : (g == G_EXC) ? MUL_E : (g == G_GOOD) ? MUL_G : 3'd0);
            scaled = m[8:2];
        end
    endfunction

    function [6:0] damage;
        input [3:0] s;
        case (s)
            4'd1: damage = 7'd8;  4'd2: damage = 7'd18; 4'd3: damage = 7'd15; 4'd4: damage = 7'd26;
            4'd6: damage = 7'd12; 4'd7: damage = 7'd20; 4'd8: damage = 7'd40; default: damage = 7'd0;
        endcase
    endfunction
    function [2:0] element;
        input [3:0] s;
        case (s)
            4'd2, 4'd8: element = E_FIRE;  4'd3: element = E_FROST;  4'd1, 4'd4: element = E_STORM;
            4'd6: element = E_DARK;        4'd7: element = E_LIGHT;  default: element = E_NONE;
        endcase
    endfunction
    function super_eff;     // attack element a against the target's mark m
        input [2:0] a, m;
        super_eff = (a == E_FIRE && m == E_FROST) || (a == E_FROST && m == E_STORM) || (a == E_STORM && m == E_FIRE) ||
                    (a == E_LIGHT && m == E_DARK) || (a == E_DARK && m == E_LIGHT);
    endfunction
    function resisted;
        input [2:0] a, m;
        resisted = (a == E_FROST && m == E_FIRE) || (a == E_STORM && m == E_FROST) || (a == E_FIRE && m == E_STORM);
    endfunction
    function [6:0] impact_t;
        input [3:0] s;
        case (s)
            4'd0: impact_t = 7'd28; 4'd4: impact_t = 7'd24; 4'd5: impact_t = 7'd40; 4'd7: impact_t = 7'd28;
            4'd8: impact_t = 7'd48; default: impact_t = 7'd44;
        endcase
    endfunction
    function [6:0] length_t;
        input [3:0] s;
        case (s)
            4'd0: length_t = 7'd48; 4'd2: length_t = 7'd80; 4'd3: length_t = 7'd88; 4'd6: length_t = 7'd80;
            4'd8: length_t = 7'd96; default: length_t = 7'd72;
        endcase
    endfunction

    // ---------------- 60 Hz animation tick ----------------
    reg [31:0] tick_count;
    reg tick;
    always @(posedge clk) begin
        if (rst) begin tick_count <= 0; tick <= 1'b0; end
        else if (pause) tick <= 1'b0;                       // settings open: time stands still
        else if (tick_count == TICK_CYCLES - 1) begin tick_count <= 0; tick <= 1'b1; end
        else begin tick_count <= tick_count + 1'b1; tick <= 1'b0; end
    end

    // ---------------- MP and cooldowns ----------------
    reg turn_start, cast_req, resolve;
    // statuses (trait effects) and casting quality
    reg [1:0] burn_t0, burn_t1;      // Burn turns left
    reg [6:0] burn_d0, burn_d1;      // Burn damage per turn
    reg chill0, chill1, recoil0, recoil1, static0, static1, curse0, curse1;
    reg [6:0] shamt0, shamt1;        // shield strength (20 x grade)
    reg [1:0] cast_grade; reg [6:0] cast_sim;
    reg [7:0] item_used;             // one latch per potion switch (cleared only by a new duel)
    reg [7:0] item_pend;             // used, not drunk yet (waits for its owner's turn)
    reg bonus_req, mana_pend; reg [3:0] bonus_mp;
    assign items_left = ~item_used;
    assign pot0 = {{1'b0, ~item_used[0]} + {1'b0, ~item_used[1]}, {1'b0, ~item_used[2]} + {1'b0, ~item_used[3]}};
    assign pot1 = {{1'b0, ~item_used[4]} + {1'b0, ~item_used[5]}, {1'b0, ~item_used[6]} + {1'b0, ~item_used[7]}};
    assign stat0 = {curse0, static0, recoil0, chill0, burn_t0};
    assign stat1 = {curse1, static1, recoil1, chill1, burn_t1};
    wire [3:0] regen0 = recoil0 ? 4'd0 : chill0 ? 4'd1 : 4'd3;
    wire [3:0] regen1 = recoil1 ? 4'd0 : chill1 ? 4'd1 : 4'd3;
    wire cast_ack, cast_ok;
    wire [2:0] cast_reason;
    mp_cooldown #(
        .MAX_MP(MP_MAX), .START_MP(4'd4), .REGEN_MP(4'd3),
        .SPELL_COST(SPELL_COST), .SPELL_CD(SPELL_CD), .SPELL_GAIN(SPELL_GAIN)
    ) mana (
        .clk(clk), .rst(rst || !active), .game_reset(1'b0), .player(player),
        .turn_start(turn_start), .cast_req(cast_req), .cast_spell(anim_spell),
        .resolve(resolve), .resolve_success(1'b1), .resolve_weak(1'b0),
        .bonus_req(bonus_req), .bonus_mp(bonus_mp),
        .regen0(regen0), .regen1(regen1), .extra_cost0({3'd0, static0}), .extra_cost1({3'd0, static1}),
        .cast_ack(cast_ack), .cast_ok(cast_ok), .cast_reason(cast_reason),
        .mp0(mp0), .mp1(mp1), .cd0(cd0), .cd1(cd1), .avail0(avail0), .avail1(avail1),
        .any_avail(), .cast_pending(), .turn_used(),
        .info_spell(4'd0), .info_cost(), .info_cooldown(), .info_gain(),
        .protocol_error(protocol_error));

    // ---------------- combat values ----------------
    reg [6:0] hp_real0, hp_real1;
    wire victim = ~anim_caster;
    wire [6:0] hp_victim = victim ? hp_real1 : hp_real0;
    wire [6:0] hp_caster = anim_caster ? hp_real1 : hp_real0;
    wire shield_victim = victim ? shield1 : shield0;
    wire [2:0] e_att = element(anim_spell);
    wire [2:0] mark_victim = victim ? mark1 : mark0;
    wire eff_super = super_eff(e_att, mark_victim), eff_res = resisted(e_att, mark_victim);
    wire [6:0] dmg0 = damage(anim_spell);
    wire [6:0] dmg1 = scaled(dmg0, cast_grade);                                       // grade
    wire [7:0] dmg2 = eff_super ? {1'b0, dmg1} + {2'b0, dmg1[6:1]} : eff_res ? {2'b0, dmg1[6:1]} : {1'b0, dmg1};   // element
    wire caster_cursed = anim_caster ? curse1 : curse0;
    wire [7:0] dmg3 = caster_cursed ? {1'b0, dmg2[7:1]} : dmg2;                       // Curse
    wire [6:0] dmg = (dmg3 > {1'b0, MAX_HIT}) ? MAX_HIT : dmg3[6:0];                  // cap
    wire absorb = shield_victim && (anim_spell != 4'd7);                              // Beam: Pure
    wire [6:0] shamt_victim = victim ? shamt1 : shamt0;
    wire [6:0] block = !absorb ? 7'd0 : (anim_spell == 4'd4) ? {1'b0, shamt_victim[6:1]} : shamt_victim;
    // Timing (v12.1): the damage chain (base -> grade -> element -> curse -> cap -> shield -> HP) is split
    // over two pipeline registers. Its inputs only change in S_WAIT / at the impact itself, and the impact
    // comes at least one 60 Hz tick after the cast starts, so the registered values are always settled.
    reg [6:0] dmg_q, taken_q, miss_q, hp_after_q, heal_gain_q;
    wire [6:0] taken = (dmg_q > block) ? dmg_q - block : 7'd0;
    wire [6:0] heal_amt = scaled(HEAL_HP, cast_grade);
    wire [6:0] heal_gain = (HP_MAX - hp_caster < heal_amt) ? HP_MAX - hp_caster : heal_amt;
    always @(posedge clk) begin
        dmg_q <= dmg;                                                               // stage 1
        taken_q <= taken; miss_q <= dmg_q - taken;                                  // stage 2
        hp_after_q <= (hp_victim > taken) ? hp_victim - taken : 7'd0;
        heal_gain_q <= heal_gain;
    end
    wire [3:0] mp_caster = anim_caster ? mp1 : mp0;
    wire [6:0] mana_s = scaled({3'd0, MANA_MP}, cast_grade);
    wire [3:0] mana_amt = mana_s[3:0];
    wire [3:0] mana_gain = (MP_MAX - mp_caster < mana_amt) ? MP_MAX - mp_caster : mana_amt;
    wire caster_cleansable = anim_caster ? (burn_t1 != 2'd0 || curse1) : (burn_t0 != 2'd0 || curse0);
    wire is_attack = (dmg0 != 7'd0);
    // Burn at the start of the current player's turn
    wire [1:0] burn_t_p = player ? burn_t1 : burn_t0;
    wire [6:0] burn_d_p = player ? burn_d1 : burn_d0;
    wire [6:0] hp_p = player ? hp_real1 : hp_real0;
    wire [6:0] burn_taken = (hp_p > burn_d_p) ? burn_d_p : hp_p;
    // potions (v12.1): a switch edge uses the potion at once (item_used, LED off); it is drunk (item_pend)
    // the first time its owner waits for a rune. drink_i = lowest pending potion of the current player.
    wire [3:0] mp_p = player ? mp1 : mp0;
    wire [7:0] item_new = item_req & ~item_used;                  // edges of potions not used yet
    wire [3:0] pend_p = player ? item_pend[7:4] : item_pend[3:0];
    wire [1:0] drink_j = pend_p[0] ? 2'd0 : pend_p[1] ? 2'd1 : pend_p[2] ? 2'd2 : 2'd3;
    wire [2:0] drink_i = {player, drink_j};
    wire rq_mp = drink_j[1];                 // 0 healing, 1 mana
    wire [3:0] new_o = player ? item_new[3:0] : item_new[7:4];    // edges of the other player's potions
    wire hint_mp = !(new_o[0] || new_o[1]);
    wire [6:0] pot_hp_gain = (HP_MAX - hp_p < POT_HP) ? HP_MAX - hp_p : POT_HP;
    wire [3:0] pot_mp_gain = (MP_MAX - mp_p < POT_MP) ? MP_MAX - mp_p : POT_MP;
    wire [6:0] end_t = (anim_kind == A_SPELL) ? length_t(anim_spell) :
                       (anim_kind == A_FIZZLE) ? ((msg_kind == M_FAIL) ? FAIL_LEN : FIZZLE_LEN) : KO_LEN;
    wire drained = (hp0 == hp_real0) && (hp1 == hp_real1);

    localparam S_START=4'd0, S_TURN=4'd1, S_WAIT=4'd2, S_ACK=4'd3, S_ANIM=4'd4, S_SETTLE=4'd5,
               S_SWITCH=4'd6, S_OVER=4'd7, S_REGEN=4'd8, S_BURN=4'd9, S_BURNW=4'd10;
    reg [3:0] state;
    // ready: waiting for the drawing, HP bars settled and no potion being drunk
    assign ready = (state == S_WAIT) && drained && !bonus_req && (pend_p == 4'd0);

    always @(posedge clk)
        if (rst) idle_t <= 8'd0;
        else if (tick) idle_t <= idle_t + 1'b1;

    always @(posedge clk) begin
        if (rst || !active) begin
            state <= S_START; player <= 1'b0; over <= 1'b0; winner <= 2'd0;
            hp0 <= HP_MAX; hp1 <= HP_MAX; hp_real0 <= HP_MAX; hp_real1 <= HP_MAX;
            shield0 <= 1'b0; shield1 <= 1'b0; round <= 5'd1;
            anim_kind <= A_NONE; anim_spell <= 4'd0; anim_caster <= 1'b0; anim_t <= 7'd0; anim_absorb <= 1'b0;
            msg_kind <= M_BEGIN; msg_a <= 1'b0; msg_spell <= 4'd0; msg_v <= 7'd0; msg_w <= 7'd0;
            msg_e <= 2'd0; msg_grade <= G_FAIL; msg_sim <= 7'd0; msg_t <= 1'b0;
            turn_start <= 1'b0; cast_req <= 1'b0; resolve <= 1'b0; clear_canvas <= 1'b0;
            mark0 <= E_NONE; mark1 <= E_NONE; burn_t0 <= 2'd0; burn_t1 <= 2'd0; burn_d0 <= 7'd0; burn_d1 <= 7'd0;
            chill0 <= 1'b0; chill1 <= 1'b0; recoil0 <= 1'b0; recoil1 <= 1'b0; static0 <= 1'b0; static1 <= 1'b0;
            curse0 <= 1'b0; curse1 <= 1'b0; shamt0 <= 7'd0; shamt1 <= 7'd0; cast_grade <= G_FAIL; cast_sim <= 7'd0;
            item_used <= 8'd0; item_pend <= 8'd0; bonus_req <= 1'b0; mana_pend <= 1'b0; bonus_mp <= 4'd0;
        end else begin
            turn_start <= 1'b0; cast_req <= 1'b0; resolve <= 1'b0; clear_canvas <= 1'b0; bonus_req <= 1'b0;
            mana_pend <= 1'b0;
            if (mana_pend) bonus_req <= 1'b1;               // Mana: the scaled gain, one clock after resolve
            // potions: an OFF -> ON edge uses the potion at once (also during animations and in the other
            // player's turn); it is drunk when its owner waits for a rune (free action, the turn goes on)
            if (state != S_OVER) begin item_used <= item_used | item_new; item_pend <= item_pend | item_new; end
            if (state == S_WAIT && drained && !bonus_req && !mana_pend && !rec_done && !rec_blank) begin
                if (pend_p != 4'd0) begin                                   // drink one per settled clock
                    item_pend[drink_i] <= 1'b0;
                    msg_a <= player; msg_spell <= 4'd0; msg_e <= 2'd0; msg_t <= 1'b0;
                    msg_kind <= rq_mp ? M_POT_MP : M_POT_HP;
                    if (rq_mp) begin
                        bonus_req <= 1'b1; bonus_mp <= pot_mp_gain; msg_v <= {3'd0, pot_mp_gain};
                        msg_w <= (pot_mp_gain == 4'd0) ? 7'd1 : 7'd0;               // already full: used up
                    end else begin
                        if (player) hp_real1 <= hp_p + pot_hp_gain; else hp_real0 <= hp_p + pot_hp_gain;
                        msg_v <= pot_hp_gain; msg_w <= (pot_hp_gain == 7'd0) ? 7'd1 : 7'd0;
                    end
                end else if (new_o != 4'd0) begin                           // other player: drunk in its turn
                    msg_a <= ~player; msg_spell <= 4'd0; msg_e <= 2'd0; msg_t <= 1'b0;
                    msg_kind <= hint_mp ? M_POT_MP : M_POT_HP; msg_v <= 7'd0; msg_w <= 7'd2;
                end
            end
            if (tick) begin
                if (hp0 < hp_real0) hp0 <= hp0 + 1'b1; else if (hp0 > hp_real0) hp0 <= hp0 - 1'b1;
                if (hp1 < hp_real1) hp1 <= hp1 + 1'b1; else if (hp1 > hp_real1) hp1 <= hp1 - 1'b1;
            end
            case (state)
                S_START: state <= S_TURN;
                S_TURN: begin
                    turn_start <= 1'b1;                     // +3 MP, cooldowns count down
                    if (player) shield1 <= 1'b0; else shield0 <= 1'b0;   // unused shield expires
                    state <= S_REGEN;
                end
                S_REGEN: begin                              // mp_cooldown applies the regen now
                    if (player) begin chill1 <= 1'b0; recoil1 <= 1'b0; end else begin chill0 <= 1'b0; recoil0 <= 1'b0; end
                    state <= (burn_t_p != 2'd0) ? S_BURN : S_WAIT;
                end
                S_BURN: begin                               // Burn: damage at the turn start
                    if (player) begin hp_real1 <= hp_p - burn_taken; burn_t1 <= burn_t1 - 2'd1; end
                    else begin hp_real0 <= hp_p - burn_taken; burn_t0 <= burn_t0 - 2'd1; end
                    msg_kind <= M_BURN; msg_a <= player; msg_spell <= 4'd2; msg_v <= burn_taken; msg_w <= 7'd0;
                    msg_e <= 2'd0; msg_t <= 1'b0;
                    state <= S_BURNW;
                end
                S_BURNW:
                    if (drained) begin
                        if (hp_p == 7'd0) begin                 // burnt out: knock-out
                            anim_kind <= A_KO; anim_caster <= player; anim_t <= 7'd0;
                            msg_kind <= M_KO; msg_a <= ~player; msg_spell <= 4'd0; msg_v <= 7'd0; msg_w <= 7'd0;
                            state <= S_ANIM;            // (the canvas was cleared when the last turn ended)
                        end else state <= S_WAIT;
                    end
                S_WAIT:                                     // drawings only while ready (bars settled)
                    if (ready && rec_done && rec_digit < 4'd10 && grade_of(rec_sim) != G_FAIL) begin
                        anim_spell <= rec_digit; anim_caster <= player; cast_req <= 1'b1; state <= S_ACK;
                        cast_grade <= grade_of(rec_sim); cast_sim <= rec_sim;
                    end else if (ready && (rec_done || rec_blank)) begin
                        // FAIL (similarity below GRADE_G, or nothing drawn): no spell, no MP, the turn passes
                        anim_kind <= A_FIZZLE; anim_spell <= rec_blank ? 4'd0 : rec_digit; anim_caster <= player;
                        anim_t <= 7'd0; anim_absorb <= 1'b0;
                        msg_kind <= M_FAIL; msg_a <= player; msg_spell <= rec_blank ? 4'd0 : rec_digit;
                        msg_v <= rec_blank ? 7'd0 : rec_sim; msg_w <= {6'd0, rec_blank};
                        msg_e <= 2'd0; msg_grade <= G_FAIL; msg_sim <= rec_blank ? 7'd0 : rec_sim; msg_t <= 1'b0;
                        clear_canvas <= 1'b1; state <= S_ANIM;
                    end
                S_ACK:
                    if (cast_ack) begin
                        anim_t <= 7'd0; anim_absorb <= 1'b0; msg_a <= player; msg_spell <= anim_spell;
                        msg_v <= 7'd0; msg_w <= 7'd0; state <= S_ANIM;
                        msg_e <= 2'd0; msg_grade <= cast_grade; msg_sim <= cast_sim; msg_t <= 1'b0;
                        if (cast_ok) begin anim_kind <= A_SPELL; msg_kind <= M_CAST; end
                        else begin
                            anim_kind <= A_FIZZLE;
                            msg_kind <= (cast_reason == R_NO_MP) ? M_NO_MP : M_COOL;
                        end
                    end
                S_ANIM:
                    if (tick) begin
                        if (anim_kind == A_SPELL && anim_t == impact_t(anim_spell)) begin
                            resolve <= 1'b1;                // mana gathering is added by mp_cooldown
                            msg_a <= anim_caster; msg_spell <= anim_spell;
                            if (is_attack) begin
                                anim_absorb <= absorb;
                                if (victim) begin hp_real1 <= hp_after_q; if (absorb) shield1 <= 1'b0; end
                                else begin hp_real0 <= hp_after_q; if (absorb) shield0 <= 1'b0; end
                                msg_kind <= absorb ? M_HIT_SH : M_HIT;
                                msg_v <= taken_q; msg_w <= miss_q;
                                msg_e <= eff_super ? 2'd1 : eff_res ? 2'd2 : 2'd0;
                                msg_t <= (anim_spell == 4'd4) ? absorb : (anim_spell == 4'd7) ? shield_victim : 1'b1;
                                if (anim_caster) mark1 <= e_att; else mark0 <= e_att;     // elemental mark
                                case (anim_spell)                                         // traits on the target
                                    4'd1: if (victim) static1 <= 1'b1; else static0 <= 1'b1;
                                    4'd2: if (victim) begin burn_t1 <= 2'd2; burn_d1 <= scaled(BURN_DMG, cast_grade); end
                                          else begin burn_t0 <= 2'd2; burn_d0 <= scaled(BURN_DMG, cast_grade); end
                                    4'd3: if (victim) chill1 <= 1'b1; else chill0 <= 1'b1;
                                    4'd6: if (victim) curse1 <= 1'b1; else curse0 <= 1'b1;
                                    4'd8: if (anim_caster) recoil1 <= 1'b1; else recoil0 <= 1'b1;
                                    default: ;
                                endcase
                            end else if (anim_spell == 4'd5) begin
                                if (anim_caster) begin hp_real1 <= hp_caster + heal_gain_q; burn_t1 <= 2'd0; curse1 <= 1'b0; end
                                else begin hp_real0 <= hp_caster + heal_gain_q; burn_t0 <= 2'd0; curse0 <= 1'b0; end
                                msg_kind <= M_HEAL; msg_v <= heal_gain_q; msg_w <= 7'd0; msg_t <= caster_cleansable;
                            end else if (anim_spell == 4'd9) begin
                                if (anim_caster) mark1 <= E_NONE; else mark0 <= E_NONE;   // Focus
                                mana_pend <= 1'b1; bonus_mp <= mana_gain;                 // added next clock
                                msg_kind <= M_MANA; msg_v <= {3'd0, mana_gain}; msg_w <= 7'd0;
                            end else begin
                                if (anim_caster) begin shield1 <= 1'b1; shamt1 <= scaled(SHIELD_AMT, cast_grade); end
                                else begin shield0 <= 1'b1; shamt0 <= scaled(SHIELD_AMT, cast_grade); end
                                msg_kind <= M_SHIELD; msg_v <= 7'd0; msg_w <= 7'd0;
                            end
                        end
                        if (anim_t < end_t - 1'b1) anim_t <= anim_t + 1'b1;
                        else if (anim_kind == A_KO) begin
                            anim_kind <= A_NONE; over <= 1'b1; winner <= anim_caster ? 2'd1 : 2'd2;
                            state <= S_OVER;
                        end else state <= S_SETTLE;
                    end
                S_SETTLE:
                    if (drained) begin
                        if (anim_kind == A_FIZZLE && msg_kind == M_FAIL) begin
                            anim_kind <= A_NONE; state <= S_SWITCH;          // FAIL: the turn passes
                        end else if (anim_kind == A_FIZZLE) begin
                            anim_kind <= A_NONE; clear_canvas <= 1'b1; state <= S_WAIT;
                        end else if (is_attack && hp_victim == 7'd0) begin
                            anim_kind <= A_KO; anim_caster <= victim; anim_t <= 7'd0;
                            msg_kind <= M_KO; msg_a <= anim_caster; msg_spell <= 4'd0; msg_v <= 7'd0; msg_w <= 7'd0;
                            msg_e <= 2'd0; msg_t <= 1'b0;
                            clear_canvas <= 1'b1; state <= S_ANIM;
                        end else begin
                            anim_kind <= A_NONE; clear_canvas <= 1'b1; state <= S_SWITCH;
                        end
                    end
                S_SWITCH: begin
                    // Static and Curse last for the affected player's own turn, which ends now
                    if (player) begin static1 <= 1'b0; curse1 <= 1'b0; end else begin static0 <= 1'b0; curse0 <= 1'b0; end
                    if (player && round == ROUNDS) begin
                        over <= 1'b1; msg_v <= 7'd0; msg_w <= 7'd0; msg_spell <= 4'd0;
                        msg_e <= 2'd0; msg_t <= 1'b0;
                        if (hp_real0 == hp_real1) begin winner <= 2'd3; msg_kind <= M_DRAW; msg_a <= 1'b0; end
                        else begin
                            winner <= (hp_real0 > hp_real1) ? 2'd1 : 2'd2;
                            msg_kind <= M_TIME; msg_a <= (hp_real1 > hp_real0);
                        end
                        state <= S_OVER;
                    end else begin
                        if (player) round <= round + 1'b1;
                        player <= ~player; state <= S_TURN;
                    end
                end
                S_OVER: ;
                default: state <= S_START;
            endcase
        end
    end
endmodule
