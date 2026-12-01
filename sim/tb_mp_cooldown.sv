`timescale 1ns/1ps
// Self-checking testbench for rtl/mp_cooldown.v
//
// 1. Directed tests of every rule in the proposal (regen, costs, limits,
//    atomic cast, no refund, cooldown counted in own turns, mana gathering,
//    rejects, event collisions, game reset, rst).
// 2. Random stress: a legal-game generator and a "chaos" generator, compared
//    every clock against a reference model of the documented behaviour.
//
// 3. Spell traits (v11.1): per-player regen and extra cost, weak resolve (directed test,
//    and randomised in both stress generators against the model).
//
// The spell table is read from the DUT itself (info_* port and parameters),
// so the tests keep working when the group edits the placeholder table.
// The directed cooldown test computes its expectations from the rule text
// ("cooldown N blocks the next N own turns"), not from the reference model.
module tb_mp_cooldown;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1, game_reset = 0, player = 0, turn_start = 0, cast_req = 0;
    reg resolve = 0, resolve_success = 0, resolve_weak = 0, bonus_req = 0;
    reg [3:0] bonus_mp = 5;
    reg [3:0] regen0 = 3, regen1 = 3, extra_cost0 = 0, extra_cost1 = 0;
    int trait_rand = 0;      // 1: random trait inputs on every step (stress tests)
    int chaos = 0;           // 1: random_chaos (bonus_req may collide with other events)
    reg [3:0] cast_spell = 0, info_spell = 0;
    wire cast_ack, cast_ok, protocol_error;
    wire [2:0] cast_reason;
    wire [3:0] mp0, mp1, info_cost, info_gain;
    wire [2:0] info_cooldown;
    wire [29:0] cd0, cd1;
    wire [9:0] avail0, avail1;
    wire [1:0] any_avail, cast_pending, turn_used;

    mp_cooldown dut(
        .clk(clk), .rst(rst), .game_reset(game_reset), .player(player),
        .turn_start(turn_start), .cast_req(cast_req), .cast_spell(cast_spell),
        .resolve(resolve), .resolve_success(resolve_success), .resolve_weak(resolve_weak),
        .bonus_req(bonus_req), .bonus_mp(bonus_mp),
        .regen0(regen0), .regen1(regen1), .extra_cost0(extra_cost0), .extra_cost1(extra_cost1),
        .cast_ack(cast_ack), .cast_ok(cast_ok), .cast_reason(cast_reason),
        .mp0(mp0), .mp1(mp1), .cd0(cd0), .cd1(cd1), .avail0(avail0), .avail1(avail1),
        .any_avail(any_avail), .cast_pending(cast_pending), .turn_used(turn_used),
        .info_spell(info_spell), .info_cost(info_cost), .info_cooldown(info_cooldown),
        .info_gain(info_gain), .protocol_error(protocol_error));

    localparam R_OK=0, R_BAD_SPELL=1, R_NO_MP=2, R_COOLDOWN=3, R_TURN_USED=4, R_BUSY=5;

    // ---------------- spell table (read from the DUT) ----------------
    int M_MAX, M_START, M_REGEN;
    int T_COST[0:9], T_CD[0:9], T_GAIN[0:9];

    // ---------------- reference model ----------------
    int m_mp[0:1], m_cd[0:1][0:9], m_used[0:1], m_pend[0:1], m_us[0:1];
    int m_err, m_ok, m_reason, m_ack;

    function automatic int sat(input int v);
        return (v > M_MAX) ? M_MAX : v;
    endfunction

    task automatic model_init();
        int p, s;
        for (p = 0; p < 2; p++) begin
            m_mp[p] = M_START; m_used[p] = 0; m_pend[p] = 0; m_us[p] = 0;
            for (s = 0; s < 10; s++) m_cd[p][s] = 0;
        end
    endtask

    // statistics, also used to prove the random tests were not vacuous
    int n_accept = 0, n_reject = 0, n_gain = 0, n_regen_cap = 0, n_collide = 0;
    int n_weak_gain = 0, n_extra_reject = 0, n_low_regen = 0, n_bonus = 0;
    int m_bonus;     // bonus_req of the current step (stimulus), applied by model_step
    function automatic int regen_of(input int p); return p ? regen1 : regen0; endfunction
    function automatic int extra_of(input int p); return p ? extra_cost1 : extra_cost0; endfunction
    int n_reason[0:5];
    int n_spell_ok[0:9];

    task automatic model_step(input int gr, input int p, input int ts, input int cr,
                              input int sp, input int rv, input int rs);
        int o, s;
        m_ack = cr;
        if (gr) begin
            model_init();
            if (cr) begin m_ok = 0; m_reason = R_BUSY; n_reason[R_BUSY]++; n_reject++; end
            m_err = ts | cr | rv | m_bonus;
        end else begin
            if ((ts && cr) || (ts && rv) || (cr && rv) || (m_bonus && (ts || cr || rv))) begin m_err = 1; n_collide++; end
            if (ts) begin
                if (m_mp[p] + regen_of(p) > M_MAX) n_regen_cap++;
                if (regen_of(p) < M_REGEN) n_low_regen++;
                m_mp[p] = sat(m_mp[p] + regen_of(p));
                o = 1 - p;
                for (s = 0; s < 10; s++)
                    if (m_cd[o][s] != 0 && !(m_used[o] && m_us[o] == s)) m_cd[o][s]--;
                m_used[0] = 0; m_used[1] = 0; m_pend[0] = 0; m_pend[1] = 0;
                if (cr) begin m_ok = 0; m_reason = R_BUSY; n_reason[R_BUSY]++; n_reject++; end
            end else if (rv) begin
                if (m_pend[p]) begin
                    m_pend[p] = 0;
                    if (rs && T_GAIN[m_us[p]] > 0) begin
                        m_mp[p] = sat(m_mp[p] + (resolve_weak ? T_GAIN[m_us[p]] >> 2 : T_GAIN[m_us[p]]));
                        n_gain++; if (resolve_weak) n_weak_gain++;
                    end
                end else m_err = 1;
                if (cr) begin m_ok = 0; m_reason = R_BUSY; n_reason[R_BUSY]++; n_reject++; end
            end else if (cr) begin
                m_ok = 0;
                if (sp >= 10)                 m_reason = R_BAD_SPELL;
                else if (m_used[p])           m_reason = R_TURN_USED;
                else if (m_cd[p][sp] != 0)    m_reason = R_COOLDOWN;
                else if (m_mp[p] < T_COST[sp] + extra_of(p)) begin
                    m_reason = R_NO_MP;
                    if (m_mp[p] >= T_COST[sp]) n_extra_reject++;
                end else begin
                    m_mp[p] = m_mp[p] - T_COST[sp] - extra_of(p);
                    m_cd[p][sp] = T_CD[sp];
                    m_used[p] = 1; m_pend[p] = 1; m_us[p] = sp;
                    m_ok = 1; m_reason = R_OK;
                end
                n_reason[m_reason]++;
                if (m_ok) begin n_accept++; n_spell_ok[sp]++; end else n_reject++;
            end else if (m_bonus) begin
                m_mp[p] = sat(m_mp[p] + bonus_mp); n_bonus++;
            end
        end
    endtask

    // Compare every DUT output with the model.
    task automatic check_state(input string where);
        int p, s, a;
        if (mp0 !== m_mp[0][3:0] || mp1 !== m_mp[1][3:0])
            $fatal(1, "[%s] MP mismatch dut=%0d/%0d model=%0d/%0d", where, mp0, mp1, m_mp[0], m_mp[1]);
        for (s = 0; s < 10; s++) begin
            if (cd0[s*3 +: 3] !== m_cd[0][s][2:0] || cd1[s*3 +: 3] !== m_cd[1][s][2:0])
                $fatal(1, "[%s] cooldown mismatch spell %0d dut=%0d/%0d model=%0d/%0d", where, s,
                       cd0[s*3 +: 3], cd1[s*3 +: 3], m_cd[0][s], m_cd[1][s]);
            a = (m_cd[0][s] == 0) && (m_mp[0] >= T_COST[s] + extra_cost0);
            if (avail0[s] !== a[0]) $fatal(1, "[%s] avail0[%0d] dut=%0d model=%0d", where, s, avail0[s], a);
            a = (m_cd[1][s] == 0) && (m_mp[1] >= T_COST[s] + extra_cost1);
            if (avail1[s] !== a[0]) $fatal(1, "[%s] avail1[%0d] dut=%0d model=%0d", where, s, avail1[s], a);
        end
        if (any_avail !== {|avail1, |avail0}) $fatal(1, "[%s] any_avail mismatch", where);
        for (p = 0; p < 2; p++) begin
            if (cast_pending[p] !== m_pend[p][0]) $fatal(1, "[%s] cast_pending[%0d] mismatch", where, p);
            if (turn_used[p] !== m_used[p][0]) $fatal(1, "[%s] turn_used[%0d] mismatch", where, p);
        end
        if (protocol_error !== m_err[0]) $fatal(1, "[%s] protocol_error dut=%0d model=%0d", where, protocol_error, m_err);
        if (cast_ack !== m_ack[0]) $fatal(1, "[%s] cast_ack dut=%0d model=%0d", where, cast_ack, m_ack);
        if (cast_ok !== m_ok[0] || cast_reason !== m_reason[2:0])
            $fatal(1, "[%s] cast answer dut=%0d/%0d model=%0d/%0d", where, cast_ok, cast_reason, m_ok, m_reason);
    endtask

    // ---------------- deterministic random numbers (same on every simulator) ----
    int unsigned rng_state = 32'h1234_5678;
    function automatic int unsigned rnd(input int unsigned n);
        rng_state ^= rng_state << 13;
        rng_state ^= rng_state >> 17;
        rng_state ^= rng_state << 5;
        return rng_state % n;
    endfunction

    // ---------------- stimulus ----------------
    // One clock: drive the events, let the DUT clock them, idle the pulses, then
    // check. Between events `player` and `cast_spell` get random values to prove
    // the DUT ignores them when no event is present.
    task automatic step(input int gr, input int p, input int ts, input int cr,
                        input int sp, input int rv, input int rs, input string where);
        if (trait_rand) begin
            regen0 = (rnd(3) == 0) ? rnd(2) : 3; regen1 = (rnd(3) == 0) ? rnd(2) : 3;
            extra_cost0 = (rnd(3) == 0); extra_cost1 = (rnd(3) == 0); resolve_weak = (rnd(3) == 0);
        end
        if (trait_rand) begin bonus_req = (rnd(12) == 0) && (chaos || !(gr || ts || cr || rv)); bonus_mp = rnd(16); end
        m_bonus = bonus_req;
        game_reset = gr; player = p; turn_start = ts; cast_req = cr;
        cast_spell = sp; resolve = rv; resolve_success = rs;
        @(negedge clk);
        game_reset = 0; turn_start = 0; cast_req = 0; resolve = 0; bonus_req = 0;
        player = rnd(2); cast_spell = rnd(16); resolve_success = rnd(2);
        model_step(gr, p, ts, cr, sp, rv, rs);
        check_state(where);
    endtask

    task automatic idle(input int n);
        repeat (n) step(0, rnd(2), 0, 0, rnd(16), 0, rnd(2), "idle");
    endtask
    task automatic turn(input int p);
        step(0, p, 1, 0, rnd(16), 0, 0, "turn_start");
    endtask
    task automatic do_reset();
        step(1, rnd(2), 0, 0, 0, 0, 0, "game_reset");
    endtask
    task automatic resolve_cast(input int p, input int ok);
        step(0, p, 0, 0, rnd(16), 1, ok, "resolve");
    endtask
    // Request a cast and check the answer against an explicit expectation.
    task automatic cast(input int p, input int s, input int expect_reason, input string where);
        step(0, p, 0, 1, s, 0, 0, where);
        if (cast_ack !== 1'b1) $fatal(1, "[%s] no cast_ack", where);
        if (cast_reason !== expect_reason[2:0] || cast_ok !== (expect_reason == R_OK))
            $fatal(1, "[%s] player %0d spell %0d: reason %0d expected %0d", where, p, s, cast_reason, expect_reason);
        idle(1);
        if (cast_ack !== 1'b0) $fatal(1, "[%s] cast_ack must be a one-clock pulse", where);
    endtask

    function automatic int mp_of(input int p); return p ? mp1 : mp0; endfunction
    function automatic int cd_of(input int p, input int s); return p ? cd1[s*3 +: 3] : cd0[s*3 +: 3]; endfunction

    // Fill player p's MP to the maximum with idle turns; ends at the start of p's turn.
    task automatic fill_mp(input int p);
        int k;
        for (k = 0; k < 6; k++) begin turn(1 - p); turn(p); end
        if (mp_of(p) != M_MAX) $fatal(1, "fill_mp: MP %0d did not reach MAX %0d", mp_of(p), M_MAX);
    endtask

    int directed = 0;

    // ---------------- directed tests ----------------
    task automatic test_reset_state();
        int s, v;
        if (mp0 != M_START || mp1 != M_START) $fatal(1, "reset MP");
        if (cd0 !== 30'd0 || cd1 !== 30'd0) $fatal(1, "reset cooldowns");
        if (cast_pending !== 2'b00 || turn_used !== 2'b00 || protocol_error !== 1'b0 || cast_ack !== 1'b0)
            $fatal(1, "reset flags");
        for (s = 0; s < 10; s++) begin
            v = (T_COST[s] <= M_START);
            if (avail0[s] !== v[0] || avail1[s] !== v[0]) $fatal(1, "reset availability spell %0d", s);
        end
        directed++; $display("PASS reset state: MP=%0d/%0d, all cooldowns 0", mp0, mp1);
    endtask

    task automatic test_regen();
        int p, k, expect_mp, other_mp;
        for (p = 0; p < 2; p++) begin
            do_reset();
            expect_mp = M_START;
            for (k = 0; k < 6; k++) begin
                other_mp = mp_of(1 - p);
                turn(p);
                expect_mp = (expect_mp + 3 > M_MAX) ? M_MAX : expect_mp + 3;
                if (mp_of(p) != expect_mp) $fatal(1, "regen p%0d turn %0d: MP %0d expected %0d", p, k, mp_of(p), expect_mp);
                if (mp_of(1 - p) != other_mp) $fatal(1, "regen p%0d changed the other player's MP", p);
            end
        end
        directed++; $display("PASS regen: +3 MP at own turn start, capped at %0d, other player untouched", M_MAX);
    endtask

    // Accept is atomic: MP, cooldown, pending and turn_used all change on the ack edge.
    task automatic test_atomic_accept();
        int p, s, mp_before;
        for (p = 0; p < 2; p++) begin
            for (s = 0; s < 10; s++) if (T_COST[s] <= M_MAX) begin
                do_reset(); fill_mp(p);
                mp_before = mp_of(p);
                step(0, p, 0, 1, s, 0, 0, "atomic accept");
                if (!(cast_ack && cast_ok && cast_reason == R_OK)) $fatal(1, "accept p%0d s%0d", p, s);
                if (mp_of(p) != mp_before - T_COST[s]) $fatal(1, "MP not deducted on the ack edge");
                if (cd_of(p, s) != T_CD[s]) $fatal(1, "cooldown not started on the ack edge");
                if (!cast_pending[p] || !turn_used[p]) $fatal(1, "pending/turn_used not set on the ack edge");
                if (T_CD[s] > 0 && (p ? avail1[s] : avail0[s])) $fatal(1, "spell still shown available");
                // Repeated requests in the same turn never charge twice.
                cast(p, s, R_TURN_USED, "repeat same spell");
                cast(p, (s + 1) % 10, R_TURN_USED, "second spell same turn");
                resolve_cast(p, 1);
                cast(p, (s + 3) % 10, R_TURN_USED, "after resolve same turn");
            end
        end
        directed++; $display("PASS atomic accept: check + MP deduction + cooldown start on one edge, one cast per turn");
    endtask

    task automatic test_rejects();
        int s, found;
        // Not enough MP: right after reset the player has START_MP and no turn_start yet.
        do_reset();
        found = 0;
        for (s = 0; s < 10; s++) if (T_COST[s] > M_START) begin
            cast(0, s, R_NO_MP, "no MP");
            if (mp0 != M_START || cd0 !== 30'd0 || turn_used[0]) $fatal(1, "rejected cast changed state");
            found = 1;
        end
        if (!found) $display("NOTE no spell costs more than START_MP; NO_MP case covered by random test only");
        for (s = 10; s < 16; s++) cast(1, s, R_BAD_SPELL, "bad spell index");
        if (mp1 != M_START || turn_used[1]) $fatal(1, "bad spell changed state");
        directed++; $display("PASS rejects: not enough MP and invalid spell index leave all state unchanged");
    endtask

    // Rule: a spell with cooldown N cannot be cast during the caster's next N own
    // turns and can be cast again in the turn after that. Expectations come from
    // this rule and from the MP arithmetic, not from the reference model.
    task automatic test_cooldown_rule();
        int p, o, s, n, k, expect_mp, expect_cd, expect_reason, checked_n1;
        checked_n1 = 0;
        for (p = 0; p < 2; p++) begin
            o = 1 - p;
            for (s = 0; s < 10; s++) if (T_COST[s] <= M_MAX) begin
                n = T_CD[s];
                do_reset(); fill_mp(p);
                cast(p, s, R_OK, "cooldown: first cast");          // own turn T
                resolve_cast(p, 1);
                expect_mp = (M_MAX - T_COST[s] + T_GAIN[s] > M_MAX) ? M_MAX : M_MAX - T_COST[s] + T_GAIN[s];
                if (mp_of(p) != expect_mp) $fatal(1, "cooldown test MP after cast");
                if (cd_of(p, s) != n) $fatal(1, "cd output right after cast %0d expected %0d", cd_of(p, s), n);
                for (k = 1; k <= n + 1; k++) begin
                    turn(o);                                          // opponent's turn
                    expect_cd = (k == 1) ? n : n - (k - 1);
                    if (cd_of(p, s) != expect_cd) $fatal(1, "p%0d s%0d N=%0d opp turn %0d: cd %0d expected %0d", p, s, n, k, cd_of(p, s), expect_cd);
                    turn(p);                                          // own turn T+k
                    expect_mp = (expect_mp + 3 > M_MAX) ? M_MAX : expect_mp + 3;
                    if (mp_of(p) != expect_mp) $fatal(1, "cooldown test MP at T+%0d", k);
                    expect_cd = (n - k + 1 > 0) ? n - k + 1 : 0;
                    if (cd_of(p, s) != expect_cd) $fatal(1, "p%0d s%0d N=%0d own turn T+%0d: cd %0d expected %0d", p, s, n, k, cd_of(p, s), expect_cd);
                    // The opponent never casts here, so its cooldowns must stay 0.
                    if ((o ? cd1 : cd0) !== 30'd0) $fatal(1, "p%0d s%0d: opponent cooldowns changed", p, s);
                    if (k <= n) expect_reason = R_COOLDOWN;
                    else expect_reason = (expect_mp >= T_COST[s]) ? R_OK : R_NO_MP;
                    cast(p, s, expect_reason, "cooldown: retry");
                    if (expect_reason == R_OK) resolve_cast(p, 0);
                end
                if (n == 1) checked_n1++;
            end
        end
        if (checked_n1 == 0) $display("NOTE no spell has cooldown 1 in the current table");
        directed++; $display("PASS cooldown rule: cooldown N blocks exactly the caster's next N own turns (both players, all spells; %0d cooldown-1 cases)", checked_n1);
    endtask

    task automatic test_no_refund();
        int p, s, mp_before, best;
        // most expensive castable spell, so a refund would be visible
        best = -1;
        for (s = 0; s < 10; s++) if (T_COST[s] <= M_MAX && T_COST[s] > 0 && (best < 0 || T_COST[s] > T_COST[best])) best = s;
        if (best < 0) $display("NOTE all spells are free; no-refund test skipped");
        else for (p = 0; p < 2; p++) begin
            // failed resolve
            do_reset(); fill_mp(p);
            mp_before = mp_of(p);
            cast(p, best, R_OK, "no refund: cast");
            resolve_cast(p, 0);
            if (mp_of(p) != mp_before - T_COST[best]) $fatal(1, "failed cast refunded MP");
            if (cd_of(p, best) != T_CD[best]) $fatal(1, "failed cast cleared the cooldown");
            if (cast_pending[p]) $fatal(1, "resolve did not clear pending");
            // timeout: no resolve at all, the next turn_start drops the cast
            do_reset(); fill_mp(p);
            cast(p, best, R_OK, "timeout: cast");
            turn(1 - p);
            if (cast_pending !== 2'b00 || protocol_error) $fatal(1, "timeout: pending not dropped cleanly");
            if (mp_of(p) != mp_before - T_COST[best]) $fatal(1, "timeout refunded MP");
        end
        if (best >= 0) begin directed++; $display("PASS no refund: failed or timed-out casts keep the MP cost and the cooldown"); end
    endtask

    // Reset, then give player p turn pairs until MP >= need; returns that MP.
    task automatic reset_with_mp(input int p, input int need, output int base);
        int k;
        do_reset();
        base = M_START;
        for (k = 0; k < 6 && base < need; k++) begin
            turn(1 - p); turn(p);
            base = (base + 3 > M_MAX) ? M_MAX : base + 3;
        end
        if (mp_of(p) != base) $fatal(1, "reset_with_mp: MP %0d expected %0d", mp_of(p), base);
    endtask

    task automatic test_gather();
        int p, s, g, base, expect_mp;
        g = -1;
        for (s = 0; s < 10; s++) if (T_GAIN[s] > 0 && T_COST[s] <= M_MAX && g < 0) g = s;
        if (g < 0) $display("NOTE no mana-gathering spell in the table; gather test skipped");
        else for (p = 0; p < 2; p++) begin
            // lowest reachable MP that can pay for the spell
            reset_with_mp(p, T_COST[g], base);
            cast(p, g, R_OK, "gather");
            resolve_cast(p, 1);
            expect_mp = base - T_COST[g] + T_GAIN[g];
            if (expect_mp > M_MAX) expect_mp = M_MAX;
            if (mp_of(p) != expect_mp) $fatal(1, "gather gain: MP %0d expected %0d", mp_of(p), expect_mp);
            // gain capped at MAX_MP
            do_reset(); fill_mp(p);
            cast(p, g, R_OK, "gather at max");
            resolve_cast(p, 1);
            expect_mp = M_MAX - T_COST[g] + T_GAIN[g];
            if (expect_mp > M_MAX) expect_mp = M_MAX;
            if (mp_of(p) != expect_mp) $fatal(1, "gather cap: MP %0d expected %0d", mp_of(p), expect_mp);
            // failed gather gives nothing
            reset_with_mp(p, T_COST[g], base);
            cast(p, g, R_OK, "failed gather");
            resolve_cast(p, 0);
            if (mp_of(p) != base - T_COST[g]) $fatal(1, "failed gather still gave MP");
            // the gain is applied once only
            resolve_cast(p, 1);
            if (mp_of(p) != base - T_COST[g] || !protocol_error) $fatal(1, "second resolve must do nothing and flag an error");
        end
        if (g >= 0) begin directed++; $display("PASS mana gathering: +%0d MP on success only, capped at %0d, applied once", T_GAIN[g], M_MAX); end
    endtask

    // MP boundary: a spell is accepted with MP exactly equal to its cost and
    // rejected with one MP less. The MP value is reached by a short replayable
    // sequence: k turn pairs, then optionally spending spell t and one more turn pair.
    task automatic test_mp_boundary();
        int s, target, k, t, m0, m1, found, n_exact, n_below, j;
        n_exact = 0; n_below = 0;
        for (s = 0; s < 10; s++) if (T_COST[s] >= 1 && T_COST[s] <= M_MAX) begin
            for (target = T_COST[s] - 1; target <= T_COST[s]; target++) begin
                found = 0;
                for (k = 0; k < 4; k++) for (t = -1; t < 10; t++) if (!found && t != s) begin
                    m0 = (M_START + 3 * k > M_MAX) ? M_MAX : M_START + 3 * k;
                    if (t < 0) m1 = m0;
                    else if (T_COST[t] > m0) m1 = -1;
                    else m1 = (m0 - T_COST[t] + 3 > M_MAX) ? M_MAX : m0 - T_COST[t] + 3;
                    if (m1 == target) begin
                        found = 1;
                        do_reset();
                        for (j = 0; j < k; j++) begin turn(1); turn(0); end
                        if (t >= 0) begin cast(0, t, R_OK, "boundary: spend"); turn(1); turn(0); end
                        if (mp0 != target) $fatal(1, "boundary setup reached MP %0d not %0d", mp0, target);
                        cast(0, s, (target >= T_COST[s]) ? R_OK : R_NO_MP, "MP boundary");
                        if (target >= T_COST[s]) begin
                            if (mp0 != 0) $fatal(1, "MP equal to cost must leave 0");
                            n_exact++;
                        end else n_below++;
                    end
                end
            end
        end
        if (n_exact == 0 || n_below == 0) $fatal(1, "MP boundary: no reachable case (exact %0d, below %0d)", n_exact, n_below);
        directed++; $display("PASS MP boundary: MP == cost accepted (%0d cases), MP == cost-1 rejected (%0d cases)", n_exact, n_below);
    endtask

    task automatic test_collisions();
        do_reset(); fill_mp(0);
        // cast_req together with turn_start: acknowledged, rejected BUSY, error flagged
        step(0, 0, 1, 1, 0, 0, 0, "turn_start+cast_req");
        if (!cast_ack || cast_ok || cast_reason != R_BUSY || !protocol_error) $fatal(1, "collision turn_start+cast_req");
        do_reset();
        if (protocol_error) $fatal(1, "game_reset must clear protocol_error");
        // cast_req together with resolve
        cast(0, 0, (T_COST[0] <= M_START) ? R_OK : R_NO_MP, "setup");
        step(0, 0, 0, 1, 1, 1, 1, "resolve+cast_req");
        if (!cast_ack || cast_reason != R_BUSY || !protocol_error) $fatal(1, "collision resolve+cast_req");
        // cast_req together with game_reset
        step(1, 1, 0, 1, 0, 0, 0, "game_reset+cast_req");
        if (!cast_ack || cast_reason != R_BUSY || !protocol_error) $fatal(1, "collision game_reset+cast_req");
        do_reset();
        // resolve with nothing pending
        resolve_cast(1, 1);
        if (!protocol_error || mp1 != M_START) $fatal(1, "stray resolve");
        do_reset();
        directed++; $display("PASS collisions: colliding cast_req is still acknowledged (BUSY), protocol_error set, game_reset clears it");
    endtask

    task automatic test_resets();
        int s, pick;
        do_reset(); fill_mp(1);
        pick = -1;
        for (s = 9; s >= 0; s--) if (T_COST[s] <= M_MAX && T_CD[s] > 0) pick = s;
        if (pick >= 0) cast(1, pick, R_OK, "pre-reset cast");
        do_reset();
        if (mp0 != M_START || mp1 != M_START || cd0 !== 0 || cd1 !== 0 || turn_used || cast_pending) $fatal(1, "game_reset");
        fill_mp(0);
        cast(0, 0, R_OK, "pre-rst cast");
        rst = 1; repeat (3) @(negedge clk); rst = 0;
        model_init(); m_err = 0; m_ok = 0; m_reason = 0; m_ack = 0;
        check_state("after rst");
        directed++; $display("PASS resets: game_reset and rst restore START_MP, clear cooldowns and flags");
    endtask

    task automatic test_info_port();
        int s;
        for (s = 10; s < 16; s++) begin
            info_spell = s; #1;
            if (info_cost !== 4'd15 || info_cooldown !== 3'd0 || info_gain !== 4'd0) $fatal(1, "info port for invalid spell %0d", s);
        end
        directed++; $display("PASS info port");
    endtask

    // Spell traits: Chill / Recoil regen, Static extra cost, weak mana gathering.
    task automatic test_traits();
        int base, s, g, mp_was, k, s1, s2, found;
        do_reset(); turn(0); turn(1);
        regen0 = 1; mp_was = mp0; turn(0);
        if (mp0 != mp_was + 1) $fatal(1, "traits: regen0=1 must give +1 MP (%0d -> %0d)", mp_was, mp0);
        turn(1); regen0 = 0; mp_was = mp0; turn(0);
        if (mp0 != mp_was) $fatal(1, "traits: regen0=0 must give no MP");
        regen0 = 3; turn(1);
        // extra cost: find an MP level with one spell costing exactly MP (rejected with +1) and
        // one costing MP-1 (accepted, MP-1+1 deducted)
        found = 0;
        for (k = 0; k < 3 && !found; k++) begin
            reset_with_mp(0, M_START + 3 * k, base);
            s1 = -1; s2 = -1;
            for (s = 0; s < 10; s++) begin
                if (T_COST[s] == base) s1 = s;
                if (T_COST[s] == base - 1) s2 = s;
            end
            found = (s1 >= 0 && s2 >= 0);
        end
        if (!found) $fatal(1, "traits: no spell pair for the extra-cost test in this spell table");
        extra_cost0 = 1; #1;
        if (avail0[s1] !== 1'b0 || avail0[s2] !== 1'b1) $fatal(1, "traits: avail must include the extra cost");
        cast(0, s1, R_NO_MP, "traits extra cost: MP == cost rejected");
        mp_was = mp0; cast(0, s2, R_OK, "traits extra cost: MP == cost+1 accepted");
        if (mp0 != mp_was - T_COST[s2] - 1) $fatal(1, "traits: extra cost must be deducted (%0d -> %0d)", mp_was, mp0);
        extra_cost0 = 0;
        // weak mana gathering: gain / 4
        g = -1; for (s = 0; s < 10; s++) if (T_GAIN[s] > 0 && T_COST[s] <= M_MAX) g = s;
        if (g >= 0) begin
            reset_with_mp(1, T_COST[g], base);
            cast(1, g, R_OK, "traits weak gather cast");
            mp_was = mp1; resolve_weak = 1; resolve_cast(1, 1); resolve_weak = 0;
            if (mp1 != sat(mp_was + (T_GAIN[g] >> 2))) $fatal(1, "traits: weak gather must add gain/4 (%0d -> %0d)", mp_was, mp1);
        end
        // mana potion: bonus_req adds bonus_mp to `player`, capped
        do_reset(); turn(0);
        mp_was = mp0; bonus_mp = 5; bonus_req = 1; step(0, 0, 0, 0, 0, 0, 0, "traits bonus"); bonus_req = 0;
        if (mp0 != sat(mp_was + 5) || mp1 != M_START) $fatal(1, "traits: bonus_req must add bonus_mp to the player (%0d -> %0d)", mp_was, mp0);
        fill_mp(1); bonus_req = 1; step(0, 1, 0, 0, 0, 0, 0, "traits bonus cap"); bonus_req = 0;
        if (mp1 != M_MAX) $fatal(1, "traits: bonus must be capped at MAX_MP");
        directed++; $display("PASS traits: regen0/1 replace the +3 (Chill/Recoil), extra cost in check, deduction and avail (Static), weak gather = gain/4, bonus MP (potion)");
    endtask

    // ---------------- random stress ----------------
    // Legal game: alternating turns, at most one request per turn usually, random
    // spells (often unaffordable or cooling down), random success, sometimes no
    // resolve (timeout), occasional restart.
    task automatic random_game(input int turns);
        int t, cur, s, k;
        do_reset(); cur = 0;
        for (t = 0; t < turns; t++) begin
            turn(cur); idle(rnd(3));
            if (rnd(10) < 8) begin
                s = (rnd(8) == 0) ? rnd(16) : rnd(10);
                step(0, cur, 0, 1, s, 0, 0, "game cast");
                if (cast_ok && rnd(8) != 0) begin idle(rnd(4)); resolve_cast(cur, rnd(4) != 0); end
                if (rnd(6) == 0) step(0, cur, 0, 1, rnd(10), 0, 0, "game repeat cast");
            end
            if (mp0 > M_MAX || mp1 > M_MAX) $fatal(1, "MP above MAX_MP");
            if (protocol_error) $fatal(1, "legal game raised protocol_error");
            cur = 1 - cur;
            if (rnd(300) == 0) begin do_reset(); cur = 0; end
        end
    endtask

    // Chaos: any combination of pulses on any clock.
    task automatic random_chaos(input int cycles);
        int c, gr, ts, cr, rv;
        chaos = 1;
        for (c = 0; c < cycles; c++) begin
            gr = (rnd(200) == 0);
            ts = (rnd(6) == 0); cr = (rnd(3) == 0); rv = (rnd(5) == 0);
            step(gr, rnd(2), ts, cr, rnd(16), rv, rnd(2), "chaos");
            if (mp0 > M_MAX || mp1 > M_MAX) $fatal(1, "MP above MAX_MP");
            if (rnd(2000) == 0) begin
                rst = 1; @(negedge clk); rst = 0;
                model_init(); m_err = 0; m_ok = 0; m_reason = 0; m_ack = 0;
                check_state("chaos rst");
            end
        end
    endtask

    int s, r, game_turns, chaos_cycles;
    initial begin
        for (r = 0; r < 6; r++) n_reason[r] = 0;
        for (s = 0; s < 10; s++) n_spell_ok[s] = 0;
        if (!$value$plusargs("TURNS=%d", game_turns)) game_turns = 20000;
        if (!$value$plusargs("CHAOS=%d", chaos_cycles)) chaos_cycles = 50000;
        M_MAX = dut.MAX_MP; M_START = dut.START_MP; M_REGEN = dut.REGEN_MP;
        for (s = 0; s < 10; s++) begin
            info_spell = s; #1;
            T_COST[s] = info_cost; T_CD[s] = info_cooldown; T_GAIN[s] = info_gain;
            $display("spell %0d: cost %0d cooldown %0d gain %0d", s, T_COST[s], T_CD[s], T_GAIN[s]);
        end
        if (M_REGEN != 3) $fatal(1, "proposal requires REGEN_MP = 3");
        model_init(); m_err = 0; m_ok = 0; m_reason = 0; m_ack = 0;
        repeat (3) @(negedge clk);
        rst = 0;
        check_state("after power-on reset");

        test_reset_state();
        test_regen();
        test_atomic_accept();
        test_rejects();
        test_cooldown_rule();
        test_no_refund();
        test_gather();
        test_mp_boundary();
        test_collisions();
        test_resets();
        test_info_port();
        test_traits();

        // reset the counters so the coverage check below is about random tests only
        n_accept = 0; n_reject = 0; n_gain = 0; n_regen_cap = 0; n_collide = 0;
        for (r = 0; r < 6; r++) n_reason[r] = 0;
        for (s = 0; s < 10; s++) n_spell_ok[s] = 0;
        random_game(game_turns / 2);
        trait_rand = 1;
        random_game(game_turns - game_turns / 2);
        $display("PASS random legal game: %0d turns, accepted %0d, rejected %0d, gathers %0d, regen capped %0d",
                 game_turns, n_accept, n_reject, n_gain, n_regen_cap);
        random_chaos(chaos_cycles);
        $display("PASS random chaos: %0d clocks, collisions %0d", chaos_cycles, n_collide);
        for (r = 0; r < 6; r++) if (n_reason[r] == 0) $fatal(1, "coverage: reason %0d never produced", r);
        for (s = 0; s < 10; s++) if (T_COST[s] <= M_MAX && n_spell_ok[s] == 0) $fatal(1, "coverage: spell %0d never accepted", s);
        if (n_gain == 0 || n_regen_cap == 0) $fatal(1, "coverage: gather or MP cap never exercised");
        if (n_weak_gain == 0 || n_extra_reject == 0 || n_low_regen == 0 || n_bonus == 0) $fatal(1, "coverage: a spell trait input was never exercised");
        $display("traits: weak gathers %0d, rejects caused by the extra cost %0d, reduced regens %0d", n_weak_gain, n_extra_reject, n_low_regen);
        $display("reasons: OK=%0d BAD_SPELL=%0d NO_MP=%0d COOLDOWN=%0d TURN_USED=%0d BUSY=%0d",
                 n_reason[0], n_reason[1], n_reason[2], n_reason[3], n_reason[4], n_reason[5]);
        $display("PASS tb_mp_cooldown directed=%0d game_turns=%0d chaos_cycles=%0d", directed, game_turns, chaos_cycles);
        $finish;
    end
endmodule
