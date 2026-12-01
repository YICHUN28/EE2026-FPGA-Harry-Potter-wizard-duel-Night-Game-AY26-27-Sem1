"""Bit-exact model of rtl/oled_ui.v (OLED layout v2, 96x64 RGB565) and test vectors for
sim/tb_oled_ui.sv.

  python oled_reference.py --out ../test_vectors/oled [--png previews]

states.mem: one line per state, the packed oled_ui inputs (FIELDS, first field in the LSBs, the
            784-bit bitmap last); frames.mem: 6144 RGB565 pixels per state (index py*96+px).
The 3x5 font is read from rtl/oled_ui.v, so the model and the RTL share it.
"""
import argparse
import os
import re

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.join(HERE, "..", "rtl", "oled_ui.v")

C_GREEN, C_YELLOW, C_RED, C_P1, C_P2, C_GREY = 0x07E0, 0xFFE0, 0xF800, 0x665F, 0xFCCC, 0x4208
C_GOLD, C_TEAL, C_PURPLE, C_ORANGE, C_DARK, C_WHITE = 0xFE60, 0x067F, 0xA81F, 0xFC00, 0x2104, 0xFFFF
C_CYAN, C_BLACK = 0x07FF, 0x0000
SPELL = {0: "SHIELD", 1: "SPARK", 2: "FIREBALL", 3: "FROST", 4: "THUNDER", 5: "HEAL", 6: "HEX", 7: "BEAM",
         8: "METEOR", 9: "MANA"}
DEF_SPELL = {0: "PROTEGO", 1: "STUPEFY", 2: "INCENDIO", 3: "VIPERA", 7: "EXPELLI", 8: "BOMBARDA", 9: "PATRONUM"}
HEART = ["01010", "11111", "11111", "01110", "00100"]
FIELDS = [("cursor_x", 6), ("cursor_y", 6), ("mouse_ready", 1), ("busy", 1), ("result_valid", 1), ("empty", 1),
          ("prediction", 4), ("game_player", 1),
          ("game_ready", 1), ("game_over", 1), ("screen", 3), ("menu_sel", 2), ("hp_p1", 7), ("hp_p2", 7),
          ("lives", 3), ("bitmap", 784), ("sim", 7), ("settings", 1), ("draw_on", 1), ("draw_t", 7), ("time_up", 1)]


def load_font():
    src = open(RTL).read()
    font = {}
    for ch, bits in re.findall(r'"(.)":font=15\'b([01_]+);', src):
        font[ch] = int(bits.replace("_", ""), 2)
    return font


FONT = load_font()


def glyph_bit(ch, fx, fy):
    return (FONT.get(ch, 0) >> (14 - (fy * 3 + fx))) & 1


def word(t):
    return (t + " " * 8)[:8]


def grade(sim):
    # spell grade of game_ctrl.v: word and colour
    return ("PERFECT", C_GOLD) if sim >= 95 else ("EXCELLNT", C_GREEN) if sim >= 80 else \
        ("GOOD", C_YELLOW) if sim >= 60 else ("FAIL", C_RED)


def render(s):
    lvl = s["screen"] == 4
    menu = s["screen"] == 0 or lvl
    duel, prac, defs = (s["screen"] == k for k in (1, 2, 3))
    wait = (duel or defs) and not s["game_ready"] and not s["game_over"]
    locked = (duel or defs) and s["game_over"]
    wide = False
    if s["settings"]:
        st, stc = "PAUSED", C_YELLOW
    elif not s["mouse_ready"]:
        st, stc = "NO USB", C_RED
    elif s["busy"]:
        st, stc = "BUSY", C_YELLOW
    elif duel and s["time_up"]:
        st, stc = "TIME UP", C_RED
    elif wait:
        st, stc = "WAIT", C_RED
    elif locked:
        st, stc = "OVER", C_RED
    elif s["empty"]:
        st, stc = "EMPTY", C_ORANGE
    elif s["result_valid"]:                       # v12: the spell grade (whole line, no status dot)
        st, stc = grade(s["sim"])
        wide = True
    else:
        st, stc = "READY", C_GREEN
    over = s["game_over"]
    hdr = "SETTINGS" if s["settings"] else "LEVEL" if lvl else "MENU" if menu else ("OVER" if over else "DEFENCE") if defs else "PRACTICE" if prac \
        else "OVER" if over else ("P2 TURN" if s["game_player"] else "P1 TURN")
    hdrc = C_GOLD if (menu or s["settings"]) else C_GREY if (over and not prac) else C_PURPLE if defs \
        else C_TEAL if prac else (C_P2 if s["game_player"] else C_P1)
    framec = C_GREY if menu else C_YELLOW if s["busy"] else \
        C_RED if (wait or locked or not s["mouse_ready"]) else C_GREEN
    fill1, fill2 = (s["hp_p1"] * 39) >> 8, (s["hp_p2"] * 39) >> 8
    bm = s["bitmap"]
    rv, pred = s["result_valid"], s["prediction"]
    out = np.zeros((64, 96), np.int64)
    for py in range(64):
        # text row of the right column
        text, tc, tx0, fy = None, C_GREEN, 64, 0
        if 2 <= py < 7:
            text, tc, fy = hdr, C_BLACK, py - 2
        elif menu:
            names = ("1 EASY", "2 HARD", "3 BOSS") if lvl else ("1 DUEL", "2 RUNES", "3 DARK")
            for k, (y0, t) in enumerate(zip((13, 23, 33), names)):
                if y0 <= py < y0 + 5:
                    text, tc, fy = t, (C_BLACK if s["menu_sel"] == k else C_GREEN), py - y0
            if 46 <= py < 51:
                text, tc, fy = "CLICK GO", C_GOLD, py - 46
            elif 57 <= py < 62:
                text, tc = ("MOUSE", C_GREEN) if s["mouse_ready"] else ("NO USB", C_RED)
                fy = py - 57
        else:
            if 11 <= py < 16:
                text, tc, tx0, fy = st, stc, 64 if wide else 68, py - 11
            elif 50 <= py < 55:
                if rv:
                    text, tc = (DEF_SPELL.get(pred, "NO SPELL") if defs else SPELL[pred]), C_WHITE
                else:
                    text, tc = "C GO", C_GREEN
                fy = py - 50
            elif 57 <= py < 62 and prac and rv:       # v12: similarity of the last recognition
                text, tc = "SIM %d" % s["sim"], grade(s["sim"])[1]
                fy = py - 57
        for px in range(96):
            c = C_BLACK
            # lowest layers
            bg = None
            hx = px - 64
            hidx = (hx * 43) >> 8 if 0 <= hx < 32 else 0
            hcol = hx - 6 * hidx
            tbar = duel and s["game_ready"] and not s["game_over"] and py >= 62 and 4 <= px < 60
            tlen = 56 if s["time_up"] else (s["draw_t"] * 30) >> 6
            tcol = C_RED if s["time_up"] else C_GREY if not s["draw_on"] else C_RED if s["draw_t"] < 40 else C_YELLOW
            if tbar and px - 4 < tlen:
                bg = tcol
            elif (not menu and defs and 57 <= py < 62 and 64 <= px < 94 and hcol < 5
                    and HEART[py - 57][hcol] == "1"):
                bg = C_RED if hidx < s["lives"] else C_DARK
            elif not menu and duel and 58 <= py < 62 and 64 <= px < 79:
                bg = C_P1 if px - 64 < fill1 else C_DARK
            elif not menu and duel and 58 <= py < 62 and 81 <= px < 96:
                bg = C_P2 if px - 81 < fill2 else C_DARK
            elif not menu and not wide and 64 <= px < 67 and 12 <= py < 15:
                bg = stc
            elif not menu and 67 <= px <= 88 and 19 <= py <= 46 and (px in (67, 88) or py in (19, 46)):
                bg = C_GOLD if rv else C_GREY
            elif 3 <= px <= 60 and 3 <= py <= 60 and (px in (3, 60) or py in (3, 60)):
                bg = C_GOLD if ((px < 7 or px > 56) and (py < 7 or py > 56)) else framec
            elif menu and px >= 63 and any(y0 <= py < y0 + 9 and s["menu_sel"] == k
                                           for k, y0 in enumerate((11, 21, 31))):
                bg = C_YELLOW
            elif px >= 63 and py < 9:
                bg = hdrc
            if bg is not None:
                c = bg
            canvas = 4 <= px < 60 and 4 <= py < 60
            if canvas:
                cx, cy = (px - 4) >> 1, (py - 4) >> 1
                ink = bm[cy * 28 + cx]
                cur = (not menu and s["mouse_ready"] and
                       ((px == s["cursor_x"] + 4 and s["cursor_y"] + 3 <= py <= s["cursor_y"] + 5) or
                        (py == s["cursor_y"] + 4 and s["cursor_x"] + 3 <= px <= s["cursor_x"] + 5)))
                c = C_CYAN if cur else C_WHITE if ink else C_BLACK
            if text is not None and px >= tx0:
                d = px - tx0
                fx, ci = d & 3, (d >> 2) & 7
                if fx < 3 and glyph_bit(word(text)[ci], fx, fy):
                    c = tc
            if menu:
                lon, lx, ly = 26 <= px < 38 and 22 <= py < 42, px - 26, py - 22
                lch, lc = str(1 + s["menu_sel"]), C_GOLD
            else:
                lon, lx, ly = 72 <= px < 84 and 23 <= py < 43, px - 72, py - 23
                lch, lc = (str(pred), C_WHITE) if rv else ("-", C_GREY)
            if lon and glyph_bit(lch, lx >> 2, ly >> 2):
                c = lc
            out[py, px] = c
    return out


def state(**kw):
    s = dict(cursor_x=27, cursor_y=27, mouse_ready=1, busy=0, result_valid=0, empty=0, prediction=0, game_player=0, game_ready=1, game_over=0, screen=0, menu_sel=0, hp_p1=100,
             hp_p2=100, lives=5, bitmap=[0] * 784, sim=100, settings=0, draw_on=0, draw_t=120, time_up=0)
    s.update(kw)
    return s


def pack(s):
    v, pos = 0, 0
    for k, w in FIELDS:
        val = s[k]
        if k == "bitmap":
            val = sum(b << i for i, b in enumerate(val))
        v |= (val & ((1 << w) - 1)) << pos
        pos += w
    return v


STATE_BITS = sum(w for _, w in FIELDS)


def seven():
    b = [0] * 784
    for y in range(6, 9):
        for x in range(8, 20):
            b[y * 28 + x] = 1
    for y in range(8, 23):
        x = 18 - (y - 8) // 3
        b[y * 28 + x] = b[y * 28 + x + 1] = 1
    return b


def test_states():
    sv = seven()
    return [state(screen=0, menu_sel=0), state(screen=0, menu_sel=2, mouse_ready=0),
            state(screen=1, bitmap=sv, cursor_x=40, cursor_y=12, hp_p1=73, hp_p2=20),
            state(screen=1, game_player=1, game_ready=0, result_valid=1, prediction=7, bitmap=sv, hp_p1=100, hp_p2=55),
            state(screen=1, game_over=1, hp_p1=0, hp_p2=34),
            state(screen=2, busy=1, bitmap=sv, cursor_x=0, cursor_y=55),
            state(screen=2, empty=1),
            state(screen=2, result_valid=1, prediction=3, sim=70, bitmap=sv),
            state(screen=3, result_valid=1, prediction=9, lives=3, bitmap=sv, cursor_x=55, cursor_y=0),
            state(screen=3, game_ready=0, lives=1, result_valid=1, prediction=5),
            state(screen=3, game_over=1, game_ready=0, lives=0),
            state(screen=1, result_valid=1, prediction=2, sim=87, bitmap=sv, hp_p1=60, hp_p2=45),
            state(screen=2, result_valid=1, prediction=4, sim=42, bitmap=sv),
            # v12: level select, settings, grades, drawing time bar, practice similarity
            state(screen=4, menu_sel=1),
            state(screen=1, settings=1, bitmap=sv, game_ready=0),
            state(screen=1, bitmap=sv, draw_on=1, draw_t=85, cursor_x=30, cursor_y=20),
            state(screen=1, bitmap=sv, draw_on=1, draw_t=25),
            state(screen=1, bitmap=sv, time_up=1, draw_t=0),
            state(screen=1, game_player=1, game_ready=0, result_valid=1, prediction=8, sim=100, bitmap=sv),
            state(screen=2, result_valid=1, prediction=7, sim=96, bitmap=sv),
            state(screen=2, result_valid=1, prediction=1, sim=63, bitmap=sv)]


def to_rgb8(img):
    r, g, b = (img >> 11) & 31, (img >> 5) & 63, img & 31
    return np.stack([r * 255 // 31, g * 255 // 63, b * 255 // 31], -1).astype(np.uint8)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--png")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    st = test_states()
    frames = [render(s) for s in st]
    with open(os.path.join(a.out, "states.mem"), "w", newline="\n") as f:
        f.write("".join(f"{pack(s):0{(STATE_BITS + 3) // 4}x}\n" for s in st))
    with open(os.path.join(a.out, "frames.mem"), "w", newline="\n") as f:
        f.write("".join(f"{v:04x}\n" for fr in frames for v in fr.reshape(-1)))
    print(f"{len(st)} OLED states, {STATE_BITS} bits each")
    if a.png:
        from PIL import Image
        os.makedirs(a.png, exist_ok=True)
        tiles = [np.pad(to_rgb8(fr), ((2, 2), (2, 2), (0, 0)), constant_values=60) for fr in frames]
        rows = [np.concatenate(tiles[i:i + 4] + [np.zeros_like(tiles[0])] * (4 - len(tiles[i:i + 4])), 1)
                for i in range(0, len(tiles), 4)]
        Image.fromarray(np.concatenate(rows, 0)).resize((100 * 4 * 4, 68 * 4 * len(rows)), Image.NEAREST).save(
            os.path.join(a.png, "oled_layout.png"))
