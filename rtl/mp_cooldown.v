`timescale 1ns/1ps
// =============================================================================
// mp_cooldown - MP and spell-cooldown subsystem for both players (Member 2)
//
// This module is the only owner of each player's MP and of the cooldown counter
// of every spell for each player. The game controller (Member 3) sends events
// in; the controller and the display (Member 4) read the outputs. Nobody else
// keeps a copy of these values.
//
// Events are one-clock pulses. `player` is sampled on the same edge as the
// pulse, so the controller can simply wire its current-player register to it.
//
//   turn_start  `player`'s own turn begins.
//               * `player` gains REGEN_MP (3), capped at MAX_MP.
//               * The other player's turn has just ended, so each of the other
//                 player's cooldowns goes down by one, except the spell that
//                 player cast in that turn (its cooldown starts counting from
//                 the end of the NEXT own turn, see "Cooldown rule" below).
//               * Any accepted cast that was never resolved is dropped as a
//                 failure (no MP refund, no gain).
//
//   cast_req    `player` confirms the spell `cast_spell` (0..9). Answered by
//               cast_ack one clock later with cast_ok / cast_reason. On
//               acceptance the availability check, the MP deduction and the
//               cooldown start are done on that single clock edge, so the
//               operation is atomic. A player gets at most one accepted cast
//               per turn; further requests in the same turn are rejected.
//
//   resolve     `player`'s accepted cast has finished (recognition + combat).
//               resolve_success=1: the spell's mana-gathering gain is added
//               (capped at MAX_MP). resolve_success=0 (wrong rune, blank,
//               low quality, drawing timeout): nothing is refunded. Sending
//               resolve for a failed cast is optional; the next turn_start
//               drops the cast anyway.
//
//   game_reset  restart: both players back to START_MP, all cooldowns 0.
//               Send the first turn_start at least one clock later.
//
// Spell traits (v11.1, Duel Night elements and traits). Tie these to the neutral values
// (regen0/1 = REGEN_MP, extra_cost0/1 = 0, resolve_weak = 0) for the plain rules:
//   regen0/1      MP that player gains at its next turn_start instead of REGEN_MP
//                 (Frost "Chill": 1, Meteor "Recoil": 0); still capped at MAX_MP.
//   extra_cost0/1 added to every spell cost of that player, in the cast check and in
//                 availX (Spark "Static": +1 for the player's next turn).
//   resolve_weak  with resolve: the cast was weak (rune similarity below the
//                 threshold), the mana-gathering gain is divided by 4.
//   bonus_req     pulse: `player` gains bonus_mp (mana potion), capped at MAX_MP.
//                 Counts as an event for the collision rule below (dropped and
//                 protocol_error set if it arrives with turn_start/cast_req/resolve).
//                 Tie to 0 if unused.
//
// Cooldown rule: a spell cast with cooldown N cannot be cast during the
// caster's next N own turns. Example, N=1: cast in own turn T, blocked in own
// turn T+1, available again in own turn T+2. The cdX output of a spell is the
// number of the owner's own turns it is still blocked for (counting the
// current turn while it is that player's turn), so it can be shown directly.
//
// A failed cast keeps both the MP cost and the cooldown it started.
//
// If more than one of turn_start / cast_req / resolve arrive on the same
// clock, only the first in that order is applied, a colliding cast_req is
// still acknowledged (rejected with R_BUSY) so the controller never waits
// forever, and protocol_error is set. protocol_error is also set by a resolve
// with no accepted cast pending. It stays set until rst or game_reset.
//
// cast_reason codes (valid with cast_ack, held until the next cast_ack):
//   0 R_OK         accepted
//   1 R_BAD_SPELL  cast_spell >= 10
//   2 R_NO_MP      MP lower than the spell cost
//   3 R_COOLDOWN   spell still cooling down
//   4 R_TURN_USED  this player already had a cast accepted this turn
//   5 R_BUSY       request collided with another event or with game_reset
// When several reasons apply, the first one in the order BUSY, BAD_SPELL,
// TURN_USED, COOLDOWN, NO_MP is reported.
// =============================================================================
module mp_cooldown #(
    parameter [3:0]  MAX_MP   = 4'd10,
    parameter [3:0]  START_MP = 4'd4,
    parameter [3:0]  REGEN_MP = 4'd3,
    // Spell tables. Spell s uses bits [s*4 +: 4] (cost, gain) or [s*3 +: 3]
    // (cooldown), so the right-most field is spell 0.
    // PLACEHOLDER values: replace them with the group's agreed spell list.
    //                     spell:  9     8     7     6     5     4     3     2     1     0
    parameter [39:0] SPELL_COST = {4'd0, 4'd7, 4'd5, 4'd4, 4'd2, 4'd4, 4'd3, 4'd3, 4'd3, 4'd2},
    parameter [29:0] SPELL_CD   = {3'd2, 3'd3, 3'd2, 3'd2, 3'd1, 3'd1, 3'd1, 3'd1, 3'd1, 3'd0},
    parameter [39:0] SPELL_GAIN = {4'd4, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0}
)(
    input  wire        clk,
    input  wire        rst,
    // Events from the game controller
    input  wire        game_reset,
    input  wire        player,
    input  wire        turn_start,
    input  wire        cast_req,
    input  wire [3:0]  cast_spell,
    input  wire        resolve,
    input  wire        resolve_success,
    input  wire        resolve_weak,
    input  wire        bonus_req,
    input  wire [3:0]  bonus_mp,
    // Spell traits (see above)
    input  wire [3:0]  regen0,
    input  wire [3:0]  regen1,
    input  wire [3:0]  extra_cost0,
    input  wire [3:0]  extra_cost1,
    // Answer to cast_req
    output reg         cast_ack,
    output reg         cast_ok,
    output reg  [2:0]  cast_reason,
    // Authoritative state for the controller and the display
    output wire [3:0]  mp0,
    output wire [3:0]  mp1,
    output wire [29:0] cd0,          // spell s at [s*3 +: 3]
    output wire [29:0] cd1,
    output wire [9:0]  avail0,       // cooldown is 0 and MP >= cost
    output wire [9:0]  avail1,
    output wire [1:0]  any_avail,    // [p]: player p can afford at least one spell
    output wire [1:0]  cast_pending, // [p]: accepted cast waiting for resolve
    output wire [1:0]  turn_used,    // [p]: p already had a cast accepted this turn
    // Static spell table lookup (for the display)
    input  wire [3:0]  info_spell,
    output wire [3:0]  info_cost,
    output wire [2:0]  info_cooldown,
    output wire [3:0]  info_gain,
    output reg         protocol_error
);
    localparam [2:0] R_OK=3'd0, R_BAD_SPELL=3'd1, R_NO_MP=3'd2, R_COOLDOWN=3'd3,
                     R_TURN_USED=3'd4, R_BUSY=3'd5;

    // Tables padded to 16 entries so a 4-bit index never selects out of range.
    localparam [63:0] COST_X = {24'd0, SPELL_COST};
    localparam [47:0] CD_X   = {18'd0, SPELL_CD};
    localparam [63:0] GAIN_X = {24'd0, SPELL_GAIN};
    function [3:0] cost_of;
        input [3:0] s;
        cost_of = (s < 4'd10) ? COST_X[s*4 +: 4] : 4'd15;
    endfunction
    function [2:0] cooldown_of;
        input [3:0] s;
        cooldown_of = CD_X[s*3 +: 3];
    endfunction
    function [3:0] gain_of;
        input [3:0] s;
        gain_of = GAIN_X[s*4 +: 4];
    endfunction
    function [3:0] add_sat;
        input [3:0] a, b;
        reg [4:0] sum;
        begin
            sum = {1'b0, a} + {1'b0, b};
            add_sat = (sum > {1'b0, MAX_MP}) ? MAX_MP : sum[3:0];
        end
    endfunction

    reg [3:0] mp [0:1];
    reg [2:0] cd [0:19];          // player p, spell s -> cd[p*10 + s]
    reg [1:0] used;               // accepted cast in the current turn
    reg [1:0] pend;               // accepted cast not resolved yet
    reg [3:0] used_spell [0:1];   // spell of that accepted cast

    wire other = ~player;
    wire [4:0] base_self  = player ? 5'd10 : 5'd0;
    wire [4:0] base_other = player ? 5'd0  : 5'd10;
    wire       spell_valid = cast_spell < 4'd10;
    wire [4:0] req_index = base_self + (spell_valid ? {1'b0, cast_spell} : 5'd0);
    wire [3:0] req_mp = mp[player];
    wire [3:0] req_extra = player ? extra_cost1 : extra_cost0;
    wire [4:0] req_cost = {1'b0, cost_of(cast_spell)} + {1'b0, req_extra};
    wire [2:0] req_cd_now = cd[req_index];
    wire collision = (turn_start & cast_req) | (turn_start & resolve) | (cast_req & resolve) |
                     (bonus_req & (turn_start | cast_req | resolve));

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            mp[0] <= START_MP; mp[1] <= START_MP;
            for (i = 0; i < 20; i = i + 1) cd[i] <= 3'd0;
            used <= 2'b00; pend <= 2'b00; used_spell[0] <= 4'd0; used_spell[1] <= 4'd0;
            cast_ack <= 1'b0; cast_ok <= 1'b0; cast_reason <= R_OK; protocol_error <= 1'b0;
        end else begin
            cast_ack <= cast_req;
            if (game_reset) begin
                mp[0] <= START_MP; mp[1] <= START_MP;
                for (i = 0; i < 20; i = i + 1) cd[i] <= 3'd0;
                used <= 2'b00; pend <= 2'b00; used_spell[0] <= 4'd0; used_spell[1] <= 4'd0;
                if (cast_req) begin cast_ok <= 1'b0; cast_reason <= R_BUSY; end
                protocol_error <= turn_start | cast_req | resolve | bonus_req;
            end else begin
                if (collision) protocol_error <= 1'b1;
                if (turn_start) begin
                    mp[player] <= add_sat(mp[player], player ? regen1 : regen0);
                    // The other player's turn just ended: count it for their cooldowns.
                    for (i = 0; i < 10; i = i + 1)
                        if (cd[base_other + i] != 3'd0 &&
                            !(used[other] && used_spell[other] == i))
                            cd[base_other + i] <= cd[base_other + i] - 3'd1;
                    used <= 2'b00; pend <= 2'b00;
                    if (cast_req) begin cast_ok <= 1'b0; cast_reason <= R_BUSY; end
                end else if (resolve) begin
                    if (pend[player]) begin
                        pend[player] <= 1'b0;
                        if (resolve_success)
                            mp[player] <= add_sat(mp[player], resolve_weak ? gain_of(used_spell[player]) >> 2
                                                                         : gain_of(used_spell[player]));
                    end else begin
                        protocol_error <= 1'b1;
                    end
                    if (cast_req) begin cast_ok <= 1'b0; cast_reason <= R_BUSY; end
                end else if (cast_req) begin
                    cast_ok <= 1'b0;
                    if (!spell_valid)              cast_reason <= R_BAD_SPELL;
                    else if (used[player])         cast_reason <= R_TURN_USED;
                    else if (req_cd_now != 3'd0)   cast_reason <= R_COOLDOWN;
                    else if ({1'b0, req_mp} < req_cost) cast_reason <= R_NO_MP;
                    else begin
                        // Atomic: deduct MP, start cooldown, lock the turn.
                        mp[player] <= req_mp - req_cost[3:0];
                        cd[req_index] <= cooldown_of(cast_spell);
                        used[player] <= 1'b1;
                        pend[player] <= 1'b1;
                        used_spell[player] <= cast_spell;
                        cast_ok <= 1'b1;
                        cast_reason <= R_OK;
                    end
                end else if (bonus_req) begin
                    mp[player] <= add_sat(mp[player], bonus_mp);   // mana potion
                end
            end
        end
    end

    assign mp0 = mp[0];
    assign mp1 = mp[1];
    genvar g;
    generate
        for (g = 0; g < 10; g = g + 1) begin : per_spell
            assign cd0[g*3 +: 3] = cd[g];
            assign cd1[g*3 +: 3] = cd[10 + g];
            assign avail0[g] = (cd[g] == 3'd0)      && ({1'b0, mp[0]} >= {1'b0, SPELL_COST[g*4 +: 4]} + {1'b0, extra_cost0});
            assign avail1[g] = (cd[10 + g] == 3'd0) && ({1'b0, mp[1]} >= {1'b0, SPELL_COST[g*4 +: 4]} + {1'b0, extra_cost1});
        end
    endgenerate
    assign any_avail    = {|avail1, |avail0};
    assign cast_pending = pend;
    assign turn_used    = used;
    assign info_cost     = cost_of(info_spell);
    assign info_cooldown = cooldown_of(info_spell);
    assign info_gain     = gain_of(info_spell);

    // synthesis translate_off
    integer k;
    initial begin
        #0;
        if (START_MP > MAX_MP)
            $display("WARNING mp_cooldown: START_MP %0d > MAX_MP %0d", START_MP, MAX_MP);
        for (k = 0; k < 10; k = k + 1)
            if (SPELL_COST[k*4 +: 4] > MAX_MP)
                $display("WARNING mp_cooldown: spell %0d costs %0d > MAX_MP, it can never be cast",
                         k, SPELL_COST[k*4 +: 4]);
    end
    // synthesis translate_on
endmodule
