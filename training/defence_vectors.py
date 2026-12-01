"""Test vectors for sim/tb_defence_ctrl.sv: a scripted game played by a simple bot against
defence_model.Defence, with the expected display state after every tick.

  python defence_vectors.py --out ../test_vectors/defence

events.mem: one line per event {tick[23:0], kind[3:0], digit[3:0]} (kind 1 = recognised digit,
            2 = restart, 3 = Freeze item, 4 = Destroy-all item, 5 = choose level `digit` (the game is held
            in reset and started again, as on the level select screen)), applied before that tick.
v12: the game goes through the three levels (Easy cleared, retried once; Hard cleared; Boss Battle won;
     Boss Battle lost by an idle player), with both one-time items used in every level.
expect.mem: one line per tick, the packed display state (vga_reference.DEF_FIELDS order,
            d_score binary here) after the tick.
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import defence_model as dm  # noqa: E402

TB_FIELDS = [("d_slots", 320), ("d_hearts", 3), ("d_score", 17), ("d_kills", 4), ("d_level", 4), ("d_boss", 1),
             ("d_boss_hp", 4), ("d_dark", 1), ("d_shielded", 1), ("d_shf", 4), ("d_prot", 8), ("d_hurt", 5),
             ("d_kind", 2), ("d_sp", 4), ("d_sp_t", 6), ("d_px", 10), ("d_py", 10), ("d_curse", 2), ("d_curse_t", 9),
             ("d_cx", 10), ("d_cy", 10), ("d_msg", 5), ("d_msg_sp", 4), ("d_msg_mon", 3), ("d_msg_v", 7),
             ("d_over", 1), ("d_ready", 1), ("d_cut", 2), ("d_cut_t", 8), ("d_frz", 1), ("d_boom", 5),
             ("d_won", 1), ("d_goal", 4)]
TB_BITS = sum(w for _, w in TB_FIELDS)
SLOT_FIELDS = [("act", 1), ("typ", 3), ("x", 10), ("y", 10), ("hp", 4), ("st", 2), ("t", 5), ("fx", 4), ("flip", 1)]


def pack(s):
    v, pos = 0, 0
    for key, w in TB_FIELDS:
        val = s[key]
        if key == "d_slots":
            val = 0
            for i, sl in enumerate(s[key]):
                p = 40 * i
                for k2, w2 in SLOT_FIELDS:
                    val |= (sl[k2] & ((1 << w2) - 1)) << p
                    p += w2
        v |= (val & ((1 << w) - 1)) << pos
        pos += w
    return v


def bot_choice(g, rng, mode):
    """The digit a player would draw now (or None)."""
    if mode == "idle":
        return None
    if g.curse_st == 1 and g.curse_t > 40:
        return 0
    r = rng.random()
    if r < 0.06:
        return rng.choice([4, 5, 6])              # a rune that is not a defence spell
    if r < 0.10:
        return rng.choice([1, 2, 3, 7, 8, 9])     # a random (often missing) spell
    if r < 0.13:
        return 0
    best = None
    for i, s in enumerate(g.slots):
        if s.act and s.st != dm.S_DYING:
            b = g.sy(i) + 2 * dm.H[s.typ]
            if best is None or b > best[0]:
                if s.typ == dm.T_BOSS and g.shielded() and r > 0.2:
                    continue
                best = (b, dm.WEAK[s.typ])
    return best[1] if best else None


def script(seed=7):
    import random
    rng = random.Random(seed)
    # (level, how the bot plays, ticks allowed): it must end (won or lost) within the allowance
    plan = [(1, "play"), (1, "play"), (2, "play"), (3, "play"), (3, "idle")]
    g = dm.Defence(plan[0][0])
    events, states = [], []
    n, last, seg, seg_start, items_at = 0, -999, 0, 0, None
    results = []
    while n < 60000:
        restart = False
        stage, mode = plan[seg]
        if items_at is None:
            items_at = (seg_start + rng.randint(400, 1200), seg_start + rng.randint(1300, 2600))
        if g.over:
            if n - last > 90:
                results.append((stage, "won" if g.won else "lost", n - seg_start))
                seg += 1
                if seg == len(plan):
                    break
                last, seg_start, items_at = n, n, None
                if plan[seg][0] == stage:                    # the same level again: restart (BTNC)
                    events.append((n, 2, 0))
                    restart = True
                else:                                        # back to the level select, next level
                    events.append((n, 5, plan[seg][0]))
                    g = dm.Defence(plan[seg][0])
                stage, mode = plan[seg]
        elif n == items_at[0] or (n > items_at[0] and g.frz_pend == 0 and g.frz_left and n == items_at[0] + 1):
            events.append((n, 3, 0))
            g.item(dm.ITEM_FREEZE)
        elif n == items_at[1]:
            events.append((n, 4, 0))
            g.item(dm.ITEM_BOOM)
        elif mode == "play" and g.curse_st == 1 and not g.prot_t and n - last >= 60 and g.curse_t > 30 and \
                (g.tick_n >> 9) % 3 != 0:
            events.append((n, 1, 0))                         # block the curse (reflects it)
            g.cast(0)
            last = n
        elif mode == "play" and n - last >= 90 and not g.prot_t and rng.random() < 0.3 and any(
                s.act and s.st != dm.S_DYING and s.typ != dm.T_BOSS and g.sy(i) + 2 * dm.H[s.typ] > 396
                for i, s in enumerate(g.slots)):
            events.append((n, 1, 0))                         # Protego just before a breach
            g.cast(0)
            last = n
        elif mode == "play" and n - last >= rng.choice([70, 100, 130, 170]):
            d = bot_choice(g, rng, mode)
            if d is not None and g.slots[dm.BOSS_SLOT].act and g.shielded() and rng.random() < 0.15:
                d = 7                                        # Expelliarmus at the shielded boss
            if d is not None:
                events.append((n, 1, d))
                g.cast(d)
                last = n
        if rng.random() < 0.002 and not g.ready() and not g.over:
            events.append((n, 1, rng.choice([1, 2, 7])))     # input while not ready: ignored
            g.cast(events[-1][2])
        g.tick(restart=restart)
        states.append(g.state())
        n += 1
    return events, states, results


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    ev, st, res = script()
    with open(os.path.join(a.out, "events.mem"), "w", newline="\n") as f:
        f.write("".join(f"{(t << 8) | (k << 4) | d:08x}\n" for t, k, d in ev))
    with open(os.path.join(a.out, "expect.mem"), "w", newline="\n") as f:
        f.write("".join(f"{pack(s):0{(TB_BITS + 3) // 4}x}\n" for s in st))
    print(f"{len(ev)} events, {len(st)} ticks, {TB_BITS} bits per state; levels played: {res}")
