`timescale 1ns/1ps
// defence_ctrl + def_anim against the bit-exact model training/defence_model.py.
// test_vectors/defence (defence_vectors.py): a 30,000-tick game played by a bot - every monster,
// all spells, unknown runes, missed casts, input while not ready, Protego before a breach,
// breaches, boss entrance, snakes and their second wave, Expelliarmus on the shielded boss,
// curses blocked/reflected/taken, game over and restart.
// v12: the three levels (Easy cleared and retried, Hard cleared, Boss Battle won, Boss Battle lost), the
// level choice (game held in reset, started again), both one-time items (Freeze, Destroy all) in every
// level, and the pause input (settings open: no tick while it is held, the game goes on afterwards).
// After every tick the whole display snapshot (8 slots, lives, score, boss, curse, spell
// animation, message, cutscene) must equal the model's; the BCD score must match the binary one.
// Also checked: the snapshot only changes when a tick or a cast has been fully processed
// (refresh consistency), and the cutscene handshake (req held until done, done one tick long).
// Plusargs: ROOT=<project folder>.
module tb_defence_ctrl;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1, active = 0, rec_done = 0, restart = 0, item_frz = 0, item_boom = 0, pause = 0; reg [3:0] rec_digit = 0;
    reg [1:0] stage = 2'd1; wire [1:0] items_left; wire d_frz, d_won; wire [4:0] d_boom; wire [3:0] d_goal;
    wire tick, restart_now, cut_req, cut_done, ready, over_now;
    wire [1:0] cut_id, cut; wire [7:0] cut_t;
    wire [319:0] d_slots; wire [2:0] d_hearts; wire [16:0] d_score; wire [19:0] d_score_bcd;
    wire [3:0] d_kills, d_level, d_boss_hp, d_shf, d_sp, d_msg_sp; wire d_boss, d_dark, d_shielded, d_over, d_ready;
    wire [7:0] d_prot; wire [4:0] d_hurt, d_msg; wire [1:0] d_kind, d_curse; wire [5:0] d_sp_t;
    wire [9:0] d_px, d_py, d_cx, d_cy; wire [8:0] d_curse_t; wire [2:0] d_msg_mon; wire [6:0] d_msg_v;
    defence_ctrl #(.TICK_CYCLES(200)) dut(.clk(clk), .rst(rst), .active(active), .rec_done(rec_done),
        .rec_digit(rec_digit), .restart(restart), .item_frz(item_frz), .item_boom(item_boom), .items_left(items_left),
        .stage(stage), .pause(pause), .tick_out(tick), .restart_now(restart_now), .cut_req(cut_req),
        .cut_id(cut_id), .cut_done(cut_done), .ready(ready), .over_now(over_now),
        .d_slots(d_slots), .d_hearts(d_hearts), .d_score(d_score), .d_score_bcd(d_score_bcd), .d_kills(d_kills),
        .d_level(d_level), .d_boss(d_boss), .d_boss_hp(d_boss_hp), .d_dark(d_dark), .d_shielded(d_shielded),
        .d_shf(d_shf), .d_prot(d_prot), .d_hurt(d_hurt), .d_kind(d_kind), .d_sp(d_sp), .d_sp_t(d_sp_t),
        .d_px(d_px), .d_py(d_py), .d_curse(d_curse), .d_curse_t(d_curse_t), .d_cx(d_cx), .d_cy(d_cy),
        .d_msg(d_msg), .d_msg_sp(d_msg_sp), .d_msg_mon(d_msg_mon), .d_msg_v(d_msg_v), .d_over(d_over),
        .d_ready(d_ready), .d_frz(d_frz), .d_boom(d_boom), .d_won(d_won), .d_goal(d_goal));
    def_anim anim(.clk(clk), .rst(rst || !active || restart_now), .tick(tick), .req(cut_req), .req_id(cut_id),
        .cut(cut), .cut_t(cut_t), .done(cut_done));

    localparam BITS = 477, MAXT = 60000, MAXE = 4096;
    reg [BITS-1:0] expect_mem [0:MAXT-1];
    reg [31:0] events [0:MAXE-1];
    wire [BITS-1:0] actual = {d_goal, d_won, d_boom, d_frz, cut_t, cut, d_ready, d_over, d_msg_v, d_msg_mon, d_msg_sp, d_msg, d_cy, d_cx,
        d_curse_t, d_curse, d_py, d_px, d_sp_t, d_sp, d_kind, d_hurt, d_prot, d_shf, d_shielded, d_dark,
        d_boss_hp, d_boss, d_level, d_kills, d_score, d_hearts, d_slots};
    string root;
    integer n_ticks = 0, n_events = 0, e = 0, t, f, b, casts = 0, restarts = 0, cuts = 0, req_hold = 0;
    integer items = 0, levels = 0, pauses = 0, wins = 0, losses = 0;
    reg [BITS-1:0] diff;

    function [19:0] to_bcd(input [16:0] v);
        integer q;
        begin q = v; to_bcd = 0; for (b = 0; b < 5; b = b + 1) begin to_bcd[4*b +: 4] = q % 10; q = q / 10; end end
    endfunction
    function [8*12-1:0] field_name(input integer bit_index);
        begin
            if (bit_index < 320) field_name = "slots";
            else if (bit_index < 323) field_name = "hearts"; else if (bit_index < 340) field_name = "score";
            else if (bit_index < 360) field_name = "kills/level"; else if (bit_index < 375) field_name = "boss/shield";
            else if (bit_index < 388) field_name = "prot/hurt"; else if (bit_index < 432) field_name = "spell/curse";
            else if (bit_index < 455) field_name = "message"; else if (bit_index < 466) field_name = "ready/over/cut";
            else field_name = "items/won/goal";
        end
    endfunction

    // refresh consistency: the snapshot only changes in the clock after F_SNAP (fsm 8)
    wire [455:0] snap = actual[455:0];
    reg [455:0] prev_snap; reg past_snap = 0;
    always @(posedge clk) begin
        if (!rst && active && snap !== prev_snap && !past_snap && $time > 200)
            $fatal(1, "display snapshot changed outside F_SNAP");
        prev_snap <= snap;
        past_snap <= (dut.fsm == 4'd8) || rst || !active;
    end
    // handshake: req stays up until done; done lasts one clock and only comes with a tick
    always @(posedge clk) if (!rst && active) begin
        if (cut_done && !tick) $fatal(1, "def_anim done without a tick");
        if (cut_done) cuts = cuts + 1;
        if (cut != 0 && !cut_req && !cut_done) $fatal(1, "cutscene running without a request");
    end

    initial begin
        if (!$value$plusargs("ROOT=%s", root)) root = "..";
        for (f = 0; f < MAXE; f = f + 1) events[f] = 32'hffffffff;
        $readmemh({root, "/test_vectors/defence/expect.mem"}, expect_mem);
        $readmemh({root, "/test_vectors/defence/events.mem"}, events);
        while (n_events < MAXE && events[n_events] !== 32'hffffffff) n_events = n_events + 1;
        while (n_ticks < MAXT && expect_mem[n_ticks][0] !== 1'bx) n_ticks = n_ticks + 1;
        if (n_ticks == 0) $fatal(1, "no vectors in %s/test_vectors/defence", root);
        repeat (5) @(negedge clk); rst = 0; active = 1;
        wait (dut.fsm == 4'd0);
        for (t = 0; t < n_ticks; t = t + 1) begin
            // events before this tick (between ticks, as in the model)
            while (e < n_events && events[e][31:8] == t) begin
                @(negedge clk);
                case (events[e][7:4])
                    4'd1: begin rec_done = 1; rec_digit = events[e][3:0]; casts = casts + 1; end
                    4'd2: begin restart = 1; restarts = restarts + 1; end
                    4'd3: begin item_frz = 1; items = items + 1; end
                    4'd4: begin item_boom = 1; items = items + 1; end
                    default: begin                          // choose a level: held in reset, started again
                        active = 0; stage = events[e][1:0]; levels = levels + 1;
                        repeat (3) @(negedge clk); active = 1;
                    end
                endcase
                @(negedge clk); rec_done = 0; restart = 0; item_frz = 0; item_boom = 0;
                repeat (2) @(negedge clk);
                wait (dut.fsm == 4'd0 && !dut.cast_pend && !(dut.ready && (dut.frz_pend || dut.boom_pend)));
                e = e + 1;
            end
            if (tick) $fatal(1, "an event overlapped a tick");
            if (t % 997 == 500) begin                       // settings opened for a while: no tick at all
                @(negedge clk); pause = 1; repeat (3) @(negedge clk);
                repeat (1000) begin @(negedge clk); if (tick) $fatal(1, "tick while paused"); end
                pause = 0; pauses = pauses + 1;
            end
            @(posedge tick); @(negedge clk);
            if (dut.fsm == 4'd0) @(negedge clk);              // the tick is taken in F_IDLE
            wait (dut.fsm == 4'd0);
            repeat (24) @(negedge clk);                       // BCD conversion settles
            if (actual !== expect_mem[t]) begin
                diff = actual ^ expect_mem[t];
                for (b = 0; b < BITS; b = b + 1) if (diff[b]) begin
                    $display("tick %0d: first difference at bit %0d (%0s)", t, b, field_name(b));
                    b = BITS;
                end
                $display("  got      %h", actual);
                $display("  expected %h", expect_mem[t]);
                $fatal(1, "defence_ctrl differs from defence_model at tick %0d", t);
            end
            if (d_score_bcd !== to_bcd(d_score)) $fatal(1, "tick %0d: BCD score %h for %0d", t, d_score_bcd, d_score);
            if (t > 0 && d_over && !expect_mem[t-1][454]) begin if (d_won) wins = wins + 1; else losses = losses + 1; end
        end
        if (wins < 4 || losses < 1 || items < 8 || levels < 2 || pauses < 5)
            $fatal(1, "coverage: %0d wins, %0d losses, %0d items, %0d level choices, %0d pauses", wins, losses, items, levels, pauses);
        $display("PASS tb_defence_ctrl %0d ticks, %0d casts, %0d restarts, %0d cutscenes, %0d items, %0d level choices, %0d wins / %0d losses, %0d pauses match defence_model",
                 n_ticks, casts, restarts, cuts, items, levels, wins, losses, pauses);
        $finish;
    end
endmodule
