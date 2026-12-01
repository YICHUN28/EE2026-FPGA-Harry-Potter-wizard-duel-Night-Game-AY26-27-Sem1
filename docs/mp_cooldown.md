# MP and cooldown subsystem (`rtl/mp_cooldown.v`)

Owner: Member 2 (Liao Yiran). Duel Night, group S2_17.

This module is the single owner of both players' MP and of every spell's
cooldown for both players. The game controller (Member 3) sends it events;
the controller and the display (Member 4) read its outputs. No other module
keeps a copy of MP or cooldowns.

## Rules implemented

| Proposal rule | Behaviour in the module |
|---|---|
| Restore 3 MP at the start of each player's own turn | `turn_start` adds `REGEN_MP` (3) to `player`, capped at `MAX_MP` |
| MP limits | MP never goes above `MAX_MP` (regen and gathering are capped) and never below 0 (a cast needs MP >= cost) |
| Spell costs | per-spell `SPELL_COST` table |
| Mana-gathering effects | per-spell `SPELL_GAIN` table, added on a *successful* `resolve`, capped at `MAX_MP` |
| Check, deduct MP and start the cooldown as one atomic operation | all three happen on the single clock edge that produces `cast_ack`; a rejected request changes nothing |
| Failed casts do not refund MP | a failed or timed-out cast keeps both the MP cost and the cooldown it started |
| Cooldown 1 prevents use during the player's next own turn | cooldown N blocks the caster's next N own turns (see below) |
| Spell-availability outputs | `avail0` / `avail1`: cooldown is 0 and MP >= cost |

Extra protection for the "exactly one resolution per cast" requirement: a
player can have only one cast accepted per turn, so repeated requests or
double clicks can never charge MP twice.

## Ports

| Port | Dir | Width | Meaning |
|---|---|---|---|
| `clk`, `rst` | in | 1 | 100 MHz clock, synchronous reset (same as the rest of the design, `app_rst`) |
| `game_reset` | in | 1 | pulse: new match, both players back to `START_MP`, all cooldowns 0 |
| `player` | in | 1 | player the event is for; wire the controller's current-player register here |
| `turn_start` | in | 1 | pulse: `player`'s own turn begins |
| `cast_req` | in | 1 | pulse: `player` confirms spell `cast_spell` |
| `cast_spell` | in | 4 | spell index 0..9 |
| `resolve` | in | 1 | pulse: `player`'s accepted cast has finished |
| `resolve_success` | in | 1 | 1 = rune accepted (gathering applies), 0 = failed |
| `cast_ack` | out | 1 | one-clock pulse, exactly one clock after every `cast_req` (except while `rst` is high) |
| `cast_ok` | out | 1 | 1 = accepted. Held until the next `cast_ack` |
| `cast_reason` | out | 3 | reason code below. Held until the next `cast_ack` |
| `mp0`, `mp1` | out | 4 | MP of player 0 / 1 |
| `cd0`, `cd1` | out | 30 | cooldown of spell s at bits `[s*3 +: 3]` |
| `avail0`, `avail1` | out | 10 | bit s = spell s castable now (cooldown 0 and enough MP) |
| `any_avail` | out | 2 | bit p = player p has at least one castable spell |
| `cast_pending` | out | 2 | bit p = p has an accepted cast that is not resolved yet |
| `turn_used` | out | 2 | bit p = p already had a cast accepted this turn |
| `info_spell` | in | 4 | spell table lookup for the display |
| `info_cost`, `info_cooldown`, `info_gain` | out | 4/3/4 | table values of `info_spell` (combinational) |
| `protocol_error` | out | 1 | sticky debug flag, see "Event rules" (good on an LED) |

`cast_reason` codes:

| Code | Name | Meaning |
|---|---|---|
| 0 | `R_OK` | accepted |
| 1 | `R_BAD_SPELL` | `cast_spell` >= 10 |
| 2 | `R_NO_MP` | MP lower than the cost |
| 3 | `R_COOLDOWN` | spell still cooling down |
| 4 | `R_TURN_USED` | this player already had a cast accepted this turn |
| 5 | `R_BUSY` | request arrived together with another event or `game_reset` |

If several apply, the first in the order BUSY, BAD_SPELL, TURN_USED,
COOLDOWN, NO_MP is reported.

## Cast handshake

```
clk            _/ \_/ \_/ \_/ \_/ \_
cast_req       ___/^^^\_____________    player, cast_spell sampled here
cast_ack       _______/^^^\_________    one clock later, always
cast_ok/reason xxxxxxx< valid, held until the next ack >
mp, cd, avail  ==old==X==new=========   changed on the same edge as cast_ack
```

The controller enters the drawing phase only when `cast_ack && cast_ok`.
On a rejection it stays in spell selection (the 10 s timer keeps running)
and can show the reason.

## Cooldown rule

A spell cast with cooldown N cannot be cast in the caster's next N own turns.
The `cd` output is the number of the owner's own turns the spell is still
blocked for, counting the current turn while it is that player's turn, so the
display can show it directly. Example for a spell with cooldown 1 cast by
player 0:

| Moment | `cd0` of that spell | Castable by P0? |
|---|---|---|
| P0 turn T, just after the cast | 1 | (turn already used) |
| P1's turn | 1 | - |
| P0 turn T+1 | 1 | no, R_COOLDOWN |
| P1's turn | 0 | - |
| P0 turn T+2 | 0 | yes |

How it is done: when `turn_start` arrives for player q, player q's opponent
has just finished a turn, so each of the opponent's non-zero cooldowns goes
down by 1, except the spell the opponent cast in that turn.

## Event rules for the controller (Member 3)

1. New match: pulse `game_reset`; send the first `turn_start` at least one
   clock later.
2. Turn change: update the current-player register, then pulse `turn_start`
   (the module samples `player` together with the pulse). The same pulse can
   drive Member 1's shield expiry.
3. Spell confirmed: pulse `cast_req` once with the locked spell, wait for
   `cast_ack`.
4. After recognition and combat resolution: pulse `resolve` with
   `resolve_success`. For a failed cast this is optional; the next
   `turn_start` drops an unresolved cast as a failure (no refund).
5. Send at most one of `turn_start`, `cast_req`, `resolve` per clock. If two
   collide, only the first in that order is applied, a colliding `cast_req`
   is still answered (R_BUSY) so the controller never waits forever, and
   `protocol_error` is set. `resolve` with nothing pending also sets it.
   `protocol_error` clears on `rst` or `game_reset`.

## Spell table (placeholder values)

The tables are parameters, so the agreed spell list can be set once at the
top level and passed in. The values below are placeholders until the group
fixes the spell list.

| Spell | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
|---|---|---|---|---|---|---|---|---|---|---|
| Cost (MP) | 2 | 3 | 3 | 3 | 4 | 2 | 4 | 5 | 7 | 0 |
| Cooldown (own turns) | 0 | 1 | 1 | 1 | 1 | 1 | 2 | 2 | 3 | 2 |
| Gain (MP, gathering) | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 |

`MAX_MP = 10`, `START_MP = 4`, `REGEN_MP = 3`. With these values a player
begins the first turn with 7 MP (4 + 3), because the first `turn_start` also
regenerates. To begin the first turn with X MP, set `START_MP = X - 3`.

Keep at least one spell with cost <= 3 and cooldown 0 (spell 0 above): then
every player can always cast something at the start of their turn, so the
game never stalls on "no spell available". `any_avail` lets the controller
check this anyway.

Override example at the top level:

```verilog
mp_cooldown #(
    .MAX_MP(4'd10), .START_MP(4'd4), .REGEN_MP(4'd3),
    //            spell:  9     8     7     6     5     4     3     2     1     0
    .SPELL_COST({4'd0, 4'd7, 4'd5, 4'd4, 4'd2, 4'd4, 4'd3, 4'd3, 4'd3, 4'd2}),
    .SPELL_CD  ({3'd2, 3'd3, 3'd2, 3'd2, 3'd1, 3'd1, 3'd1, 3'd1, 3'd1, 3'd0}),
    .SPELL_GAIN({4'd4, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0, 4'd0})
) mana (
    .clk(clk), .rst(app_rst),
    .game_reset(gc_game_reset), .player(gc_player),
    .turn_start(gc_turn_start), .cast_req(gc_cast_req), .cast_spell(gc_spell),
    .resolve(gc_resolve), .resolve_success(gc_cast_success),
    .cast_ack(mp_cast_ack), .cast_ok(mp_cast_ok), .cast_reason(mp_cast_reason),
    .mp0(mp0), .mp1(mp1), .cd0(cd0), .cd1(cd1),
    .avail0(avail0), .avail1(avail1), .any_avail(any_avail),
    .cast_pending(), .turn_used(),
    .info_spell(ui_spell), .info_cost(ui_cost), .info_cooldown(ui_cd), .info_gain(ui_gain),
    .protocol_error(mp_protocol_error));
```

Limits: MP 0..15 (4 bits), cooldown 0..7, cost and gain 0..15. The
simulation prints a warning if `START_MP > MAX_MP` or a spell costs more than
`MAX_MP`.

## Verification (`sim/tb_mp_cooldown.sv`)

The testbench reads the spell table from the module itself, so it keeps
working after the table is edited. It runs:

- Directed tests: reset state; regeneration and the MP cap; atomic accept
  (MP, cooldown, pending and turn flag change on the ack edge) and one cast
  per turn; rejects with no state change; the cooldown rule for every spell
  and both players, with expectations computed from the rule text; no refund
  on failure or timeout; mana gathering (success only, capped, applied once);
  MP exactly equal to the cost accepted and one less rejected; event
  collisions; `game_reset` and `rst`; the info port.
- Random tests compared every clock against a reference model: 20,000 turns
  of legal play and 50,000 clocks of arbitrary event combinations. The test
  fails if any reason code, any spell, gathering or the MP cap was never
  exercised.

Run it with the other testbenches: `source scripts/run_all_simulations.tcl`
in Vivado (now 7 testbenches), or set `tb_mp_cooldown` as the simulation top.
Shorter random runs: add `-testplusarg TURNS=2000 -testplusarg CHAOS=5000`
to the xsim options. It also runs on Icarus Verilog 12:

```
iverilog -g2012 -o tb_mp.vvp rtl/mp_cooldown.v sim/tb_mp_cooldown.sv
vvp -n tb_mp.vvp
```

The testbench was checked against 13 deliberately broken copies of the
module (for example: cooldown counted from the wrong turn, cooldown not
skipping the turn of the cast, MP refunded on failure, gathering on failure,
two casts per turn, `>` instead of `>=` for the cost, missing ack on
collision). Every one of them fails the testbench, and every one also fails
the directed tests alone, without the reference model.

## On the board (`rtl/game_ctrl.v`)

`game_ctrl` drives this module in the Duel Night battle game (see
`CHANGES_BATTLE.txt`; the battle is the Wizard Duel choice of the start menu,
`CHANGES_MENU.txt`, and the module is held in reset while another screen is
shown). Every digit recognised in DRAW mode is a cast request
for the current player (digit = spell, 0 = Shield); `turn_start` is sent at the
start of every turn, `resolve` (success) at the impact of an accepted spell, so
spell 9 (Mana) gathers MP. Its spell table: costs 2,1,3,3,5,4,2,4,7,0 and
cooldowns 1,0,1,1,2,2,1,1,3,2 for spells 0..9, gain 4 MP for spell 9. The VGA
spell menu shows the current player's costs, `avail` and `cd` values.
