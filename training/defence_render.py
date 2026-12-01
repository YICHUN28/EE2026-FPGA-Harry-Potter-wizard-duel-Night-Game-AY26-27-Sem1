"""Bit-exact model of the Dark Arts Defence screen (screen 3 of rtl/vga_display.v).

render_defence(s, art) returns the 480x640 12-bit frame for a display state s (the inputs of
vga_display sampled at line 500), using exactly the integer arithmetic of the RTL pipeline.
defence_ops(s) is the text the painter writes into the 40x30 character map.
Layer order (back to front):
  castle-over-the-lake background (rippling lake) -> dark tint (boss) -> lightning flash
  -> defender (P1 art at 3/4 size) -> monsters (two sprite layers, so overlapping monsters are
  both drawn correctly) -> boss shield / Protego bubble -> spell effect -> dark curse orb
  -> Patronum wave -> interface panels, rune badges, HP pips, boss HP bar, rune preview
  -> damage vignette -> text (painter text, rune digits on the badges, banner in x4 letters)
"""
import numpy as np

from defence_model import (W, H, BASE, WEAK, MAXHP, T_DOG, T_BOSS, S_FLASH, S_DYING, FX_STRUCK, FX_SMOKE, K_PROJ,
                           K_FIZZLE, CUT_NONE, CUT_START, CUT_BOSS, CUT_WIN, WAND, DEF_CENTRE, BOSS_SLOT, MON_NAMES,
                           SPELL_NAMES, DM_START, DM_HIT, DM_KILL, DM_MISS, DM_UNKNOWN, DM_PROTEGO, DM_BLOCK,
                           DM_BREACH, DM_DARK, DM_BOSS, DM_SNAKES, DM_SHIELDED, DM_CURSE, DM_CURSED, DM_REFLECT,
                           DM_BOSSHIT, DM_PHASE2, DM_WIN, DM_OVER, DM_LEVEL, DM_FREEZE, DM_BOOM, DM_CLEARED)

# ---------------------------------------------------------------- layout and colours
PLAY_Y1 = 416                    # playfield y < 416, bottom panel below
DEF_X0, DEF_Y0 = 278, 280        # defender (P1 art at 3/4: 84x132), feet on y 412
DEF_CLIP = 412
PREVIEW = (542, 326)             # rune preview: 28x28 cells of 3 px, 2 px frame around
BOSS_BAR = (400, 20)             # 12 segments of 16 px (14 lit), 8 px high
BANNER_Y = 176                   # banner letters (x4) y 176..207, see-through strip 168..215
BANNERS = {1: "DEFEND THE CASTLE", 2: "DARK WIZARD!", 3: "VICTORY!", 4: "GAME OVER"}
C_DARK, C_BFILL, C_BRING = 0x031, 0x263, 0x5F8
C_BADGE_FILL, C_STUN, C_ICE = 0x112, 0xCCF, 0x9DF
C_BOSS_BAR = 0x95D                 # the Dark Wizard's HP (violet)
MSG_STRIP = (8, 414, 624, 20)      # parchment strip behind the message line (row 26): x, y, w, h
RUNE_COL = {1: 0xF55, 2: 0xF93, 3: 0x6E6, 7: 0xF6A, 8: 0xFC4, 9: 0xBDF}
DISS_COL = {0: 0x8EF, 1: 0xF55, 2: 0xF93, 3: 0xB7F, 7: 0xF6A, 8: 0xFC6, 9: 0xDEF, FX_STRUCK: 0xF22, FX_SMOKE: 0x566}
PROJ_ID = {1: 12, 2: 2, 3: 6, 7: 13, 8: 8}
BAYER = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
WAVE_COL, VIG_COL = 0xDEF, 0xF22
C_ORB_CORE, C_ORB, C_ORB_GLOW, C_ORB_SPARK = 0xDFD, 0x4E6, 0x2C4, 0x8F8

# text colours (game_pal.mem order)
T_WHITE, T_GOLD, T_LABEL, T_P1, T_P2, T_GOOD, T_BAD, T_WARN, T_DIM, T_HELP, T_CYAN, T_CREAM, T_BUSY, T_IDLE, \
    T_DIGIT_DIM, T_TITLE_LO = range(16)
HEART = "\x7f"                   # font glyph 127 is a heart (font_rom.txt)


def banner_id(s):
    if s["d_over"]:
        return 3 if s["d_won"] else 4                # v12: a cleared level ends with VICTORY!
    c, t = s["d_cut"], s["d_cut_t"]
    if c == CUT_START:
        return 1
    if c == CUT_BOSS and t >= 40:
        return 2
    if c == CUT_WIN and t >= 30:
        return 3
    return 0


def slot_xy(sl):
    x = sl["x"]
    y = sl["y"] - 1024 if sl["y"] >= 512 else sl["y"]
    return x, y


def present(s):
    p = [0] * 10
    for sl in s["d_slots"]:
        if sl["act"] and sl["st"] != S_DYING:
            p[WEAK[sl["typ"]]] = 1
    p[0] = int(s["d_curse"] == 1)
    return p


# ---------------------------------------------------------------- text
def defence_ops(s):
    score = s["d_score"]
    ops = [(0, 1, T_GOLD, "Dark Arts Defence"), (0, 24, T_LABEL, "Score "), (None, None, T_WHITE, f"{score:05d}"),
           (0, 36, T_LABEL, "Level "), (None, None, T_WHITE, str(s["d_level"])), (1, 1, T_LABEL, "Lives ")]
    for i in range(5):
        ops.append((None, None, T_BAD if i < s["d_hearts"] else T_DIM, HEART))
    if s["d_boss"]:
        ops.append((1, 14, T_BAD, "Dark Wizard"))
    else:
        ops += [(1, 14, T_LABEL, "Kills "), (None, None, T_WHITE, f"{s['d_kills']:02d}"), (None, None, T_LABEL, "/"),
                (None, None, T_WHITE, f"{s['d_goal']:02d}")]
    items = s["def_items"]                            # v12: one-time items still unused (bit 1 Freeze, bit 0 Bomb)
    ops += [(1, 26, T_CYAN if items & 2 else T_DIM, "SW0 Freeze", 416), (1, 36, T_GOLD if items & 1 else T_DIM, "SW1 Bomb", 520)]
    ops.append((19, 34, T_LABEL, "Rune"))
    ops += message_ops(s)
    if s["d_over"]:
        ops.append((27, 1, T_GOLD, "BTNC: play again   Left click: choose a level"))
    elif s["d_cut"] != CUT_NONE:
        ops.append((27, 1, T_DIM, "Wait..."))
    elif s["d_curse"] == 1:
        ops.append((27, 1, T_WARN, "Dark curse! Draw 0 for Protego now!"))
    elif s["d_ready"]:
        ops.append((27, 1, T_HELP, "Draw a rune, then M or BTNC to cast"))
    else:
        ops.append((27, 1, T_DIM, "Casting..."))
    p = present(s)
    for row, d, col, name in ((28, 1, 1, "Stupefy"), (28, 2, 11, "Incendio"), (28, 3, 22, "Vipera"),
                              (28, 0, 31, "Protego"), (29, 7, 1, "Expelliarmus"), (29, 8, 17, "Bombarda"),
                              (29, 9, 29, "Patronum")):
        ops += [(row, col, T_GOLD if p[d] else T_DIM, str(d)),
                (row, col + 2, T_WHITE if p[d] else T_DIM, name, 16 * col + 13)]
    return ops


def message_ops(s):
    k, sp, mon, v = s["d_msg"], s["d_msg_sp"], s["d_msg_mon"], s["d_msg_v"]
    m, spell = MON_NAMES[mon], SPELL_NAMES.get(sp, "")
    R = (26, 1)
    table = {
        DM_START: [(T_WHITE, "Monsters attack! Draw the rune on each.")],
        DM_HIT: [(T_CYAN, spell), (T_WHITE, " hits the "), (T_WHITE, m), (T_WHITE, "!")],
        DM_KILL: [(T_GOOD, m), (T_GOOD, " defeated! +"), (T_GOOD, str(v)), (T_GOOD, "0")],
        DM_MISS: [(T_WARN, "No target for "), (T_WARN, spell)],
        DM_UNKNOWN: [(T_WARN, "Rune "), (T_WARN, str(sp)), (T_WARN, " is not a defence spell")],
        DM_PROTEGO: [(T_CYAN, "Protego! A shield guards you.")],
        DM_BLOCK: [(T_CYAN, "Protego blocks the "), (T_CYAN, m), (T_CYAN, "!")],
        DM_BREACH: [(T_BAD, "The "), (T_BAD, m), (T_BAD, " breaks through! -"), (T_BAD, str(v))],
        DM_DARK: [(T_WARN, "The sky darkens...")],
        DM_BOSS: [(T_BAD, "A Dark Wizard appears!")],
        DM_SNAKES: [(T_WARN, "Snakes shield him! 3 Vipera Evanesca")],
        DM_SHIELDED: [(T_WARN, "The snakes shield the Dark Wizard!")],
        DM_CURSE: [(T_BAD, "The Dark Wizard charges a curse!")],
        DM_CURSED: [(T_BAD, "The curse hits you! -1 life")],
        DM_REFLECT: [(T_CYAN, "Protego reflects the curse!")],
        DM_BOSSHIT: [(T_GOOD, "Expelliarmus! Dark Wizard HP "), (T_GOOD, str(v))],
        DM_PHASE2: [(T_WARN, "He summons more snakes!")],
        DM_WIN: [(T_GOLD, "The Dark Wizard is defeated! +1000")],
        DM_OVER: [(T_BAD, "The castle has fallen!")],
        DM_LEVEL: [(T_GOLD, "Level "), (T_GOLD, str(v)), (T_GOLD, " - the monsters return!")],
        DM_FREEZE: [(T_CYAN, "Glacius! The monsters are frozen.")],
        DM_BOOM: [(T_GOLD, "Bombarda Maxima! "), (T_GOOD, str(v)),
                  (T_GOOD, " monster destroyed!" if v == 1 else " monsters destroyed!")],
        DM_CLEARED: [(T_GOLD, "Level cleared! "), (T_GOLD, str(v)), (T_GOLD, " monsters defeated.")],
    }
    out = []
    for j, (c, txt) in enumerate(table.get(k, [])):
        out.append((R[0], R[1], c, txt) if j == 0 else (None, None, c, txt))
    return out


# ---------------------------------------------------------------- pixels
def octd(dx, dy):
    a, b = np.abs(dx), np.abs(dy)
    mx, mn = np.maximum(a, b), np.minimum(a, b)
    return mx + (mn >> 2) + (mn >> 3)


def derive_defence(s):
    d = {}
    hurt, kind, sp, t = s["d_hurt"], s["d_kind"], s["d_sp"], s["d_sp_t"]
    if hurt > 12:
        d["shk"] = 3 if hurt & 2 else -3
    elif kind == K_PROJ and sp == 8 and 16 <= t < 32:
        d["shk"] = 4 if t & 2 else -4
    elif s["d_boom"] >= 12:                          # Bombarda Maxima: shake
        d["shk"] = 4 if s["d_boom"] & 2 else -4
    else:
        d["shk"] = 0
    c, ct = s["d_cut"], s["d_cut_t"]
    d["flash"] = int((c == CUT_BOSS and (8 <= ct < 12 or 20 <= ct < 24 or 64 <= ct < 68)) or (c == CUT_WIN and ct < 6)
                     or s["d_boom"] >= 16)           # Bombarda Maxima: white flash
    bx, by = slot_xy(s["d_slots"][BOSS_SLOT])
    d["boss_c"] = (bx + 46, by + 64)
    fx = None
    if c == CUT_WIN and ct < 52:
        fx = ("imp", 8, d["boss_c"], 10 + ct, ct, 0)
    elif kind == K_PROJ and sp in PROJ_ID:
        if t < 16:
            fx = ("proj", PROJ_ID[sp], (s["d_px"], s["d_py"]), 0, t, 1)
        elif t - 16 < 26:
            fx = ("imp", PROJ_ID[sp], (s["d_px"], s["d_py"]), 10 + 2 * (t - 16), t, 0)
    elif kind == K_FIZZLE and t < 24:
        fx = ("imp", 10, WAND, 4 + t, t, 0)
    d["fx"] = fx
    d["wave"] = kind == K_PROJ and sp == 9 and t < 18
    d["wy"] = 412 - 24 * t
    return d


def render_defence(s, art, vr):
    """vr: the vga_reference module (background, blend, avg, glyph_bits, effect shaders, Art)."""
    y, x = np.mgrid[0:480, 0:640]
    d = derive_defence(s)
    idle = s["idle_t"]
    xs = np.clip(x - d["shk"], 0, 639)
    wave = ((idle >> 1) + (y >> 3)) & 63
    wave = np.where(wave & 32, 63 - wave, wave)
    bx = np.where(y >= 256, np.clip(x + ((wave >> 3) & 3) - 2, 0, 639), xs)
    img = vr.background(art, vr.SC_MENU, bx, y)
    if s["d_dark"]:
        img = vr.avg(img, C_DARK)
    if d["flash"]:
        img = vr.avg(img, vr.C_FLASH)
    # defender: P1 art at 3/4 size
    ph = (idle >> 5) & 3
    lx, ly = xs - DEF_X0, y - (DEF_Y0 + vr.BOB[ph])
    inside = (lx >= 0) & (lx < 84) & (ly >= 0) & (ly < 132) & (y < DEF_CLIP)
    sx, sy = (np.clip(lx, 0, 127) * 683) >> 9, (np.clip(ly, 0, 255) * 683) >> 9
    img = vr.sprite(art, img, inside, np.clip(sy, 0, 175) * 112 + np.clip(sx, 0, 111), 0)
    # monsters: front = first slot hit, back = second slot hit
    slots = s["d_slots"]
    hit = []
    for i, sl in enumerate(slots):
        sx0, sy0 = slot_xy(sl)
        t = sl["typ"]
        hit.append(bool(sl["act"]) & (xs >= sx0) & (xs < sx0 + 2 * W[t]) & (y >= sy0) & (y < sy0 + 2 * H[t]))
    taken = np.zeros(x.shape, int)
    layer = [np.full(x.shape, -1), np.full(x.shape, -1)]
    for i in range(8):
        h = hit[i]
        layer[0] = np.where(h & (taken == 0), i, layer[0])
        layer[1] = np.where(h & (taken == 1), i, layer[1])
        taken = taken + h
    cols, vis = [], []
    for L in range(2):
        c_out = np.zeros(x.shape, np.int64)
        v_out = np.zeros(x.shape, bool)
        for i, sl in enumerate(slots):
            m = layer[L] == i
            if not m.any():
                continue
            t = sl["typ"]
            sx0, sy0 = slot_xy(sl)
            col, row = (xs - sx0) >> 1, (y - sy0) >> 1
            colf = (W[t] - 1 - col) if sl["flip"] else col
            colf, row = np.clip(colf, 0, W[t] - 1), np.clip(row, 0, H[t] - 1)
            pen = art.dspr[BASE[t] + row * W[t] + colf]
            n5 = np.array(BAYER)[row & 3, colf & 3] * 2 + (((colf >> 2) ^ (row >> 2)) & 1)
            v = (pen != 0) & ~((sl["st"] == S_DYING) & (n5 < sl["t"]))
            c = art.dpal[t * 16 + pen]
            if sl["st"] == S_DYING:
                c = vr.avg(c, DISS_COL[sl["fx"]])
            elif sl["st"] == S_FLASH and (sl["t"] & 2) == 0:
                c = vr.avg(c, 0xFFF)
            elif s["d_frz"]:                             # Glacius: icy tint
                c = vr.avg(c, C_ICE)
            elif t == T_DOG:
                head = np.where(colf < 18, 0, np.where(colf < 32, 1, np.where(colf < 46, 2, 3)))
                c = np.where((row < 20) & (head < 3 - sl["hp"]), vr.avg(c, C_STUN), c)
            c_out = np.where(m, c, c_out)
            v_out = np.where(m, v, v_out)
        cols.append(c_out)
        vis.append(v_out)
    img = np.where(vis[0], cols[0], np.where(vis[1], cols[1], img))
    # shields: boss (green, while snakes live) and Protego around the defender
    play = y < PLAY_Y1
    dith = ((xs ^ y) & 1) == 0
    bcx, bcy = d["boss_c"]
    d0 = octd(xs - bcx, y - bcy)
    d1 = octd(xs - DEF_CENTRE[0], y - DEF_CENTRE[1])
    on0, fl0 = s["d_shielded"], int(s["d_shf"] > 0)
    prot = s["d_prot"]
    on1 = int(prot > 0 and (prot >= 60 or (prot & 8) != 0))
    fl1 = int(prot >= 172)
    s0r = (on0 or fl0) & play & (d0 >= 93) & (d0 < 97)
    s1r = (on1 or fl1) & play & (d1 >= 69) & (d1 < 73)
    s0f = bool(on0) & play & (d0 < 93) & dith
    s1f = bool(on1) & play & (d1 < 69) & dith
    img = np.where(s0r, vr.C_WHITE if fl0 else C_BRING,
                   np.where(s1r, vr.C_WHITE if fl1 else vr.C_SHIELD_RING,
                            np.where(s0f, vr.avg(img, C_BFILL), np.where(s1f, vr.avg(img, vr.C_SHIELD_FILL), img))))
    # spell effect (projectiles travel upwards: the shape is turned by swapping x and y)
    if d["fx"] is not None:
        kind, sid, (cx, cy), rad, t, rev = d["fx"]
        dx, dy = xs - cx, y - cy
        box = play & (dx >= -96) & (dx < 96) & (dy >= -96) & (dy < 96)
        ax, ay = np.abs(dx), np.abs(dy)
        if kind == "proj":
            hit_, a, c = vr.fx_projectile(sid, ay, ax, dy, dx, t, rev)
        else:
            hit_, a, c = vr.fx_impact(sid, ax, ay, dx, dy, rad, t)
        img = np.where(box & hit_, vr.blend(img, c, a), img)
    # dark curse orb
    if s["d_curse"] in (1, 2):
        rad = 2 + (s["d_curse_t"] >> 3) if s["d_curse"] == 1 else 8
        dx, dy = xs - s["d_cx"], y - s["d_cy"]
        r = octd(dx, dy)
        ct = s["d_curse_t"]
        a = np.zeros(x.shape, int)
        c = np.zeros(x.shape, np.int64)
        m = (r >= rad + 4) & (r < rad + 14) & (((dx ^ dy ^ ct) & 7) == 0)
        a, c = np.where(m, 2, a), np.where(m, C_ORB_SPARK, c)
        m = r < rad + 4
        a, c = np.where(m, 1, a), np.where(m, C_ORB_GLOW, c)
        m = r < rad
        a, c = np.where(m, 3, a), np.where(m, np.where(r + 3 <= rad, C_ORB_CORE, C_ORB), c)
        img = np.where(play & (a > 0), vr.blend(img, c, a), img)
    # Patronum: a silver wave sweeping up the playfield
    if d["wave"]:
        dyw = y - d["wy"]
        a = np.where(dyw < 8, 3, np.where(dyw < 20, 2, 1))
        img = np.where(play & (dyw >= 0) & (dyw < 32), vr.blend(img, WAVE_COL, a), img)
        img = np.where(play & (dyw >= -24) & (dyw < 0) & (((xs ^ (y << 1) ^ s["d_sp_t"]) & 15) == 0), 0xFFF, img)
    # ---- interface
    um = np.zeros(x.shape, int)
    uc = np.zeros(x.shape, np.int64)

    def put(mask, mode, colour):
        nonlocal um, uc
        um = np.where(mask, mode, um)
        uc = np.where(mask, colour, uc)
    bid = banner_id(s)
    px, py = PREVIEW
    cv_in = (x >= px) & (x < px + 84) & (y >= py) & (y < py + 84)
    cv_fr = (x >= px - 2) & (x < px + 86) & (y >= py - 2) & (y < py + 86) & ~cv_in
    tx, ty = ((x - px) * 171) >> 9, ((y - py) * 171) >> 9
    bm = np.asarray(s["bitmap"]).reshape(28, 28)
    ink = bm[np.clip(ty, 0, 27), np.clip(tx, 0, 27)] == 1
    ccx, ccy = px + ((s["cursor_x"] * 3) >> 1), py + ((s["cursor_y"] * 3) >> 1)
    cdx, cdy = x - ccx, y - ccy
    arm = lambda v: ((v >= -4) & (v <= -2)) | ((v >= 2) & (v <= 4))
    cur = ((arm(cdx) & (cdy == 0)) | (arm(cdy) & (cdx == 0))) & bool(s["mouse_ready"])
    # region (one per pixel, same priority as q1_rg)
    bb = bool(s["d_boss"]) & (y >= BOSS_BAR[1]) & (y < BOSS_BAR[1] + 8) & (x >= BOSS_BAR[0]) & (x < BOSS_BAR[0] + 192)
    seg, gap = (x - BOSS_BAR[0]) >> 4, ((x - BOSS_BAR[0]) & 15) >= 14
    region = np.select(
        [bb & ~gap & (seg < s["d_boss_hp"]), bb & ~gap, y < 32, y >= PLAY_Y1,
         (bid != 0) & (y >= 168) & (y < 216), cv_in, cv_fr],
        ["bon", "boff", "band", "trans", "trans", "canvas", "cframe"], "none")
    put(region == "band", 1, vr.C_BAND)
    bb_top, bb_bot = y == BOSS_BAR[1], y == BOSS_BAR[1] + 7
    put(region == "bon", 2, vr.bevel(C_BOSS_BAR, bb_top, bb_bot))
    put(region == "boff", 2, vr.bevel(vr.C_BAR_EMPTY, bb_top, bb_bot))
    put(region == "trans", 1, vr.C_UI_BG)
    rdy = s["d_ready"] and not s["d_over"]
    put(region == "cframe", 2, vr.C_GOLD if rdy else vr.C_FRAME_DIM)
    czone = ((x < px - 2 + 10) | (x >= px + 86 - 10)) & ((y < py - 2 + 10) | (y >= py + 86 - 10))
    put((region == "cframe") & czone, 2, vr.C_GOLD_L)
    # message line on a parchment strip
    mlx, mly = x - MSG_STRIP[0], y - MSG_STRIP[1]
    mcx, mcy = np.minimum(mlx, MSG_STRIP[2] - 1 - mlx), np.minimum(mly, MSG_STRIP[3] - 1 - mly)
    parch = (mlx >= 0) & (mlx < MSG_STRIP[2]) & (mly >= 0) & (mly < MSG_STRIP[3]) & (mcx + mcy >= 3)
    put(parch, 2, vr.parchment(x, y, np.minimum(mcx, mcy)))
    put(region == "canvas", np.where(cur | ink, 2, 1), np.where(cur, vr.C_CURSOR, np.where(ink, vr.C_INK, vr.C_CANVAS)))
    # rune badges and HP pips (first slot whose badge box holds the pixel)
    bsel = np.full(x.shape, -1)
    for i in range(7, -1, -1):
        sl = slots[i]
        if not sl["act"] or sl["st"] == S_DYING:
            continue
        sx0, sy0 = slot_xy(sl)
        t = sl["typ"]
        bsel = np.where((xs >= sx0 + W[t] - 11) & (xs < sx0 + W[t] + 11) & (y >= sy0 - 30) & (y < sy0 - 2) &
                        (y >= 32), i, bsel)
    glyph = np.zeros(x.shape, bool)
    gch = np.zeros(x.shape, np.int64)
    ggx = np.zeros(x.shape, np.int64)
    ggy = np.zeros(x.shape, np.int64)
    for i, sl in enumerate(slots):
        m = bsel == i
        if not m.any():
            continue
        sx0, sy0 = slot_xy(sl)
        t = sl["typ"]
        bdx, bdy = xs - (sx0 + W[t]), y - (sy0 - 18)
        r = octd(bdx, bdy)
        danger = sy0 + 2 * H[t] >= 340
        ring = 0xE33 if (danger and idle & 8) else RUNE_COL[WEAK[t]]
        put(m & (r < 11), 2, ring)
        put(m & (r < 9), 2, C_BADGE_FILL)
        if t != T_BOSS:
            pxl = bdx + 4 * MAXHP[t] - 1
            pip = m & (y - (sy0 - 30) >= 24) & (pxl >= 0) & (pxl < 8 * MAXHP[t] - 2) & ((pxl & 7) < 6)
            prow = y - (sy0 - 30)
            put(pip, 2, vr.bevel(np.where((pxl >> 3) < sl["hp"], vr.C_HP_GOOD, vr.C_BAR_EMPTY), prow == 24, prow == 27))
        g = m & (bdx >= -8) & (bdx < 8) & (bdy >= -8) & (bdy < 8)
        glyph = glyph | g
        gch = np.where(g, 48 + WEAK[t], gch)
        ggx = np.where(g, bdx + 8, ggx)                       # 16x16 glyph at x1
        ggy = np.where(g, bdy + 8, ggy)
    for ly in vr.DIVIDER_Y[vr.SCR_DEFENCE]:                # gold dividers (UI kit), over everything else
        dd = np.abs(x - 320) + np.abs(y - ly)
        put(((y == ly) | (y == ly - 1)) & (x >= 64) & (x < 576), 2, vr.C_ORN)
        put(dd <= 6, 2, vr.C_ORN_HI)
        put(dd <= 2, 2, vr.C_WHITE)
    img = np.where(um == 2, uc, np.where(um == 1, vr.blend(img, uc, 2), img))
    # damage vignette
    if s["d_hurt"] and (s["d_hurt"] & 4):
        edge = (x < 12) | (x >= 628) | (y < 12) | (y >= 468)
        img = np.where(edge, vr.blend(img, VIG_COL, 2), img)
    # text: banner > rune digit on a badge > painter text (proportional font, vr.text_layer)
    sub_m, sub_c, sub_x, sub_y, sub_k = glyph, gch, ggx, ggy, np.full(x.shape, T_WHITE)
    if bid:
        text = BANNERS[bid]
        x0 = 320 - 16 * len(text)
        bon = (y >= BANNER_Y) & (y < BANNER_Y + 32) & (x >= x0) & (x < x0 + 32 * len(text))
        idx = np.clip((x - x0) >> 5, 0, len(text) - 1)
        bcode = np.array([ord(ch) for ch in text])[idx]
        gy = ((y - BANNER_Y) >> 1) & 15                      # 16x16 font at x2
        hi, lo = (T_BAD, T_BAD) if bid == 4 else (T_GOLD, T_TITLE_LO)
        sub_m, sub_c = glyph | bon, np.where(bon, bcode, gch)
        sub_x, sub_y = np.where(bon, ((x - x0) >> 1) & 15, ggx), np.where(bon, gy, ggy)
        sub_k = np.where(bon, np.where(gy < 8, hi, lo), sub_k)
    return vr.text_layer(img, s, art, y, x, parch, (sub_m, sub_c, sub_x, sub_y, sub_k))
