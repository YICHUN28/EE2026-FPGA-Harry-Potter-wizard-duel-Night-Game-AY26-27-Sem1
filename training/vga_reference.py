"""Bit-exact reference model of the Duel Night VGA screens (rtl/vga_display.v): the start menu,
the battle and the Rune Practice (handwriting recognition) screen, and of the demo game rules
(rtl/game_ctrl.v). Backgrounds, characters, boats and the spell effect shapes are Yichun's art
(training/art_src, converted by import_yichun_art.py).

render(state) returns a (480, 640) array of 12-bit colours {R[3:0],G[3:0],B[3:0]} using exactly
the integer arithmetic of the RTL, so simulated frames can be compared pixel for pixel.
The art comes from the ROM files written by import_yichun_art.py (mem/game_*.mem).

  python vga_reference.py --mem ../mem --out ../test_vectors/vga [--png <folder>] [--gif <file>]

writes the testbench data (states.mem, images.mem, row_hash.mem, full_system_row_hash.mem).

Display state (the inputs of vga_display, sampled once per frame):
  ready, over, winner (0 none, 1 P1, 2 P2, 3 draw), player,
  hp0 hp1 mp0 mp1, cd0 cd1 avail0 avail1 cost (lists of 10, index = spell), shield0 shield1, round,
  anim_kind (0 none, 1 spell, 2 fizzle, 3 KO), anim_spell, anim_caster (KO: the loser), anim_t,
  anim_absorb, idle_t, msg_kind, msg_a, msg_spell, msg_v, msg_w,
  screen (0 start menu, 1 duel, 2 rune practice), menu_sel (0 duel, 1 practice),
  and for the practice screen: bitmap, cnn_input (784 0/1, index y*28+x), cursor_x, cursor_y (0..55),
  mouse_ready, cnn_busy, result_valid, empty, prediction
"""
import argparse
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import defence_model  # noqa: E402
import defence_render  # noqa: E402
import ui_pages  # noqa: E402  (v12 static pages: manual, settings, level select)
ui_pages.vr = sys.modules[__name__]

# ---------------------------------------------------------------- spells (index = drawn digit)
NAMES = ["Shield", "Spark", "Fireball", "Frost", "Thunder", "Heal", "Hex", "Beam", "Meteor", "Mana"]
COST = [2, 1, 3, 3, 5, 4, 2, 4, 7, 0]
CD = [1, 0, 1, 1, 2, 2, 1, 1, 3, 2]
DAMAGE = [0, 8, 18, 15, 26, 0, 12, 20, 40, 0]
HEAL_HP, MANA_MP, SHIELD_BLOCK = 25, 4, 20
HP_MAX, MP_MAX, MP_START, MP_REGEN, ROUNDS = 100, 10, 4, 3, 20
SP_SHIELD, SP_SPARK, SP_FIRE, SP_FROST, SP_THUNDER, SP_HEAL, SP_HEX, SP_BEAM, SP_METEOR, SP_MANA = range(10)
ATTACK = [s for s in range(10) if DAMAGE[s] > 0]
# animation timing in ticks (60 per second): impact, length, end of the casting pose
IMPACT = [28, 44, 44, 44, 24, 40, 44, 28, 48, 44]
LENGTH = [48, 72, 80, 88, 72, 72, 80, 72, 96, 72]
POSE = [36, 32, 32, 32, 32, 48, 32, 56, 32, 52]
FIZZLE_LEN, FIZZLE_POSE, KO_LEN = 40, 16, 48
A_NONE, A_SPELL, A_FIZZLE, A_KO = range(4)

# screens
SCR_MENU, SCR_DUEL, SCR_PRACTICE, SCR_DEFENCE, SCR_LEVEL = range(5)

# messages
M_BEGIN, M_CAST, M_HIT, M_HIT_SH, M_HEAL, M_MANA, M_SHIELD, M_NO_MP, M_COOL, M_FAIL, M_KO, M_TIME, M_DRAW, \
    M_BURN, M_POT_HP, M_POT_MP = range(16)

# elements, traits, rune similarity and potions (v11.1, game_ctrl.v)
E_NONE, E_FIRE, E_FROST, E_STORM, E_DARK, E_LIGHT = range(6)
ELEMENT = [E_NONE, E_STORM, E_FIRE, E_FROST, E_STORM, E_NONE, E_DARK, E_LIGHT, E_FIRE, E_NONE]
ELEM_NAMES = ["", "Fire", "Frost", "Storm", "Dark", "Light"]
SUPER = {(E_FIRE, E_FROST), (E_FROST, E_STORM), (E_STORM, E_FIRE), (E_LIGHT, E_DARK), (E_DARK, E_LIGHT)}
RESISTED = {(E_FROST, E_FIRE), (E_STORM, E_FROST), (E_FIRE, E_STORM)}
BURN_DMG, POT_HP, POT_MP = 5, 30, 5
# v12 spell similarity grades (game_ctrl.v): thresholds (%), multipliers in quarters, most damage per hit
G_FAIL, G_GOOD, G_EXC, G_PERF = range(4)
GRADE_P, GRADE_E, GRADE_G = 95, 80, 60
GRADE_MUL = {G_PERF: 6, G_EXC: 4, G_GOOD: 2, G_FAIL: 0}
MAX_HIT, FAIL_LEN = 50, 90
GRADE_NAME = {G_PERF: "PERFECT", G_EXC: "EXCELLENT", G_GOOD: "GOOD", G_FAIL: "FAIL"}


def grade_of(sim):
    return G_PERF if sim >= GRADE_P else G_EXC if sim >= GRADE_E else G_GOOD if sim >= GRADE_G else G_FAIL


def scaled(a, g):
    return (a * GRADE_MUL[g]) >> 2

# ---------------------------------------------------------------- layout
# Art: backgrounds, characters and boats by Yichun (training/art_src, converted by
# import_yichun_art.py). Every screen has a full 640x480 painted background (160x120 indexed,
# 16 colours, bilinear x4); the duel arena (characters, shields, spell effects) is y < 320,
# the text panels below are see-through.
ARENA_H = 320
SC_MENU, SC_DUEL, SC_PRACTICE = 0, 1, 2          # background scene of each screen
BG_W, BG_H, BG_SCENE = 160, 120, 4800            # per bank and scene: 80x60 entries
SPR_W, SPR_H, SPR_N = 112, 176, 19712            # character sprite (cropped from the 128x192 art)
BOAT_BASE, BOAT_W, BOAT_H = 39424, 64, 32        # two boats after the characters, drawn at 2x
P_X0, P_Y0 = (72, 468), (136, 56)                # top-left before bob/lean/sink; P1 1:1, P2 3/4 mirrored
P_BW, P_BH = (112, 84), (176, 132)               # on-screen size
P_CLIP = (312, 188)                              # feet lines: nothing of a character below
CAST = ((180, 206), (472, 108))                  # projectile start (casting player)
TARGET = ((130, 214), (508, 114))                # where attacks on that player land
CENTER = ((128, 224), (510, 122))                # shield bubble and aura centre
SHIELD_R = (96, 72)
LEAN, RECOIL, SINK_RATE = (6, -4), (-6, 4), (4, 3)
BOB = (0, -1, -2, -1)                            # breathing / bobbing, phase = idle_t[6:5]
PLATFORM = ((128, 312, 0x8AC), (510, 188, 0xDA8))
EW1 = [96, 96, 95, 94, 93, 91, 89, 86, 83, 79, 75, 70, 63, 56, 46, 33]   # platform half widths
EW2 = [72, 72, 71, 70, 68, 65, 62, 58, 54, 48, 40, 29]
BOAT_POS = ((24, 244), (488, 252))               # start menu boats (128x64 on screen)
FX_HALF = 96                                     # spell effect box: centre -96 .. +95
FLIGHT_T = (24, 28, 44, 48)                      # flight classes: thunder, beam, arc, meteor (= impact tick)
FLIGHT_LIFT = (0, 0, 40, 72)
FX_PROJ, FX_IMPACT, FX_AURA = 1, 2, 3
FX_ID_FIZZLE, FX_ID_VICTORY = 10, 11
BOX = ((352, 200), (16, 24))           # status box top-left (P1, P2); 256x64 with a 2 px frame
BAR_X = (400, 64)                      # HP/MP bars, HP bar at box y+28, MP bar at box y+44

# colours
C_UI_BG, C_FRAME_DIM, C_BOX_FILL, C_MSG_FRAME, C_BAND, C_BAND_LINE = 0x211, 0x962, 0x211, 0x99A, 0x211, 0x786
C_PLAYER = (0xD44, 0x59D)              # house colours: P1 crimson, P2 blue (frames and stripes)
C_HP_GOOD, C_HP_MID, C_HP_LOW, C_BAR_EMPTY, C_MP = 0x7B4, 0xDA3, 0xC33, 0x322, 0x59D
C_FLASH, C_SHIELD_FILL, C_SHIELD_RING, C_WHITE = 0xEEF, 0x4CF, 0x8FF, 0xFFF
C_GLOW, C_FIRE, C_PLAT_FILL = 0x6CE, 0xFD9, 0x234
TINT_COL = (0, 0x9DF, 0xB5F, 0x7F7, 0x7BF)        # 1 ice, 2 hex, 3 heal, 4 mana
TI_NONE, TI_ICE, TI_HEX, TI_HEAL, TI_MANA = range(5)

# font (text layer)
T_WHITE, T_GOLD, T_LABEL, T_P1, T_P2, T_GOOD, T_BAD, T_WARN, T_DIM, T_HELP, T_CYAN, T_CREAM, T_BUSY, T_IDLE, \
    T_DIGIT_DIM, T_TITLE_LO = range(16)
FIGSP = "`"                            # figure space: blank, as wide as a digit (number padding)

# start menu: big title (font x4) over the sky, two option boxes over the lake.
# The RTL draws the title and the big result digit through the text layer, so their colours
# are text palette entries (T_GOLD / T_TITLE_LO, T_GOOD / T_DIGIT_DIM; checked in Art).
TITLE = ((4, 72, "Harry Potter:"), (38, 120, "Duel Night"))
C_TITLE_HI, C_TITLE_LO = 0xFD7, 0xDA4
C_OPT_SEL, C_OPT_FILL = 0xFD6, 0x224
# start menu: three mode cards (chamfered 192x224), the selected one lifted by 16 px
CARD_X0, CARD_W, CARD_H, CARD_Y0, CARD_LIFT = (16, 224, 432), 192, 224, 112, 16
CARD_TEXT = (("DUEL", ("2 players", "take turns", "spell duel")),
             ("PRACTICE", ("Draw any", "digit, the", "CNN reads")),
             ("DEFENCE", ("1 player", "stop the", "monsters")))
ICON_PAL = ((0x431, 0xC93, 0xFE8), (0x134, 0x3AC, 0xBFF), (0x232, 0x6B7, 0xDFD))   # pens 1..3 per icon
MODE_COL = (0xC93, 0x3AC, 0x6B7)       # badge ring of the selected card
MODE_BG = (0x421, 0x124, 0x132)        # card header tint (behind the icon, card rows 0..103)
C_ORN, C_ORN_HI = 0xDB5, 0xFE9         # gold ornaments (dividers, corners)
C_KEY, C_KEY_HI, C_KEY_LO, C_BADGE = 0x446, 0x99B, 0x112, 0x112
STARS = ((40, 20), (600, 14), (28, 58), (612, 52), (560, 92), (84, 96), (520, 30), (40, 100))
KEYCAPS = ((28, 2, 5), (28, 16, 5), (28, 22, 4), (29, 2, 4), (29, 13, 4), (29, 24, 3))   # (row, col, len)
# rune practice screen (the original recognition screen)
C_HEADER, C_FRAME, C_CANVAS, C_GRID, C_INK, C_CURSOR, C_DIGIT, C_DIM_DIGIT = \
    0x211, 0x962, 0x000, 0x223, 0xFFF, 0x0FF, 0x9D6, 0x666

# ---------------------------------------------------------------- UI v3 "Hogwarts parchment"
C_INKBG, C_INK_DEEP, C_GOLD, C_GOLD_L, C_GOLD_D = 0x211, 0x110, 0xC93, 0xFD8, 0x962
C_CRIMSON, C_CRIMSON_D, C_BURNT, C_BURNT_D = 0xA22, 0x611, 0x864, 0x642
PARCH = (0xEDA, 0xEC9, 0xDC9, 0xDC9)    # parchment tones, picked by a hash of the position
TITLE_X, TITLE_Y, TITLE_W, TITLE_H, TITLE_SPLIT = 160, 8, 320, 80, 58
C_TTL_HI, C_TTL_LO, C_TTL_SUB = 0xFE9, 0xDB5, 0xEDB
CARD_NAME = ("Wizard Duel", "Rune Practice", "Dark Arts Defence")
CARD_LINES = (("Two wizards take", "turns: draw a rune", "to cast a spell."),
              ("Draw any digit and", "watch the CNN read", "your handwriting."),
              ("Defend the castle", "from dark creatures", "and their master."))
C_ICON = (0x711, 0x643)                # icon ink: selected / dimmed card
FOOTER = (("Mouse", "choose"), ("Click", "start"), ("btnU/D", "move"), ("btnR", "menu"), ("SW7", "settings"))
FOOT_Y0, FOOT_CAP_Y0, FOOT_CAP_H, FOOT_ROW = 440, 446, 20, 28
C_KEYCAP = 0x322


def read_hex(path):
    return [int(t, 16) for t in open(path).read().split()]


class Art:
    def __init__(self, mem_dir):
        rd = lambda name: np.array(read_hex(os.path.join(mem_dir, name)), np.int64)
        self.bg = [rd(f"game_bg{b}.mem") for b in range(4)]       # parity banks, see import_yichun_art.py
        self.bgpal = rd("game_bgpal.mem")
        self.spr = rd("game_sprite.mem")
        self.cov = rd("game_sprite_cov.mem")
        self.spal = rd("game_spritepal.mem")
        self.flight = rd("game_flight.mem")
        self.pal_text = rd("game_pal.mem")
        self.font = np.array(read_hex(os.path.join(HERE, "font_rom.txt")), np.int64)
        self.font16 = rd("font16.mem")                            # 2-bit proportional font (font16.py)
        self.fw = rd("font16_w.mem")                              # advance widths
        self.pal_ink = rd("game_pal_ink.mem")                     # text colours on parchment
        self.title = rd("menu_title.mem")                         # start menu title, 2-bit (menu_title.py)
        self.icons = rd("menu_icons.mem")                         # start menu card icons, 64x64x2 bit (menu_icons.py)
        self.dspr = rd("def_sprite.mem")                          # Dark Arts Defence (defence_art.py)
        self.dpal = rd("def_spritepal.mem")
        ART_CACHE["art"] = self
        pt = self.pal_text
        assert (pt[T_GOLD], pt[T_TITLE_LO], pt[T_GOOD], pt[T_DIGIT_DIM]) == \
            (C_TITLE_HI, C_TITLE_LO, C_DIGIT, C_DIM_DIGIT), "game_pal.mem text colours do not match"


# ---------------------------------------------------------------- per-frame derived values
def octdist(dx, dy):
    """Cheap circle distance used by the RTL: max + 3/8 min."""
    a, b = np.abs(dx), np.abs(dy)
    mx, mn = np.maximum(a, b), np.minimum(a, b)
    return mx + (mn >> 2) + (mn >> 3)


def flight_class(sp):
    return {SP_THUNDER: 0, SP_BEAM: 1, SP_METEOR: 3}.get(sp, 2)


def flight_table():
    """Projectile path (game_flight.mem): index caster*512 + class*128 + t, value x<<10 | y.
    From the caster's CAST point to the victim's TARGET, arriving at the impact tick, lifted
    into an arc for the slower spells."""
    out = []
    for c in (0, 1):
        (ax, ay), (bx, by) = CAST[c], TARGET[1 - c]
        for k in range(4):
            for t in range(128):
                s = min(t, FLIGHT_T[k]) / FLIGHT_T[k]
                x = int(round(ax + (bx - ax) * s))
                y = int(round(ay + (by - ay) * s - FLIGHT_LIFT[k] * 4 * s * (1 - s)))
                out.append((x << 10) | y)
    return out


def derive(s, art):
    """Everything the renderer computes once per frame from the state."""
    kind, sp, c, t, idle = s["anim_kind"], s["anim_spell"], s["anim_caster"], s["anim_t"], s["idle_t"]
    v = 1 - c
    ph = (idle >> 5) & 3
    d = dict(shk=0, flash=0, dx=[0, 0], bob=[BOB[ph], BOB[(ph + 2) & 3]], boat_bob=[BOB[ph], BOB[(ph + 1) & 3]],
             tint=[0, 0], hide=[0, 0], sink=[0, 0], sh_on=[s["shield0"], s["shield1"]], sh_flash=[0, 0], fx=None)
    if s["screen"] != SCR_DUEL:
        d["sh_on"] = [0, 0]
        return d
    if s["over"] and s["winner"] in (1, 2):
        w = s["winner"] - 1
        d["hide"][1 - w] = 1
        d["fx"] = (FX_AURA, FX_ID_VICTORY, CENTER[w], 0, idle & 127, 0)
    if kind == A_SPELL:
        imp = IMPACT[sp]
        if t < POSE[sp]:
            d["dx"][c] = LEAN[c]
        if sp in ATTACK and imp <= t < imp + 16:
            d["dx"][v] = RECOIL[v]
            if sp != SP_FROST and ((t - imp) >> 1) & 1:
                d["hide"][v] = 1
        if sp in ATTACK and s["anim_absorb"] and imp <= t < imp + 8:
            d["sh_flash"][v] = 1
        if sp in (SP_SHIELD, SP_HEAL, SP_MANA):
            d["fx"] = (FX_AURA, sp, CENTER[c], 0, t, 0)
        elif t < imp:
            f = art.flight[c * 512 + flight_class(sp) * 128 + t]
            d["fx"] = (FX_PROJ, sp, (f >> 10, f & 1023), 0, t, c)
        elif t - imp < 26:
            d["fx"] = (FX_IMPACT, sp, TARGET[v], 10 + 2 * (t - imp), t, 0)
        if sp == SP_FROST and imp <= t:
            d["tint"][v] = TI_ICE
        if sp == SP_HEX and imp <= t:
            d["tint"][v] = TI_HEX
        if sp == SP_HEAL and imp <= t < imp + 16:
            d["tint"][c] = TI_HEAL
        if sp == SP_MANA and imp <= t < imp + 16:
            d["tint"][c] = TI_MANA
        if sp == SP_THUNDER and (12 <= t < 16 or 24 <= t < 28):
            d["flash"] = 1
        if s["msg_grade"] == G_PERF and t < 4:            # v12: a PERFECT cast flashes the screen
            d["flash"] = 1
        if sp == SP_METEOR and imp <= t < imp + 24:
            d["shk"] = 4 if (t >> 1) & 1 else -4
        if sp == SP_SHIELD and imp <= t < imp + 8:
            d["sh_flash"][c] = 1
    elif kind == A_FIZZLE:
        if t < FIZZLE_POSE:
            d["dx"][c] = LEAN[c]
        if 12 <= t < 36:
            d["fx"] = (FX_IMPACT, FX_ID_FIZZLE, CAST[c], 4 + (t - 12), t, 0)
    elif kind == A_KO:
        d["sink"][c] = t * SINK_RATE[c]
    return d


# ---------------------------------------------------------------- spell effects (Yichun's v7 shaders)
# Each returns (hit, alpha 1..3, colour) arrays for offsets dx, dy from the effect centre;
# ax, ay = |dx|, |dy|; t = animation time. Same order of overrides as the Verilog functions.
ZIG = np.array([-4, -2, 0, 2, 4, 2, 0, -2])


def fx_radius(ax, ay):
    return np.where(ax > ay, ax + (ay >> 1), ay + (ax >> 1))


def fx_projectile(sid, ax, ay, dx, dy, t, reverse):
    r = fx_radius(ax, ay)
    tail = (dx > 0) if reverse else (dx < 0)
    hit = np.zeros(ax.shape, bool)
    a = np.zeros(ax.shape, np.int64)
    c = np.full(ax.shape, 0xFFF, np.int64)

    def put(m, aa, cc):
        nonlocal hit, a, c
        hit = hit | m
        a = np.where(m, aa, a)
        c = np.where(m, cc, c)
    if sid == 1:
        put(r < 11, np.where(r < 6, 3, 1), np.where(r < 4, 0xFFF, 0xFC7))
        put(((ax < 2) & (ay < 16)) | ((ay < 2) & (ax < 16)) | ((ax == ay) & (ax < 8)), 3, 0xFFE)
        put(tail & (ax < 34) & (ay < 4) & ((dx & 7) != (t & 7)), np.where(ax < 20, 2, 1), 0xFB5)
    elif sid == 2:
        put(r < 18, np.where(r < 11, 3, np.where(r < 14, 2, 1)),
            np.where(r < 5, 0xFFF, np.where(r < 9, 0xFFB, np.where(r < 13, 0xFA4, 0xF52))))
        put(tail & (ax < 46) & (ay < 8) & (((ax & 7) ^ (t & 7)) > (ay & 7)), np.where(ax < 28, 2, 1),
            np.where(ay < 3, 0xFC6, 0xF63))
    elif sid == 3:
        put(ax + ay < 16, np.where(ax + ay < 11, 2, 1), 0x6CF)
        put(((ax < 2) & (ay < 22)) | ((ay < 2) & (ax < 18)) | ((ax == ay) & (ax < 13)), 3, 0xDFF)
        put(((ax == 8) & (ay < 4)) | ((ay == 8) & (ax < 4)) | ((ax + ay == 18) & ((ax & 3) == (t & 3))), 2, 0x8EF)
    elif sid == 4:
        z = ZIG[((dy >> 2) & 7) ^ (t & 7)]
        put((ay < 30) & (dx >= z - 3) & (dx <= z + 3), np.where(ax < 5, 3, 1), 0xFFF if t & 1 else 0xC9F)
        put(((ay == 10) | (ay == 11)) & (ax < 17), 2, 0xB8F)
        put(r < 10, 1, 0x85E)
    elif sid == 6:
        put(ax + ay < 12, np.where(ax + ay < 6, 3, 1), np.where(ax + ay < 4, 0xFDF, 0xA4E))
        put(((ax + ay >= 16) & (ax + ay < 19)) | ((ax + ay == 25) & (((dx & 7) ^ (dy & 7)) == (t & 7))), 2, 0xE8F)
        put(((ax == 0) | (ay == 0)) & (r < 28), 1, 0xB5F)
    elif sid == 7:
        put((ax < 58) & (ay < 10), np.where(ay < 3, 3, np.where(ay < 6, 2, 1)),
            np.where(ay < 2, 0xFFF, np.where(ay < 5, 0xFBF, 0xC5E)))
        put((ax < 48) & ((ay == 13) | (ay == 14)) & ((dx & 15) != (t & 15)), 1, 0xF8F)
    elif sid == 12:                                     # Stupefy: red stunning bolt (Spark shape)
        put(r < 11, np.where(r < 6, 3, 1), np.where(r < 4, 0xFFF, 0xF66))
        put(((ax < 2) & (ay < 16)) | ((ay < 2) & (ax < 16)) | ((ax == ay) & (ax < 8)), 3, 0xFCC)
        put(tail & (ax < 34) & (ay < 4) & ((dx & 7) != (t & 7)), np.where(ax < 20, 2, 1), 0xF33)
    elif sid == 13:                                     # Expelliarmus: scarlet bolt (Fireball shape)
        put(r < 18, np.where(r < 11, 3, np.where(r < 14, 2, 1)),
            np.where(r < 5, 0xFFF, np.where(r < 9, 0xFDD, np.where(r < 13, 0xF66, 0xD22))))
        put(tail & (ax < 46) & (ay < 8) & (((ax & 7) ^ (t & 7)) > (ay & 7)), np.where(ax < 28, 2, 1),
            np.where(ay < 3, 0xF88, 0xC22))
    elif sid == 8:
        put(r < 22, np.where(r < 14, 3, np.where(r < 18, 2, 1)),
            np.where(r < 7, 0x975, np.where(r < 11, 0xC96, np.where(r < 16, 0xFFC, 0xF73))))
        put(tail & (ax < 52) & (ay < 12) & (((dx & 7) ^ (dy & 7) ^ (t & 7)) > (ay & 7)), np.where(ax < 32, 2, 1),
            np.where(ay < 4, 0xFD8, 0xF64))
    return hit, a, c


def fx_impact(sid, ax, ay, dx, dy, rad, t):
    r = fx_radius(ax, ay)
    rim = rad
    hit = np.zeros(ax.shape, bool)
    a = np.zeros(ax.shape, np.int64)
    c0 = {1: 0xFFC, 2: 0xF84, 3: 0x9EF, 4: 0xDBF, 6: 0xE6F, 7: 0xF9F, 8: 0xFB6, FX_ID_FIZZLE: 0x999, 12: 0xF66, 13: 0xF55}.get(sid, 0x8EF)
    c = np.full(ax.shape, c0, np.int64)

    def put(m, aa, cc=None):
        nonlocal hit, a, c
        hit = hit | m
        a = np.where(m, aa, a)
        if cc is not None:
            c = np.where(m, cc, c)
    put((r + 4 >= rim) & (r < rim + 4), np.where((r + 1 >= rim) & (r < rim + 2), 3, 1))
    if rad < 24:
        put(r < 7, 3, 0xFFF)
    if sid == 3:
        put(((ax < 2) | (ay < 2) | (ax == ay)) & (r < rim + 14), 2, 0xCFF)
    elif sid == 4:
        z = ZIG[(dy >> 2) & 7]
        put((ay < rim + 12) & ((dx == z) | (dx == z + 1)), 3, 0xFFF)
    elif sid == 6:
        put(((ax + ay >= rim) & (ax + ay < rim + 3)) | ((ax == ay) & (r < rim)), 2)
    elif sid == 7:
        put((ay < 3) & (ax < rim + 24), 3, 0xFFF)
    else:
        put(((ax == ay) | (ax < 2) | (ay < 2)) & (r > rim) & (r < rim + 10), 2)
    put((r > rim + 5) & (r < rim + 20) & (((dx & 15) ^ (t & 15)) == 0) & ((dy & 7) == (t & 7)), 2)
    return hit, a, c


def fx_aura(sid, ax, ay, dx, dy, t):
    r = fx_radius(ax, ay)
    hit = np.zeros(ax.shape, bool)
    a = np.zeros(ax.shape, np.int64)
    c = np.full(ax.shape, 0x8EF, np.int64)

    def put(m, aa, cc):
        nonlocal hit, a, c
        hit = hit | m
        a = np.where(m, aa, a)
        c = np.where(m, cc, c)
    if sid in (0, FX_ID_VICTORY):
        ring, glint = (0x8EF, 0xFFF) if sid == 0 else (0xFD6, 0xFFE)
        put(((r >= 48) & (r < 54)) | ((r >= 60) & (r < 63)), np.where((r >= 49) & (r < 52), 3, 1), ring)
        put((r >= 52) & (r < 61) & (((dx & 15) ^ (dy & 15)) == (t & 15)), 2, glint)
    elif sid == 5:
        put(((ax < 5) & (ay < 31)) | ((ay < 5) & (ax < 25)), 3, 0xBFC)
        put((r >= 42) & (r < 46), 1, 0x5F9)
        put((ax < 43) & (ay < 62) & (((dx & 15) == 3) | ((dx & 15) == 4)) & (((dy & 15) + (t & 15)) < 2), 2, 0xAFF)
    elif sid == 9:
        put(((r >= 27) & (r < 33)) | ((r >= 47) & (r < 50)), np.where(r < 31, 2, 1), 0x8BF)
        put((ax + ay < 12) | ((ax + ay == 44) & (((dx & 7) ^ (t & 7)) == 0)), 3, 0xCEF)
    return hit, a, c


# ---------------------------------------------------------------- text layer
def ptag(p):
    return "P" + str(p + 1)


def num(v, fmt):
    return {"var": str(v), "w2": f"{v:>2}", "w3": f"{v:>3}", "z2": f"{v:02d}"}[fmt].replace(" ", FIGSP)


GRADE_CLR = {G_PERF: 1, G_EXC: 10, G_GOOD: 0, G_FAIL: 6}    # T_GOLD, T_CYAN, T_WHITE, T_BAD
TRAIT_TEXT = ["", " Static!", " Burn!", " Chill!", " Pierce!", " Cleansed!", " Curse!", " Pure!", " Recoil!"]


def duel_extra_ops(s):
    """v11.1: similarity after the cast line, effectiveness and trait after the hit line, elemental marks,
    statuses and unused potions under the status boxes (anchor 0 = right after the text before it)."""
    ops, k = [], s["msg_kind"]
    if k in (M_CAST, M_HIT, M_HIT_SH, M_HEAL, M_MANA, M_SHIELD):      # v12: grade and similarity of the cast
        g = s["msg_grade"]
        ops += [(21, 30, GRADE_CLR[g], "  " + GRADE_NAME[g] + " ", 0), (21, 42, T_LABEL, str(s["msg_sim"]), 0),
                (21, 45, T_LABEL, "% ", 0)]
    if k in (M_HIT, M_HIT_SH) and s["msg_e"]:
        ops.append((22, 40, T_GOLD if s["msg_e"] == 1 else T_DIM, " Effective!" if s["msg_e"] == 1 else " Resisted.", 0))
    if s["msg_t"] and k in (M_HIT, M_HIT_SH, M_HEAL):
        ops.append((22, 52, T_WARN, TRAIT_TEXT[s["msg_spell"]], 0))
    ecol = [T_WHITE, T_BAD, T_CYAN, T_BUSY, T_P2, T_WHITE]
    for p, row, col in ((1, 2, 4), (0, 13, 25)):
        if s["mark%d" % p]:
            ops.append((row, col, ecol[s["mark%d" % p]], ELEM_NAMES[s["mark%d" % p]]))
    scol, sname, scols = [T_BAD, T_CYAN, T_BUSY, T_P2, T_WARN], ["Burn ", "Chill ", "Static ", "Curse ", "Recoil "], \
        [0, 6, 12, 19, 25]
    for p, row, col0, px in ((1, 6, 2, 32), (0, 17, 0, 368)):     # (v12: P1 tags from slot 0, room for potions)
        st = s["stat%d" % p]
        on = [st & 3 != 0, st >> 2 & 1, st >> 4 & 1, st >> 5 & 1, st >> 3 & 1]
        for i in range(5):
            if on[i]:
                ops.append((row, col0 + scols[i], scol[i], sname[i], px))
    for p, row, col0, px in ((1, 6, 34, 32), (0, 17, 32, 368)):     # v12: potions left, 0..2 of each
        pot = s["pot%d" % p]
        if pot >> 2:
            ops.append((row, col0, T_GOOD, "+HP x%d " % (pot >> 2), px))
        if pot & 3:
            ops.append((row, col0 + 7, T_CYAN, "+MP x%d " % (pot & 3), px))
    return ops


def message_ops(s):
    """Ops of the two message lines (rows 21 and 22). Same order as msg_op() in the RTL."""
    k, a, sp, v, w = s["msg_kind"], s["msg_a"], s["msg_spell"], s["msg_v"], s["msg_w"]
    b = 1 - a
    name = NAMES[sp]
    cast = [(21, 2, T_WHITE, ptag(a)), (None, None, T_WHITE, " casts "), (None, None, T_WHITE, name),
            (None, None, T_WHITE, "!")]
    tries = [(21, 2, T_WHITE, ptag(a)), (None, None, T_WHITE, " tries "), (None, None, T_WHITE, name),
             (None, None, T_WHITE, "...")]
    if k == M_BEGIN:
        return [(21, 2, T_WHITE, "The duel begins!"), (22, 2, T_LABEL, "P1 goes first.")]
    if k == M_CAST:
        return cast
    if k == M_HIT:
        return cast + [(22, 2, T_BAD, ptag(b)), (None, None, T_BAD, " takes "), (None, None, T_BAD, str(v)),
                       (None, None, T_BAD, " damage!")]
    if k == M_HIT_SH:
        return cast + [(22, 2, T_BAD, "Shield blocks "), (None, None, T_BAD, str(w)), (None, None, T_BAD, "! "),
                       (None, None, T_BAD, ptag(b)), (None, None, T_BAD, " takes "), (None, None, T_BAD, str(v)),
                       (None, None, T_BAD, " damage.")]
    if k == M_HEAL:
        return cast + [(22, 2, T_GOOD, ptag(a)), (None, None, T_GOOD, " restores "), (None, None, T_GOOD, str(v)),
                       (None, None, T_GOOD, " HP!")]
    if k == M_MANA:
        return cast + [(22, 2, T_CYAN, ptag(a)), (None, None, T_CYAN, " gathers "), (None, None, T_CYAN, str(v)),
                       (None, None, T_CYAN, " MP!")]
    if k == M_SHIELD:
        return cast + [(22, 2, T_CYAN, "A shield guards "), (None, None, T_CYAN, ptag(a)),
                       (None, None, T_CYAN, "!")]
    if k == M_NO_MP:
        return tries + [(22, 2, T_WARN, "Not enough MP!")]
    if k == M_COOL:
        return tries + [(22, 2, T_WARN, name), (None, None, T_WARN, " is cooling down!")]
    if k == M_FAIL:                                   # v12: FAIL grade or an empty canvas
        if w:
            return [(21, 2, T_WHITE, ptag(a)), (None, None, T_WHITE, "'s spell fails!"),
                    (22, 2, T_WARN, "Nothing drawn - the turn passes.")]
        return [(21, 2, T_WHITE, ptag(a)), (None, None, T_WHITE, "'s spell fails!"),
                (22, 2, T_WARN, "Similarity "), (None, None, T_WARN, str(v)),
                (None, None, T_WARN, "% - no spell, the turn passes.")]
    if k in (M_POT_HP, M_POT_MP) and w:               # v12.1: drunk at full HP / MP (w 1), other player's (w 2)
        l1 = (": the potion is used." if w == 2 else "'s HP is already full." if k == M_POT_HP else
              "'s MP is already full.")
        l2 = "It is drunk in your next turn." if w == 2 else "The potion is used up."
        return [(21, 2, T_WHITE, ptag(a)), (None, None, T_WHITE, l1), (22, 2, T_WARN, l2)]
    if k in (M_BURN, M_POT_HP, M_POT_MP):
        c2 = {M_BURN: T_BAD, M_POT_HP: T_GOOD, M_POT_MP: T_CYAN}[k]
        l1 = {M_BURN: " is burning!", M_POT_HP: " drinks a healing potion!", M_POT_MP: " drinks a mana potion!"}[k]
        a2, b2 = {M_BURN: (" takes ", " burn damage."), M_POT_HP: (" restores ", " HP!"), M_POT_MP: (" gathers ", " MP!")}[k]
        return [(21, 2, T_WHITE, ptag(a)), (None, None, T_WHITE, l1), (22, 2, c2, ptag(a)), (None, None, c2, a2),
                (None, None, c2, str(v)), (None, None, c2, b2)]
    if k == M_KO:
        return [(21, 2, T_WHITE, ptag(b)), (None, None, T_WHITE, " is defeated!"), (22, 2, T_GOLD, ptag(a)),
                (None, None, T_GOLD, " wins the duel!")]
    if k == M_TIME:
        return [(21, 2, T_WHITE, "Round 20 is over!"), (22, 2, T_GOLD, ptag(a)), (None, None, T_GOLD, " wins on HP!")]
    if k == M_DRAW:
        return [(21, 2, T_WHITE, "Round 20 is over!"), (22, 2, T_GOLD, "It's a draw!")]
    return []


MENU = [1, 2, 3, 4, 5, 6, 7, 8, 9, 0]


def card_y0(s, k):
    return CARD_Y0 - (CARD_LIFT if s["menu_sel"] == k else 0)


def footer_layout(art):
    """key caps of the menu footer: (cap x0, cap width, key text x, action text x), centred on 320"""
    items, x = [], 0
    for key, act in FOOTER:
        kw = text_width(art, key) + 12
        items.append((x, kw, x + 6, x + kw + 6))
        x += kw + 6 + text_width(art, act) + 16
    off = 320 - ((x - 16) >> 1)
    return [(a + off, w, b + off, c + off) for a, w, b, c in items]


def at_x(row, slot, px, colour, text):
    """op of text starting at pixel column px"""
    return (row, slot, colour, text, px)


ART_CACHE = {}


def menu_ops(s):
    art = ART_CACHE["art"]
    ops = []
    for k in range(3):
        sel = s["menu_sel"] == k
        x0, y0 = CARD_X0[k], card_y0(s, k)
        r0, cx = y0 >> 4, x0 + CARD_W // 2
        sl = 20 * k                                        # each card has its own 20 slots of a row
        ops += [centre_op(art, r0 + 1, sl, x0 + 24, T_GOLD if sel else T_LABEL, str(k + 1)),
                centre_op(art, r0 + 7, sl, cx, T_WHITE, CARD_NAME[k])]
        ops += [centre_op(art, r0 + 9 + j, sl, cx, T_LABEL, t) for j, t in enumerate(CARD_LINES[k])]
        if sel:
            ops.append(centre_op(art, r0 + 13, sl, cx, T_GOLD, "CLICK TO BEGIN"))
    sl = 0
    for (key, act), (_, _, kx, ax) in zip(FOOTER, footer_layout(art)):
        ops += [at_x(FOOT_ROW, sl, kx, T_GOLD, key), at_x(FOOT_ROW, sl + len(key), ax, T_WHITE, act)]
        sl += len(key) + len(act)
    return ops


def divider(img, x, y, line_y, x0, x1):
    """Gold 2 px divider on rows line_y-1, line_y from x0 to x1, with a diamond at x 320."""
    dd = np.abs(x - 320) + np.abs(y - line_y)
    img = np.where(((y == line_y) | (y == line_y - 1)) & (x >= x0) & (x < x1), C_ORN, img)
    img = np.where(dd <= 6, C_ORN_HI, img)
    return np.where(dd <= 2, C_WHITE, img)


def corner_gold(img, frame, x, y, x0, y0, x1, y1):
    """UI kit: the frame pixels within 10 px of a corner of the box [x0,x1)x[y0,y1) turn gold."""
    zone = ((x < x0 + 10) | (x >= x1 - 10)) & ((y < y0 + 10) | (y >= y1 - 10))
    return np.where(frame & zone, C_ORN, img)


def bevel(c, top, bottom, tick=False):
    """UI kit: bars are lit on their top row, shaded on the bottom row, ticks are darker."""
    c = np.where(top, blend(c, C_WHITE, 1), np.where(bottom, blend(c, 0x000, 1), c))
    return np.where(tick, blend(c, 0x000, 2), c)


def plaque(img, x, y, x0, y0, x1, y1, outer):
    """UI v3 panel frame on the box [x0,x1)x[y0,y1): ring 0 in the state colour, ring 1 deep ink,
    ring 2 gold, gold corner caps (cx+cy <= 4). Returns the picture and the frame mask (m < 3)."""
    lx, ly = x - x0, y - y0
    cx, cy = np.minimum(lx, x1 - 1 - x), np.minimum(ly, y1 - 1 - y)
    inside = (lx >= 0) & (x < x1) & (ly >= 0) & (y < y1)
    m = np.minimum(cx, cy)
    fr = inside & (m < 3)
    c = np.where(cx + cy <= 4, C_GOLD_L, np.where(m == 0, outer, np.where(m == 1, C_INK_DEEP, C_GOLD)))
    return np.where(fr, c, img), fr


def parch_strip(img, x, y, x0, y0, x1, y1):
    """parchment strip on [x0,x1)x[y0,y1) with burnt edges and cut corners; returns picture, mask"""
    lx, ly = x - x0, y - y0
    cx, cy = np.minimum(lx, x1 - 1 - x), np.minimum(ly, y1 - 1 - y)
    on = (lx >= 0) & (x < x1) & (ly >= 0) & (y < y1) & (cx + cy >= 3)
    return np.where(on, parchment(x, y, np.minimum(cx, cy)), img), on


DIVIDER_Y = {SCR_MENU: (441,), SCR_DUEL: (21,), SCR_PRACTICE: (48,), SCR_DEFENCE: (33,), SCR_LEVEL: (441,)}
SET_PANEL, SET_DIV_Y = (32, 24, 608, 456), 56          # v12 settings / manual: parchment panel, gold divider


def dividers(img, s, x, y):
    for ly in DIVIDER_Y[s["screen"]]:
        img = divider(img, x, y, ly, 64, 576)
    return img


def parch_tone(x, y):
    """hash of the position -> parchment tone (fine paper grain): h = 7*x[4:1] + 11*y[4:1] + 5*(x[7:4]^y[7:4])"""
    h = (((x >> 1) & 15) * 7 + ((y >> 1) & 15) * 11 + (((x >> 4) ^ (y >> 4)) & 15) * 5) & 15
    return PARCH_T[np.where(h < 2, 2, np.where(h < 5, 1, 0))]


PARCH_T = np.array(PARCH)


def parchment(x, y, m):
    """parchment colour at edge distance m: burnt rim, scorched band, mottled paper"""
    p = parch_tone(x, y)
    return np.where(m < 2, C_BURNT_D, np.where(m < 5, blend(p, C_BURNT, 2), np.where(m < 10, blend(p, C_BURNT, 1), p)))


def render_menu_ui(img, s, art, x, y):
    """Start menu interface (UI v3, parchment cards) as ONE interface layer per pixel (mode, colour),
    exactly like the RTL: um 1 = 3/4 colour, 2 = opaque, 3 = 1/4 colour; later layers replace earlier
    ones. Returns the picture and the parchment mask (text there uses the ink palette)."""
    idle = s["idle_t"]
    um = np.zeros(x.shape, np.int64)
    uc = np.zeros(x.shape, np.int64)

    def put(mask, mode, colour):
        nonlocal um, uc
        um = np.where(mask, mode, um)
        uc = np.where(mask, colour, uc)
    put(y < 104, np.where(y < 56, 1, 3), C_INKBG)            # dark sky behind the title
    put(y >= FOOT_Y0, 1, C_INKBG)                            # footer band
    for i, (sx, sy) in enumerate(STARS):                      # twinkling stars
        ph = ((idle >> 2) + 9 * i) & 15
        sz = (ph >> 1) if ph < 8 else ((15 - ph) >> 1)
        dx, dy = x - sx, y - sy
        on = (sz > 0) & (((dx == 0) & (np.abs(dy) <= sz)) | ((dy == 0) & (np.abs(dx) <= sz)))
        put(on, 2, np.where((dx == 0) & (dy == 0), C_WHITE, C_ORN_HI))
    parch = np.zeros(x.shape, bool)
    pulse = (31 - (idle & 31)) if idle & 32 else (idle & 31)
    reach = 3 + (pulse >> 2)
    mk = np.where(x < 216, 0, np.where(x < 424, 1, 2))      # card of this x range
    for k in range(3):
        sel = s["menu_sel"] == k
        x0, y0 = CARD_X0[k], card_y0(s, k)
        lx, ly = x - x0, y - y0
        rng = mk == k
        inside = (lx >= 0) & (lx < CARD_W) & (ly >= 0) & (ly < CARD_H)
        cx, cy = np.minimum(lx, CARD_W - 1 - lx), np.minimum(ly, CARD_H - 1 - ly)
        card = inside & (cx + cy >= 6)
        put(rng & (lx >= 5) & (lx < CARD_W + 5) & (ly >= 6) & (ly < CARD_H + 6) & ~card, 1, 0x000)  # drop shadow
        if sel:                                              # breathing glow around the lifted card
            ox = np.maximum(np.maximum(-lx, lx - (CARD_W - 1)), 0)
            oy = np.maximum(np.maximum(-ly, ly - (CARD_H - 1)), 0)
            dg = np.maximum(ox, oy)
            put(rng & ~inside & (dg >= 1) & (dg <= reach), np.where(dg <= 2, 1, 3), C_GOLD_L)
        m = np.minimum(cx, cy)
        c = parchment(x, y, m)
        dd = np.abs(lx - 96) + np.abs(ly - 132)
        rule = (m == 7) | ((ly == 132) & (lx >= 48) & (lx < 144)) | (dd <= 3)
        c = np.where(rule, C_GOLD_D if sel else C_BURNT, c)
        bob = 2 if (sel and idle & 16) else 0                 # icon (64x64, 2-bit coverage)
        ix, iy = lx - 64, ly - 36 + bob
        ion = (ix >= 0) & (ix < 64) & (iy >= 0) & (iy < 64) & (s["screen"] == SCR_MENU)   # no icons on level cards
        icov = np.where(ion, art.icons[np.clip(k * 4096 + iy * 64 + ix, 0, 12287)], 0)
        c = np.where(icov > 0, blend(c, C_ICON[0], icov), c)
        if not sel:
            c = blend(c, C_INKBG, 1)
        r = octd(lx - 24, ly - 23)                            # wax seal with the mode number
        seal = r < 14
        c = np.where(seal, np.where(r >= 12, C_CRIMSON_D, C_CRIMSON if sel else 0x822), c)
        rib = np.zeros(x.shape, bool)
        if sel:                                              # ribbon of the selected card
            dyc = np.abs(2 * ly - 435) >> 1
            rib = (ly >= 206) & (ly < 230) & (lx >= 30 - dyc) & (lx < 162 + dyc)
            c = np.where(rib, np.where((ly == 206) | (ly == 229), C_CRIMSON_D, C_CRIMSON), c)
        put(rng & (card | rib), 2, c)
        parch |= rng & card & ~seal & ~rib
    for x0, kw, _, _ in footer_layout(art):                 # key caps behind the control names
        kx, ky = x - x0, y - FOOT_CAP_Y0
        kcx, kcy = np.minimum(kx, kw - 1 - kx), np.minimum(ky, FOOT_CAP_H - 1 - ky)
        on = (kx >= 0) & (kx < kw) & (ky >= 0) & (ky < FOOT_CAP_H) & (kcx + kcy >= 2)
        put(on, 2, np.where((kcx == 0) | (kcy == 0) | (kcx + kcy == 2), C_GOLD_D, C_KEYCAP))
    # title (2-bit ROM) with a 2 px shadow read through the second port
    tx, ty = x - TITLE_X, y - TITLE_Y
    tin = (tx >= 0) & (tx < TITLE_W) & (ty >= 0) & (ty < TITLE_H) & (s["screen"] == SCR_MENU)
    tcov = np.where(tin, art.title[np.clip(ty * TITLE_W + tx, 0, TITLE_W * TITLE_H - 1)], 0)
    sx, sy = tx - 2, ty - 2
    sin = (sx >= 0) & (sx < TITLE_W) & (sy >= 0) & (sy < TITLE_H) & (s["screen"] == SCR_MENU)
    scov = np.where(sin, art.title[np.clip(sy * TITLE_W + sx, 0, TITLE_W * TITLE_H - 1)], 0)
    put(scov > 0, np.where(scov >= 2, 1, 3), 0x000)
    tcol = np.where(ty < 30, C_TTL_HI, np.where(ty < TITLE_SPLIT, C_TTL_LO, C_TTL_SUB))
    put(tcov > 0, np.array([0, 3, 1, 2])[tcov], tcol)
    for ly_ in DIVIDER_Y[SCR_MENU]:                          # UI kit divider, over everything
        dd = np.abs(x - 320) + np.abs(y - ly_)
        put(((y == ly_) | (y == ly_ - 1)) & (x >= 64) & (x < 576), 2, C_ORN)
        put(dd <= 6, 2, C_ORN_HI)
        put(dd <= 2, 2, C_WHITE)
    img = np.where(um == 2, uc, np.where(um == 1, blend(img, uc, 2), np.where(um == 3, blend(img, uc, 1), img)))
    return img, parch


def octd(dx, dy):
    a, b = np.abs(dx), np.abs(dy)
    mx, mn = np.maximum(a, b), np.minimum(a, b)
    return mx + (mn >> 2) + (mn >> 3)


def practice_ops(s):
    ops = [(1, 2, T_GOLD, "Rune Practice"), (1, 16, T_LABEL, "Handwriting recognition"), (4, 25, T_LABEL, "Result")]
    if s["cnn_busy"]:
        ops.append((13, 25, T_BUSY, "Working..."))
    elif s["empty"]:
        ops.append((13, 25, T_WARN, "Canvas empty"))
    elif s["result_valid"]:
        ops.append((13, 25, T_GOOD, "Recognised"))
    else:
        ops.append((13, 25, T_IDLE, "Draw a digit"))
    if s["result_valid"]:
        ops += [(14, 25, T_LABEL, "Spell "), (None, None, T_CYAN, NAMES[s["prediction"]])]
    ops.append((18, 25, T_LABEL, "Mouse OK") if s["mouse_ready"] else (18, 25, T_WARN, "No mouse"))
    ops += [(19, 25, T_LABEL, "CNN input"), (27, 1, T_HELP, "L: draw  R: clear  M or BTNC: recognise"),
            (28, 1, T_HELP, "SW7: settings  BTNR: menu")]
    if s["result_valid"]:                             # v12: similarity and grade of this recognition
        g = grade_of(s["rec_sim"])
        ops += [(15, 25, T_LABEL, "Similarity "), (None, None, T_WHITE, str(s["rec_sim"])),
                (None, None, T_WHITE, "% "), (None, None, GRADE_CLR[g], "  " + GRADE_NAME[g] + " ")]
    return ops


def page_index(s):
    """v12 static page shown (ui_pages.py), or None"""
    if s["settings"]:
        return s["set_page"] if s["set_manual"] else ui_pages.PG_SET_GAME + s["set_sel"] if s["set_ingame"] \
            else ui_pages.PG_SET_MENU
    if s["screen"] == SCR_LEVEL:
        return ui_pages.PG_LEVEL + s["menu_sel"]
    return None


def text_ops(s):
    """All text of the screen as (row, col or None = continue, colour, string)."""
    pg = page_index(s)
    if pg is not None:
        return ui_pages.page_ops(pg)
    if s["screen"] == SCR_MENU:
        return menu_ops(s)
    if s["screen"] == SCR_PRACTICE:
        return practice_ops(s)
    if s["screen"] == SCR_DEFENCE:
        return defence_render.defence_ops(s)
    art = ART_CACHE["art"]
    ops = [(0, 1, T_GOLD, "Harry Potter: Duel Night"),
           (0, 28, T_LABEL, "Round ", 628 - text_width(art, "Round 00/20")),
           (None, None, T_WHITE, num(s["round"], "z2")), (None, None, T_LABEL, "/20")]
    for p, row, col in ((1, 2, 2), (0, 13, 23)):
        ops.append((row, col, (T_P1, T_P2)[p], ptag(p)))
        if s["shield%d" % p]:
            ops.append((row, col + 8, T_CYAN, NAMES[0]))
        ops += [(row + 1, col, T_LABEL, "HP"), (row + 1, col + 11, T_WHITE, num(s["hp%d" % p], "w3")),
                (row + 2, col, T_LABEL, "MP"), (row + 2, col + 11, T_WHITE, num(s["mp%d" % p], "w2"))]
    ops += message_ops(s)
    ops += duel_extra_ops(s)
    p = s["player"]
    if s["over"]:
        ops.append((24, 2, T_GOLD, "Press BTNR for the menu"))
    elif s["ready"]:
        ops += [(24, 2, (T_P1, T_P2)[p], ptag(p)), (None, None, (T_P1, T_P2)[p], "'s turn - draw a rune:  ")]
    else:
        ops.append((24, 2, T_DIM, "Casting..."))
    cd, av = s["cd%d" % p], s["avail%d" % p]
    for i, sp in enumerate(MENU):
        row, col = 25 + i % 5, 2 + 19 * (i // 5)
        if s["over"]:
            colour = T_DIM
        elif cd[sp]:
            colour = T_BAD
        elif av[sp]:
            colour = T_WHITE
        else:
            colour = T_DIM
        dcol = T_GOLD if colour == T_WHITE else colour
        ops += [(row, col, dcol, str(sp)), (row, col + 2, colour, NAMES[sp]),
                (row, col + 11, colour, str(s["cost"][sp])), (None, None, colour, "MP")]
        if cd[sp]:
            ops += [(row, col + 15, colour, "CD"), (None, None, colour, str(cd[sp]))]
    if s["ready"] and not s["over"]:                  # v12: drawing time left (s.t), anchored after the header
        t = s["draw_t"]
        sec = 2 if t >= 120 else 1 if t >= 60 else 0
        tenth = ((t - 60 * sec) * 43) >> 8
        tc = T_BAD if (s["draw_on"] and t < 40) or (not s["draw_on"] and t == 0) else T_GOLD
        ops += [(24, 30, tc, str(sec), 0), (24, 31, tc, ".", 0), (24, 32, tc, str(tenth), 0),
                (24, 33, tc, " s left", 0)]
    return ops


def text_grid(s):
    """The painter's character map: 30 rows x 64 slots of (char, colour, anchor). An op is
    (row, slot, colour, text) - anchored at pixel 16*slot, as the v8 layout - or
    (row, slot, colour, text, px) anchored at pixel px; row None continues the previous op.
    The first character of an anchored op carries the anchor (valid flag + pixel x)."""
    chars = np.zeros((30, 64), np.int64)
    colours = np.zeros((30, 64), np.int64)
    anchor = np.full((30, 64), -1, np.int64)
    row = col = 0
    for op in text_ops(s):
        r, c, colour, text = op[:4]
        if r is not None:
            row, col = r, c
        px = (op[4] if len(op) > 4 else 16 * c) if r is not None else -1
        for i, ch in enumerate(text):
            if col < 64:
                chars[row, col] = ord(ch)
                colours[row, col] = colour
                anchor[row, col] = px if i == 0 else -1
            col += 1
    return chars, colours, anchor


def text_width(art, text):
    return int(sum(art.fw[ord(ch)] for ch in text))


def centre_op(art, row, slot, cx, colour, text):
    """op of text centred on pixel column cx"""
    return (row, slot, colour, text, cx - (text_width(art, text) >> 1))


def layout(art, s):
    """Line layout engine (rtl: the layout builder): every text row is set proportionally. The slots
    of a row are read in order; an anchored character moves the pen to its anchor (or leaves it where
    the previous text ended, if that is further right); each character takes its advance width.
    Returns code, colour, glyph column for each of the 30 x 640 positions (code 0 = nothing)."""
    chars, colours, anchor = text_grid(s)
    code = np.zeros((30, 640), np.int64)
    colour = np.zeros((30, 640), np.int64)
    gx = np.zeros((30, 640), np.int64)
    for r in range(30):
        pen = 0
        for c in range(64):
            ch = int(chars[r, c])
            if ch == 0:
                continue
            if anchor[r, c] >= 0:
                pen = max(pen, int(anchor[r, c]))
            w = int(art.fw[ch])
            for k in range(w):
                if pen + k < 640:
                    code[r, pen + k], colour[r, pen + k], gx[r, pen + k] = ch, colours[r, c], k
            pen += w
    return code, colour, gx


def cov16(art, code, gx, gy):
    """2-bit coverage of the 16x16 font (code 0..31 empty)"""
    return np.where(code >= 32, art.font16[(np.clip(code, 0, 127) << 8) | (np.clip(gy, 0, 15) << 4) | np.clip(gx, 0, 15)], 0)


def mono_cov(art, code, sgx, sgy):
    """a glyph centred in a 16-wide cell (badge digits, banner letters, the big result digit)"""
    w = art.fw[np.clip(code, 0, 127)]
    g = sgx - ((16 - w) >> 1)
    return np.where((g >= 0) & (g < w), cov16(art, code, g, sgy), 0)


SHADOW_FREE = (1 << T_CREAM)           # text colours drawn without the drop shadow


# ---------------------------------------------------------------- renderer
def avg(a, b):
    """Per-channel average of two 12-bit colours."""
    return ((((a >> 8) & 15) + ((b >> 8) & 15)) >> 1 << 8) | ((((a >> 4) & 15) + ((b >> 4) & 15)) >> 1 << 4) | \
        (((a & 15) + (b & 15)) >> 1)


def blend(back, front, alpha):
    """Yichun's v7_blend: alpha 0 back, 1 = 1/4 front, 2 = 3/4 front, 3 front (per channel, truncating)."""
    out = 0
    for sh in (8, 4, 0):
        b, f = (back >> sh) & 15, (front >> sh) & 15
        mix = np.where(alpha == 1, (3 * b + f) >> 2, np.where(alpha == 2, (3 * f + b) >> 2, np.where(alpha == 3, f, b)))
        out = out | (mix << sh)
    return out


def glyph_bits(art, code, gx, gy):
    glyph = np.where(code >= 32, code - 32, 0)
    return (code >= 32) & (((art.font[glyph * 8 + gy] >> gx) & 1) == 1)


def text_layer(img, s, art, y, x, parch=None, sub=None):
    """Text over the picture: 1 px drop shadow (light colours, not on parchment), then the glyph
    blended by its 2-bit coverage. parch: pixels on parchment use the ink palette. sub: optional
    (mask, code, sgx, sgy, colour index) of a big/centred glyph that replaces the painter text."""
    code, colour, gx = layout(art, s)
    r, gy = y >> 4, y & 15
    c0, k0, g0 = code[r, x], colour[r, x], gx[r, x]
    xm = np.maximum(x - 1, 0)
    c1, k1, g1 = np.where(x > 0, code[r, xm], 0), colour[r, xm], gx[r, xm]
    if parch is None:
        parch = np.zeros(x.shape, bool)
    cov = cov16(art, c0, g0, gy)
    scov = np.where((gy > 0) & ~parch & (((SHADOW_FREE >> k1) & 1) == 0), cov16(art, c1, g1, gy - 1), 0)
    if sub is not None:
        m, scode, sgx, sgy, sk = sub
        cov = np.where(m, mono_cov(art, scode, sgx, sgy), cov)
        scov = np.where(m, 0, scov)
        k0 = np.where(m, sk, k0)
    tc = np.where(parch, art.pal_ink[k0], art.pal_text[k0])
    img = np.where(scov > 0, blend(img, 0x000, np.minimum(scov, 2)), img)
    return np.where(cov > 0, blend(img, tc, cov), img)


def background(art, scene, xs, y):
    """Bilinear x4 sample of a 160x120 scene at screen x (already shifted) and y."""
    u, v = xs >> 2, y >> 2
    xe, xo = (u >> 1) + ((u & 1) & (u != BG_W - 1)), u >> 1
    ye, yo = (v >> 1) + ((v & 1) & (v != BG_H - 1)), v >> 1
    fx = np.where(u == BG_W - 1, 4, np.where(u & 1, 4 - (xs & 3), xs & 3))
    fy = np.where(v == BG_H - 1, 4, np.where(v & 1, 4 - (y & 3), y & 3))
    base = scene * BG_SCENE
    cols = [art.bgpal[scene * 16 + art.bg[b][base + yy * 80 + xx]]
            for b, (yy, xx) in enumerate(((ye, xe), (ye, xo), (yo, xe), (yo, xo)))]
    out = 0
    for sh in (8, 4, 0):
        a, b, c, d = [(k >> sh) & 15 for k in cols]
        h0, h1 = a * (4 - fx) + b * fx, c * (4 - fx) + d * fx
        out = out | ((((h0 * (4 - fy) + h1 * fy + 8) >> 4) & 15) << sh)
    return out


def sprite(art, img, inside, addr, palbase, tint=0):
    """Alpha-blend sprite pixels (pen/coverage ROM) where inside."""
    a = np.where(inside, addr, 0)
    pen, cov = art.spr[a], art.cov[a]
    col = art.spal[palbase + pen]
    if tint:
        col = avg(col, TINT_COL[tint])
    return np.where(inside & (cov != 0), blend(img, col, cov), img)


def effect(img, fx, xs, y, region):
    kind, sid, (cx, cy), rad, t, rev = fx
    dx, dy = xs - cx, y - cy
    box = region & (dx >= -FX_HALF) & (dx < FX_HALF) & (dy >= -FX_HALF) & (dy < FX_HALF)
    ax, ay = np.abs(dx), np.abs(dy)
    if kind == FX_PROJ:
        hit, a, c = fx_projectile(sid, ax, ay, dx, dy, t, rev)
    elif kind == FX_IMPACT:
        hit, a, c = fx_impact(sid, ax, ay, dx, dy, rad, t)
    else:
        hit, a, c = fx_aura(sid, ax, ay, dx, dy, t)
    return np.where(box & hit, blend(img, c, a), img)


def render_practice(s, art):
    y, x = np.mgrid[0:480, 0:640]
    idle = s["idle_t"]
    img = background(art, SC_PRACTICE, x, y)
    fire = (((img >> 8) & 15) > 9) & (((img >> 4) & 15) > 6) & ((img & 15) < 7)
    if idle & 16:
        img = np.where(fire, blend(img, C_FIRE, 1), img)
    img = np.where(y < 48, blend(img, C_HEADER, 2), img)
    panel = ((x >= 392) & (x < 632) & (y >= 56) & (y < 420)) | ((x >= 8) & (x < 632) & (y >= 424) & (y < 472))
    img = np.where(panel, blend(img, C_UI_BG, 2), img)
    img, _ = plaque(img, x, y, 392, 56, 632, 420, C_GOLD_D)
    img, _ = plaque(img, x, y, 8, 424, 632, 472, C_GOLD_D)
    # drawing canvas: 28x28 cells of 12 px at (32,64) with grid and cursor
    ncx, ncy = x - 32, y - 64
    cv_in = (ncx >= 0) & (ncx < 336) & (ncy >= 0) & (ncy < 336)
    cv_fr = (x >= 30) & (x < 370) & (y >= 62) & (y < 402) & ~cv_in
    cx, cy = (ncx * 171) >> 11, (ncy * 171) >> 11
    grid = ((ncx - 12 * cx) == 0) | ((ncy - 12 * cy) == 0)
    bm = np.asarray(s["bitmap"]).reshape(28, 28)
    ink = bm[np.clip(cy, 0, 27), np.clip(cx, 0, 27)] == 1
    dx, dy = x - (44 + 6 * s["cursor_x"]), y - (76 + 6 * s["cursor_y"])
    arm = lambda v: ((v >= -10) & (v <= -3)) | ((v >= 2) & (v <= 9))
    cur = (arm(dx) & ((dy == -1) | (dy == 0))) | (arm(dy) & ((dx == -1) | (dx == 0)))
    cur &= bool(s["mouse_ready"])
    img, _ = plaque(img, x, y, 29, 61, 371, 403, C_FRAME)
    img = np.where(cv_in, np.where(cur, C_CURSOR, np.where(ink, C_INK, np.where(grid, C_GRID, C_CANVAS))), img)
    # result box with the big digit (glyph x12)
    bx_in = (x >= 402) & (x < 510) & (y >= 86) & (y < 194)
    bx_fr = (x >= 400) & (x < 512) & (y >= 84) & (y < 196) & ~bx_in
    dig = (x >= 408) & (x < 504) & (y >= 92) & (y < 188)
    gx, gy = ((x - 408) * 171) >> 10, ((y - 92) * 171) >> 10      # 16x16 glyph at x6
    code = (48 + s["prediction"]) if s["result_valid"] else 45
    img, _ = plaque(img, x, y, 399, 83, 513, 197, C_FRAME)
    img = np.where(bx_in, C_CANVAS, img)
    # thumbnail of the image the CNN received (3 px cells)
    th_in = (x >= 402) & (x < 486) & (y >= 324) & (y < 408)
    th_fr = (x >= 400) & (x < 488) & (y >= 322) & (y < 410) & ~th_in
    tx, ty = ((x - 402) * 171) >> 9, ((y - 324) * 171) >> 9
    cnn = np.asarray(s["cnn_input"]).reshape(28, 28)
    img, _ = plaque(img, x, y, 399, 321, 489, 411, C_FRAME)
    img = np.where(th_in, np.where(cnn[np.clip(ty, 0, 27), np.clip(tx, 0, 27)] == 1, C_INK, C_CANVAS), img)
    img = dividers(img, s, x, y)
    return text_layer(img, s, art, y, x, None,
                      (dig, code, gx, gy, T_GOOD if s["result_valid"] else T_DIGIT_DIM))


def render_settings(s, art):
    """v12 settings list / game manual (SW7): the castle behind a dark veil, a parchment panel with burnt
    edges (as the message strips: edge distance clipped to 15, corners cut), a gold divider under the title."""
    y, x = np.mgrid[0:480, 0:640]
    idle = s["idle_t"]
    wave = ((idle >> 1) + (y >> 3)) & 63
    wave = np.where(wave & 32, 63 - wave, wave)
    bx = np.where(y >= 256, np.clip(x + ((wave >> 3) & 3) - 2, 0, 639), x)
    img = background(art, SC_MENU, bx, y)
    x0, y0, x1, y1 = SET_PANEL
    cx = np.minimum(np.minimum(x - x0, x1 - 1 - x), 15)
    cy = np.minimum(np.minimum(y - y0, y1 - 1 - y), 15)
    inside = (x >= x0) & (x < x1) & (y >= y0) & (y < y1)
    on = inside & (cx + cy >= 3)
    img = np.where(on, parchment(x, y, np.minimum(cx, cy)), blend(img, C_INKBG, 2))
    img = divider(img, x, y, SET_DIV_Y, 64, 576)
    parch = on
    if not s["set_manual"]:                            # v12 settings: the options are buttons
        sel = s["set_sel"] if s["set_ingame"] else 0
        for k in range(2 if s["set_ingame"] else 1):
            bx0, bx1, by0, by1 = ui_pages.BTN_X0, ui_pages.BTN_X1, ui_pages.BTN_Y0[k], ui_pages.BTN_Y0[k] + ui_pages.BTN_H
            bcx = np.minimum(np.minimum(x - bx0, bx1 - 1 - x), 15)
            bcy = np.minimum(np.minimum(y - by0, by1 - 1 - y), 15)
            bon = (x >= bx0) & (x < bx1) & (y >= by0) & (y < by1) & (bcx + bcy >= 3)
            edge = (np.minimum(bcx, bcy) < 2) | (bcx + bcy < 5)
            col = np.where(edge, C_GOLD_L if k == sel else C_GOLD_D, C_CRIMSON if k == sel else C_INKBG)
            img = np.where(bon, col, img)
            parch = parch & ~bon
    return text_layer(img, s, art, y, x, parch)


GRADE_BANNER = {G_PERF: "PERFECT!", G_EXC: "EXCELLENT!", G_GOOD: "GOOD", G_FAIL: "FAIL"}
GRADE_BANNER_CLR = {G_EXC: T_CYAN, G_GOOD: T_WHITE, G_FAIL: T_BAD}


def grade_banner(s):
    """v12: the grade of the cast in big letters while its animation plays (FAIL: its fizzle), or None"""
    if s["screen"] != SCR_DUEL:
        return None
    if s["anim_kind"] == A_SPELL and s["anim_t"] < 72:
        return s["msg_grade"]
    if s["anim_kind"] == A_FIZZLE and s["msg_kind"] == M_FAIL:
        return G_FAIL
    return None


def render(s, art):
    if s["settings"]:
        return render_settings(s, art)
    if s["screen"] == SCR_PRACTICE:
        return render_practice(s, art)
    if s["screen"] == SCR_DEFENCE:
        return defence_render.render_defence(s, art, sys.modules[__name__])
    menu = s["screen"] in (SCR_MENU, SCR_LEVEL)
    d = derive(s, art)
    idle = s["idle_t"]
    y, x = np.mgrid[0:480, 0:640]
    xs = np.clip(x - d["shk"], 0, 639)                    # shaken x (duel, meteor impact)
    if menu:                                              # lake: rippling reflection below y 256
        wave = ((idle >> 1) + (y >> 3)) & 63
        wave = np.where(wave & 32, 63 - wave, wave)
        bx = np.where(y >= 256, np.clip(x + ((wave >> 3) & 3) - 2, 0, 639), x)
        img = background(art, SC_MENU, bx, y)
    else:
        img = background(art, SC_DUEL, xs, y)
        glow = (y > 224) & ((img & 15) > ((img >> 8) & 15) + 1) & (((img >> 4) & 15) > 3)
        if idle & 32:
            img = np.where(glow, blend(img, C_GLOW, 1), img)
        if d["flash"]:
            img = avg(img, C_FLASH)
    if menu:
        for b, (bx0, by0) in enumerate(BOAT_POS):
            lx, ly = x - bx0, y - (by0 + d["boat_bob"][b])
            inside = (lx >= 0) & (lx < 2 * BOAT_W) & (ly >= 0) & (ly < 2 * BOAT_H)
            img = sprite(art, img, inside, BOAT_BASE + b * 2048 + (ly >> 1) * BOAT_W + (lx >> 1), 32 + 16 * b)
        img, parch = render_menu_ui(img, s, art, x, y)
        return text_layer(img, s, art, y, x, parch)
    # ---- duel: platforms, characters, shields, spell effect (arena only)
    arena = y < ARENA_H
    for p, ew, hh, edge in ((0, EW1, 16, 12), (1, EW2, 12, 9)):
        pcx, pcy, ring = PLATFORM[p]
        ax, ay = np.abs(xs - pcx), np.abs(y - pcy)
        w = np.array(ew + [0])[np.minimum(ay, hh)]
        on = (ay < hh) & (ax < w)
        img = np.where(on, np.where((ax + 4 >= w) | (ay > edge), ring, C_PLAT_FILL), img)
    for p in (1, 0):                                      # P1 (near) drawn last, on top
        x0, y0 = P_X0[p] + d["dx"][p], P_Y0[p] + d["bob"][p] + d["sink"][p]
        lx, ly = xs - x0, y - y0
        inside = (lx >= 0) & (lx < P_BW[p]) & (ly >= 0) & (ly < P_BH[p]) & (y < P_CLIP[p]) & (not d["hide"][p]) & arena
        if p == 0:
            sx, sy = lx, ly
        else:
            sx, sy = (SPR_W - 1) - ((np.clip(lx, 0, 127) * 683) >> 9), (np.clip(ly, 0, 255) * 683) >> 9
        img = sprite(art, img, inside, p * SPR_N + np.clip(sy, 0, SPR_H - 1) * SPR_W + np.clip(sx, 0, SPR_W - 1),
                     16 * p, d["tint"][p])
    for p in (0, 1):
        if d["sh_on"][p] or d["sh_flash"][p]:
            dist = octdist(xs - CENTER[p][0], y - CENTER[p][1])
            r = SHIELD_R[p]
            if d["sh_on"][p]:
                img = np.where(arena & (dist < r - 3) & (((xs ^ y) & 1) == 0), avg(img, C_SHIELD_FILL), img)
            img = np.where(arena & (dist >= r - 3) & (dist < r + 1), C_WHITE if d["sh_flash"][p] else C_SHIELD_RING,
                           img)
    if d["fx"] is not None:
        img = effect(img, d["fx"], xs, y, arena)
    # ---- duel interface
    g = grade_banner(s)
    if g is not None:                                  # v12: see-through band behind the grade banner
        band = (y >= 168) & (y < 216) & ~((x >= 352) & (x < 608) & (y >= 200))
        img = np.where(band, blend(img, C_UI_BG, 2), img)
    img = np.where(y < 20, blend(img, C_BAND, 2), img)
    img = np.where(y >= ARENA_H, blend(img, C_UI_BG, 2), img)
    for p in (0, 1):
        bx, by = BOX[p]
        inner = (x >= bx + 3) & (x < bx + 253) & (y >= by + 3) & (y < by + 61)
        active = s["player"] == p and not s["over"]
        img = np.where(inner, blend(img, C_BOX_FILL, 2), img)
        img, _ = plaque(img, x, y, bx, by, bx + 256, by + 64, C_PLAYER[p] if active else C_FRAME_DIM)
        hp = s["hp%d" % p]
        fill = (hp * 369) >> 8
        hp_col = C_HP_GOOD if hp * 2 > 100 else (C_HP_MID if hp * 5 > 100 else C_HP_LOW)
        hb = (x >= BAR_X[p]) & (x < BAR_X[p] + 144) & (y >= by + 28) & (y < by + 36)
        hx = x - BAR_X[p]
        img = np.where(hb, bevel(np.where(hx < fill, hp_col, C_BAR_EMPTY), y == by + 28, y == by + 35,
                                 (hx == 36) | (hx == 72) | (hx == 108)), img)
        mx = x - BAR_X[p]
        mb = (mx >= 0) & (mx < 140) & (y >= by + 44) & (y < by + 52) & ((mx % 14) < 12)
        img = np.where(mb, bevel(np.where(mx // 14 < s["mp%d" % p], C_MP, C_BAR_EMPTY), y == by + 44, y == by + 51), img)
    img, parch = parch_strip(img, x, y, 8, 324, 632, 372)
    menu_col = C_PLAYER[s["player"]] if s["ready"] and not s["over"] else C_FRAME_DIM
    img, _ = plaque(img, x, y, 8, 380, 632, 480, menu_col)
    img = dividers(img, s, x, y)
    sub = None
    if g is not None:                                  # banner letters: 16x16 font drawn x2, 32 px cells
        text = GRADE_BANNER[g]
        x0 = 320 - 16 * len(text)
        bon = (y >= 176) & (y < 208) & (x >= x0) & (x < x0 + 32 * len(text))
        idx = np.clip((x - x0) >> 5, 0, len(text) - 1)
        bcode = np.array([ord(ch) for ch in text])[idx]
        gy = ((y - 176) >> 1) & 15
        k = np.where(gy < 8, T_GOLD, T_TITLE_LO) if g == G_PERF else np.full(x.shape, GRADE_BANNER_CLR[g])
        sub = (bon, bcode, ((x - x0) >> 1) & 15, gy, k)
    return text_layer(img, s, art, y, x, parch, sub)


# ---------------------------------------------------------------- game rules (rtl/game_ctrl.v)
class Game:
    """Rules and timing of game_ctrl.v, one call of tick() per animation tick."""

    def __init__(self):
        self.hp, self.hp_disp, self.shield = [HP_MAX, HP_MAX], [HP_MAX, HP_MAX], [0, 0]
        self.mp, self.cd = [MP_START, MP_START], [[0] * 10, [0] * 10]
        self.cast = [None, None]                # spell accepted in the current turn (mp_cooldown)
        self.round, self.player, self.over, self.winner = 1, 0, 0, 0
        self.kind, self.spell, self.caster, self.t, self.absorb = A_NONE, 0, 0, 0, 0
        self.idle = 0
        # elements, statuses, casting quality, potions
        self.mark, self.burn_t, self.burn_d = [E_NONE, E_NONE], [0, 0], [0, 0]
        self.chill, self.recoil, self.static, self.curse, self.shamt = [0, 0], [0, 0], [0, 0], [0, 0], [0, 0]
        self.grade, self.sim = G_FAIL, 0
        self.item_used = [0] * 8                # potion switches {P1 HP1, HP2, MP1, MP2, P2 HP1, HP2, MP1, MP2}
        self.item_pend = [0] * 8                # used, waiting for the owner's turn
        self.burning = False
        self.msg = dict(msg_kind=M_BEGIN, msg_a=0, msg_spell=0, msg_v=0, msg_w=0, msg_e=0, msg_grade=0, msg_sim=0,
                        msg_t=0)
        self.waiting = False
        self.turn_start(0)

    # mp_cooldown.v + game_ctrl.v S_TURN / S_REGEN / S_BURN
    def turn_start(self, p):
        self.player = p
        regen = 0 if self.recoil[p] else 1 if self.chill[p] else MP_REGEN
        self.mp[p] = min(MP_MAX, self.mp[p] + regen)
        o = 1 - p
        for sp in range(10):
            if self.cd[o][sp] and self.cast[o] != sp:
                self.cd[o][sp] -= 1
        self.cast = [None, None]
        self.shield[p] = 0
        self.chill[p] = self.recoil[p] = 0
        if self.burn_t[p]:
            taken = min(self.burn_d[p], self.hp[p])
            self.hp[p] -= taken
            self.burn_t[p] -= 1
            self.set_msg(M_BURN, p, SP_FIRE, taken)
            self.burning, self.waiting = True, False
        else:
            self.become_ready()

    def become_ready(self):
        self.waiting = True
        self.drink()

    def set_msg(self, kind, a, spell=0, v=0, w=0, e=0, grade=None, t=0, sim=None):
        self.msg = dict(msg_kind=kind, msg_a=a, msg_spell=spell, msg_v=v, msg_w=w, msg_e=e,
                        msg_grade=self.msg["msg_grade"] if grade is None else grade,
                        msg_sim=self.msg["msg_sim"] if sim is None else sim, msg_t=t)

    # potions (v12.1): switch k = rising edge of potion k. The flip uses the potion at once (item_used, the
    # LED goes out); it is drunk (item_pend) as soon as its owner waits for a rune with settled HP bars
    # (game_ctrl S_WAIT), one after the other, lowest switch first. At full HP / MP it gives nothing (msg_w 1);
    # a flip for the other player shows msg_w 2. A flip after the duel is over does nothing.
    def potion(self, k):
        if self.item_used[k] or self.over:
            return
        self.item_used[k], self.item_pend[k] = 1, 1
        owner, mana = k >> 2, (k >> 1) & 1
        if owner != self.player and self.waiting and self.hp_disp == self.hp:
            self.set_msg(M_POT_MP if mana else M_POT_HP, owner, 0, 0, 2)
        self.drink()

    def drink(self):
        p = self.player
        while self.waiting and not self.over and any(self.item_pend[4 * p:4 * p + 4]):
            k = 4 * p + self.item_pend[4 * p:4 * p + 4].index(1)
            self.item_pend[k] = 0
            if (k >> 1) & 1:
                gain = min(POT_MP, MP_MAX - self.mp[p])
                self.mp[p] += gain
                self.set_msg(M_POT_MP, p, 0, gain, 0 if gain else 1)
            else:
                gain = min(POT_HP, HP_MAX - self.hp[p])
                self.hp[p] += gain                      # the bar fills tick by tick
                self.set_msg(M_POT_HP, p, 0, gain, 0 if gain else 1)

    def potions_left(self, p):
        u = self.item_used[4 * p:4 * p + 4]
        return ((2 - u[0] - u[1]) << 2) | (2 - u[2] - u[3])

    def digit(self, d, sim=100):
        p = self.player
        g = grade_of(sim)
        if g == G_FAIL:
            self.fail(d, sim, 0)
            return
        self.grade, self.sim = g, sim
        extra = self.static[p]
        if self.cd[p][d] or self.cast[p] is not None:
            self.kind, self.spell, self.caster, self.t = A_FIZZLE, d, p, 0
            self.set_msg(M_COOL, p, d, grade=g, sim=sim)
        elif self.mp[p] < COST[d] + extra:
            self.kind, self.spell, self.caster, self.t = A_FIZZLE, d, p, 0
            self.set_msg(M_NO_MP, p, d, grade=g, sim=sim)
        else:
            self.mp[p] -= COST[d] + extra
            self.cd[p][d] = CD[d]
            self.cast[p] = d
            self.kind, self.spell, self.caster, self.t, self.absorb = A_SPELL, d, p, 0, 0
            self.set_msg(M_CAST, p, d, grade=g, sim=sim)
        self.waiting = False

    def fail(self, d, sim, blank):
        # FAIL grade (similarity below GRADE_G) or an empty canvas: no spell, no MP, the turn passes
        p = self.player
        self.kind, self.spell, self.caster, self.t, self.absorb = A_FIZZLE, 0 if blank else d, p, 0, 0
        self.set_msg(M_FAIL, p, 0 if blank else d, 0 if blank else sim, blank, grade=G_FAIL, sim=0 if blank else sim)
        self.waiting = False

    def blank(self):
        self.fail(0, 0, 1)

    def impact(self):
        c, sp = self.caster, self.spell
        v = 1 - c
        g = self.grade
        if sp in ATTACK:
            ea, mv = ELEMENT[sp], self.mark[v]
            sup, res = (ea, mv) in SUPER, (ea, mv) in RESISTED
            d = scaled(DAMAGE[sp], g)
            d = d + (d >> 1) if sup else d >> 1 if res else d
            dmg = min(MAX_HIT, d >> 1 if self.curse[c] else d)
            absorb = int(self.shield[v] and sp != SP_BEAM)
            block = 0 if not absorb else self.shamt[v] >> 1 if sp == SP_THUNDER else self.shamt[v]
            taken = max(0, dmg - block)
            trait = absorb if sp == SP_THUNDER else self.shield[v] if sp == SP_BEAM else 1
            self.absorb = absorb
            if absorb:
                self.shield[v] = 0
            self.hp[v] = max(0, self.hp[v] - taken)
            self.set_msg(M_HIT_SH if absorb else M_HIT, c, sp, taken, dmg - taken, e=1 if sup else 2 if res else 0,
                         t=trait)
            self.mark[c] = ea
            if sp == SP_SPARK:
                self.static[v] = 1
            elif sp == SP_FIRE:
                self.burn_t[v], self.burn_d[v] = 2, scaled(BURN_DMG, g)
            elif sp == SP_FROST:
                self.chill[v] = 1
            elif sp == SP_HEX:
                self.curse[v] = 1
            elif sp == SP_METEOR:
                self.recoil[c] = 1
        elif sp == SP_HEAL:
            cleansed = int(self.burn_t[c] != 0 or self.curse[c] != 0)
            gain = min(scaled(HEAL_HP, g), HP_MAX - self.hp[c])
            self.hp[c] += gain
            self.burn_t[c] = self.curse[c] = 0
            self.set_msg(M_HEAL, c, sp, gain, t=cleansed)
        elif sp == SP_MANA:
            gain = min(scaled(MANA_MP, g), MP_MAX - self.mp[c])
            self.mp[c] += gain
            self.mark[c] = E_NONE
            self.set_msg(M_MANA, c, sp, gain)
        else:
            self.shield[c] = 1
            self.shamt[c] = scaled(SHIELD_BLOCK, g)
            self.set_msg(M_SHIELD, c, sp)

    def switch(self):
        p = self.player
        self.static[p] = self.curse[p] = 0
        if self.player == 1:
            if self.round == ROUNDS:
                self.over, self.waiting = 1, False
                if self.hp[0] == self.hp[1]:
                    self.winner = 3
                    self.set_msg(M_DRAW, 0)
                else:
                    w = 0 if self.hp[0] > self.hp[1] else 1
                    self.winner = w + 1
                    self.set_msg(M_TIME, w)
                return
            self.round += 1
        self.turn_start(1 - self.player)

    def tick(self):
        """One animation tick (1/60 s). Returns True while something is still moving."""
        self.idle = (self.idle + 1) & 255
        for p in (0, 1):
            if self.hp_disp[p] < self.hp[p]:
                self.hp_disp[p] += 1
            elif self.hp_disp[p] > self.hp[p]:
                self.hp_disp[p] -= 1
        if self.burning:                        # S_BURNW: wait for the HP bar, then ready or knocked out
            if self.hp_disp != self.hp:
                return True
            self.burning = False
            p = self.player
            if self.hp[p] == 0:
                self.kind, self.caster, self.t = A_KO, p, 0
                self.set_msg(M_KO, 1 - p)
                return True
            self.become_ready()
            return False
        if self.kind == A_NONE:
            return False
        if self.kind == A_SPELL and self.t == IMPACT[self.spell]:
            self.impact()
        end = {A_SPELL: LENGTH[self.spell], A_FIZZLE: FAIL_LEN if self.msg["msg_kind"] == M_FAIL else FIZZLE_LEN,
               A_KO: KO_LEN}[self.kind]
        if self.t < end - 1:
            self.t += 1
            return True
        if self.hp_disp != self.hp:
            return True                         # wait for the HP bars
        if self.kind == A_KO:
            self.kind, self.over = A_NONE, 1
            self.winner = 2 - self.caster
            return False
        if self.kind == A_FIZZLE:
            self.kind = A_NONE
            if self.msg["msg_kind"] == M_FAIL:       # FAIL: the turn passes
                self.switch()
            else:
                self.become_ready()
            return False
        v = 1 - self.caster
        if self.spell in ATTACK and self.hp[v] == 0:
            self.kind, self.caster, self.t = A_KO, v, 0
            self.set_msg(M_KO, 1 - v)
            return True
        self.kind = A_NONE
        self.switch()
        return False

    def state(self):
        # ready (game_ctrl): waiting for the drawing and the HP bars settled (potions are drunk at once)
        s = dict(ready=int(self.waiting and self.hp_disp == self.hp), over=self.over, winner=self.winner, player=self.player,
                 hp0=self.hp_disp[0], hp1=self.hp_disp[1], mp0=self.mp[0], mp1=self.mp[1],
                 cd0=list(self.cd[0]), cd1=list(self.cd[1]), cost=list(COST),
                 shield0=self.shield[0], shield1=self.shield[1], round=self.round,
                 anim_kind=self.kind, anim_spell=self.spell, anim_caster=self.caster, anim_t=self.t,
                 anim_absorb=self.absorb, idle_t=self.idle, screen=SCR_DUEL, menu_sel=0,
                 bitmap=[0] * 784, cnn_input=[0] * 784, cursor_x=27, cursor_y=27, mouse_ready=1, cnn_busy=0,
                 result_valid=0, empty=0, prediction=0)
        for p in (0, 1):
            extra = self.static[p]
            s["avail%d" % p] = [int(self.cd[p][sp] == 0 and self.mp[p] >= COST[sp] + extra) for sp in range(10)]
            s["mark%d" % p] = self.mark[p]
            s["stat%d" % p] = (self.curse[p] << 5) | (self.static[p] << 4) | (self.recoil[p] << 3) | \
                (self.chill[p] << 2) | self.burn_t[p]
            s["pot%d" % p] = self.potions_left(p)
        s.update(self.msg)
        s.update(DEF_IDLE)
        s.update(UI_IDLE)
        return s

    def run(self, frames=None):
        """Tick until the animation is over and the game is ready again (burn / potion HP bars settled);
        frames (list) collects every display state."""
        while True:
            busy = self.tick()
            if frames is not None:
                frames.append(self.state())
            if not busy and not self.burning and (self.over or self.hp_disp == self.hp):
                return


DEF_IDLE = defence_model.Defence().state()       # defence fields while another screen is shown


def state(**kw):
    s = Game().state()
    s.update(kw)
    return s


# ---------------------------------------------------------------- testbench data
FIELDS = [("ready", 1), ("over", 1), ("winner", 2), ("player", 1), ("hp0", 7), ("hp1", 7), ("mp0", 4),
          ("mp1", 4), ("cd0", 30), ("cd1", 30), ("avail0", 10), ("avail1", 10), ("cost", 40), ("shield0", 1),
          ("shield1", 1), ("round", 5), ("anim_kind", 2), ("anim_spell", 4), ("anim_caster", 1),
          ("anim_t", 7), ("anim_absorb", 1), ("idle_t", 8), ("msg_kind", 4), ("msg_a", 1), ("msg_spell", 4),
          ("msg_v", 7), ("msg_w", 7), ("screen", 3), ("menu_sel", 2), ("cursor_x", 6), ("cursor_y", 6),
          ("mouse_ready", 1), ("cnn_busy", 1), ("result_valid", 1), ("empty", 1),
          ("prediction", 4)]
# Dark Arts Defence (defence_ctrl / def_anim outputs), after the fields above. d_slots: 8 slots of
# 40 bits {flip, fx[3:0], t[4:0], st[1:0], hp[3:0], y[9:0], x[9:0], typ[2:0], act}, slot 0 in the LSBs;
# d_score is sent as 5 BCD digits.
SLOT_FIELDS = [("act", 1), ("typ", 3), ("x", 10), ("y", 10), ("hp", 4), ("st", 2), ("t", 5), ("fx", 4), ("flip", 1)]
DEF_FIELDS = [("d_slots", 320), ("d_hearts", 3), ("d_score", 20), ("d_kills", 4), ("d_level", 4), ("d_boss", 1),
              ("d_boss_hp", 4), ("d_dark", 1), ("d_shielded", 1), ("d_shf", 4), ("d_prot", 8), ("d_hurt", 5),
              ("d_kind", 2), ("d_sp", 4), ("d_sp_t", 6), ("d_px", 10), ("d_py", 10), ("d_curse", 2), ("d_curse_t", 9),
              ("d_cx", 10), ("d_cy", 10), ("d_msg", 5), ("d_msg_sp", 4), ("d_msg_mon", 3), ("d_msg_v", 7),
              ("d_over", 1), ("d_ready", 1), ("d_cut", 2), ("d_cut_t", 8)]
# v11.1 duel (game_ctrl): marks, statuses, potions, effectiveness, weak cast, similarity, trait shown -
# after the defence fields (= the duel_x port of vga_display, LSB first)
DUEL2_FIELDS = [("mark0", 3), ("mark1", 3), ("stat0", 6), ("stat1", 6), ("pot0", 4), ("pot1", 4), ("msg_e", 2),
                ("msg_grade", 2), ("msg_sim", 7), ("msg_t", 1)]
# v12: Defence items (d_frz, d_boom) and the ui_x port of vga_display (settings / manual page, PvP drawing
# time, practice similarity, Defence result, goal and items left), LSB first
DEF2_FIELDS = [("d_frz", 1), ("d_boom", 5)]
UI_FIELDS = [("settings", 1), ("set_ingame", 1), ("set_manual", 1), ("set_page", 3), ("set_sel", 1),
             ("draw_on", 1), ("draw_t", 7), ("rec_sim", 7), ("d_won", 1), ("d_goal", 4), ("def_items", 2)]
UI_IDLE = dict(settings=0, set_ingame=0, set_manual=0, set_page=0, set_sel=0, draw_on=0, draw_t=120, rec_sim=0,
               def_items=3)
FIELDS = FIELDS + DEF_FIELDS + DUEL2_FIELDS + DEF2_FIELDS + UI_FIELDS
STATE_BITS = sum(w for _, w in FIELDS)          # see sim/tb_vga.sv


def bcd(v):
    return sum(((v // 10 ** k) % 10) << (4 * k) for k in range(5))


def pack_slots(slots):
    v = 0
    for i, sl in enumerate(slots):
        pos = 40 * i
        for key, width in SLOT_FIELDS:
            v |= (sl[key] & ((1 << width) - 1)) << pos
            pos += width
    return v


def pack_state(s):
    v, pos = 0, 0
    for key, width in FIELDS:
        val = s[key]
        if key == "d_slots":
            val = pack_slots(val)
        elif key == "d_score":
            val = bcd(val)
        elif isinstance(val, list):
            per = width // 10
            val = sum((x & ((1 << per) - 1)) << (per * i) for i, x in enumerate(val))
        v |= (val & ((1 << width) - 1)) << pos
        pos += width
    return v


def row_hashes(img):
    """32-bit FNV-1a of each row's 640 pixel values (same as the testbenches)."""
    out = []
    for row in img:
        h = 0x811C9DC5
        for v in row:
            h = ((h ^ int(v)) * 16777619) & 0xFFFFFFFF
        out.append(h)
    return out


def write_hashes(images, path):
    with open(path, "w", newline="\n") as f:
        for img in images:
            f.write("".join(f"{h:08x}\n" for h in row_hashes(img)))


def play(g, moves, frames=None):
    """moves: digits, or None for an empty canvas."""
    for m in moves:
        if g.over:
            break
        if m is None:
            g.blank()
        else:
            g.digit(m)
        g.run(frames)
    return g


def snapshot(moves, spell_t=None):
    """State after the moves; with spell_t=(digit, t) the next cast is shown t ticks in."""
    g = play(Game(), moves)
    if spell_t is not None:
        d, t = spell_t
        g.digit(d)
        for _ in range(t):
            g.tick()
    return g.state()


def test_states():
    """The screens checked by sim/tb_vga.sv (deterministic)."""
    st = []
    st.append(state())                                                   # start of the duel
    st.append(snapshot([], (SP_SPARK, 20)))                              # spark in flight
    st.append(snapshot([], (SP_FIRE, 50)))                               # fireball explosion
    st.append(snapshot([1], (SP_FROST, 30)))                             # P2 frost shards, flying left
    st.append(snapshot([1], (SP_FROST, 60)))                             # P1 frozen
    st.append(snapshot([], (SP_THUNDER, 12)))                            # lightning + flash
    st.append(snapshot([1, 2, 1], (SP_HEAL, 41)))                        # P2 heals, sparkles + tint
    st.append(snapshot([], (SP_HEX, 30)))                                # hex orb on its wave
    st.append(snapshot([1], (SP_BEAM, 30)))                              # P2 beam at full length
    st.append(snapshot([], (SP_BEAM, 20)))                               # P1 beam growing
    st.append(snapshot([9, 0, 1, 9, 2, 1, 1], (SP_METEOR, 30)))          # meteor falling on P2
    st.append(snapshot([9, 0, 1, 9, 2, 1, 1], (SP_METEOR, 50)))          # impact + shake
    st.append(snapshot([], (SP_MANA, 20)))                               # mana rings
    st.append(snapshot([0], (SP_SHIELD, 20)))                            # P1 shielded, P2 shield growing
    st.append(snapshot([0], (SP_FIRE, 46)))                              # P2 fireball breaks P1's shield
    st.append(snapshot([0, 1]))                                          # message: shield blocks the spark
    st.append(snapshot([8, 1], (SP_THUNDER, 14)))                        # fizzle: not enough MP
    st.append(snapshot([2, 1], (SP_FIRE, 20)))                           # fizzle: still cooling down
    # knock-out and game over: P2 at low HP takes a meteor
    g = Game()
    g.hp, g.hp_disp, g.mp = [64, 9], [64, 9], [10, 10]
    g.digit(SP_METEOR)
    while g.kind != A_KO:
        g.tick()
    for _ in range(20):
        g.tick()
    ko = g.state()
    g.run()
    for _ in range(19):
        g.tick()
    over = g.state()
    st += [ko, over]
    st.append(state(over=1, winner=3, ready=0, round=20, msg_kind=M_DRAW, hp0=37, hp1=37, idle_t=77))
    st.append(state(hp0=50, hp1=20, mp0=0, mp1=10, shield1=1, idle_t=40,
                    cd0=[7, 1, 2, 3, 4, 5, 6, 7, 1, 2], avail0=[1, 0] * 5, avail1=[0, 1] * 5, round=13,
                    msg_kind=M_HIT_SH, msg_a=1, msg_spell=SP_METEOR, msg_v=20, msg_w=20))
    st += duel_v11_states()
    st += menu_practice_states()
    st += defence_states()
    st += v12_states()
    return st


def v12_states():
    """v12 screens: grade banners, FAIL, potion counts and hints, the drawing time, practice similarity,
    level select, settings lists and the six manual pages, Defence levels / items / victory."""
    st = []
    for d, sim, t in ((SP_FIRE, 100, 2), (SP_FIRE, 100, 30), (SP_THUNDER, 85, 20), (SP_SPARK, 70, 40)):
        g = Game()
        g.digit(d, sim)                              # PERFECT (flash, then banner), EXCELLENT, GOOD
        for _ in range(t):
            g.tick()
        st.append(g.state())
    g = Game()
    g.digit(SP_HEX, 45)                              # FAIL: banner over the fizzle
    for _ in range(30):
        g.tick()
    st.append(g.state())
    g.run()
    st.append(g.state())                             # FAIL message, P2's turn
    g = play_v11([(SP_FIRE, 100), ("pot", 4), (SP_SPARK, 100), ("pot", 2)])
    st.append(g.state())                             # potions: P2 used HP 1, P1 used MP 1
    g.potion(5)
    s = g.state()
    st.append(s)                                     # P2 in P1's turn: not your turn, potion kept
    g = Game()
    g.potion(0)
    st.append(g.state())                             # P1's HP is full: kept
    st.append(dict(s, draw_on=1, draw_t=85, idle_t=3))                  # drawing: 1.4 s left
    st.append(dict(s, draw_on=1, draw_t=25, idle_t=5))                  # last 0.4 s (red)
    rng = np.random.default_rng(7)
    seven, seven_n = seven_stroke()
    pr = dict(screen=SCR_PRACTICE, bitmap=seven, cnn_input=seven_n, result_valid=1, prediction=7)
    st.append(state(rec_sim=97, **pr))                                  # practice: similarity + PERFECT
    st.append(state(rec_sim=63, idle_t=20, **dict(pr, prediction=1)))   # GOOD
    for k in range(3):                                                  # level select
        st.append(state(screen=SCR_LEVEL, menu_sel=k, idle_t=17 * k + 5))
    st.append(state(screen=SCR_MENU, settings=1, idle_t=9))             # settings on the start menu
    st.append(dict(Game().state(), settings=1, set_ingame=1, idle_t=50))             # in a game: Instructions
    st.append(dict(Game().state(), settings=1, set_ingame=1, set_sel=1, idle_t=60))  # Exit Game
    for p in range(ui_pages.MAN_PAGES):                                 # the manual
        st.append(state(screen=SCR_PRACTICE, settings=1, set_ingame=1, set_manual=1, set_page=p, idle_t=11 * p))
    dm = defence_model
    g = dm.Defence(2)
    for _ in range(400):
        g.tick()
    st.append(defence_state(g, def_items=1))                            # level 2, goal 12, Freeze used
    g.item(dm.ITEM_FREEZE)
    for _ in range(30):
        g.tick()
    st.append(defence_state(g, def_items=1))                            # frozen monsters
    g.item(dm.ITEM_BOOM)
    for _ in range(3):
        g.tick()
    st.append(defence_state(g, def_items=0))                            # Bombarda Maxima: flash, shake
    g = defence_play(lambda g: g.over == 1 and g.won == 1, maxt=20000, stage=1)
    st.append(defence_state(g, def_items=2))                            # level 1 cleared: VICTORY
    return st


def play_v11(moves, g=None):
    """moves: (digit, similarity), None = empty canvas, ("pot", k) = potion switch k (v12 item order)."""
    g = g or Game()
    for m in moves:
        if g.over:
            break
        if m is None:
            g.blank()
        elif isinstance(m[0], str):
            g.potion(m[1])
        else:
            g.digit(m[0], m[1])
        g.run()
    return g


def duel_v11_states():
    """v11.1 screens: elemental marks, statuses, potions, similarity, effectiveness and traits."""
    seq = [(SP_FIRE, 90), (SP_SHIELD, 70), (SP_SPARK, 100), ("pot", 4), (SP_FROST, 80), (SP_THUNDER, 100),
           ("pot", 2), (SP_HEX, 100), (SP_METEOR, 100)]
    st = []
    for n in (1, 3, 4, 5, 6, 8, 9):                  # burn, burn 2 + static, potion, super effective + chill,
        st.append(play_v11(seq[:n]).state())        # resisted, queued mana potion + curse, cursed meteor + recoil
    g = play_v11(seq[:4])
    g.digit(SP_FROST, 80)                           # just after the frost impact: Chill on P1, Static on P2
    for _ in range(60):
        g.tick()
    st.append(g.state())
    g = play_v11(seq[:2])
    g.digit(SP_SPARK, 65)                           # a GOOD cast in flight
    for _ in range(20):
        g.tick()
    st.append(g.state())
    st.append(play_v11([(SP_FIRE, 100), (SP_HEAL, 95)]).state())        # heal cleanses the burn
    g = play_v11([(SP_SHIELD, 100)])
    g.digit(SP_BEAM, 100)                           # beam ignores the shield ("Pure!")
    for _ in range(40):
        g.tick()
    st.append(g.state())
    g = play_v11([(SP_SHIELD, 100)])
    g.digit(SP_THUNDER, 70)                         # thunder pierces half of the shield
    for _ in range(40):
        g.tick()
    st.append(g.state())
    return st


def defence_play(pred, maxt=20000, seed=0, stage=3):
    """Run the model with a simple player until pred(g) holds; returns the game (default: level 3, the
    level with the dark wizard)."""
    dm = defence_model
    g, last = dm.Defence(stage), -999
    for n in range(maxt):
        if n - last >= 200 and g.ready():
            if g.curse_st == 1 and g.curse_t > 60:
                d = 0
            else:
                best = None
                for i, sl in enumerate(g.slots):
                    if sl.act and sl.st != dm.S_DYING and not (sl.typ == dm.T_BOSS and g.shielded()):
                        b = g.sy(i) + 2 * dm.H[sl.typ]
                        if best is None or b > best[0]:
                            best = (b, dm.WEAK[sl.typ])
                d = best[1] if best else None
            if d is not None:
                g.cast(d)
                last = n
        g.tick()
        if pred(g):
            return g
    raise RuntimeError("defence_play: state not reached")


def defence_state(g, **kw):
    s = state(screen=SCR_DEFENCE, idle_t=g.tick_n & 255, cursor_x=20, cursor_y=30)
    s.update(g.state())
    s.update(kw)
    return s


def defence_states():
    """Dark Arts Defence screens checked by sim/tb_vga.sv."""
    dm = defence_model
    seven, _ = seven_stroke()
    out = []
    sm = lambda pred: defence_state(defence_play(pred))
    out.append(state(screen=SCR_MENU, menu_sel=2, idle_t=90))                                  # menu: third option
    out.append(sm(lambda g: g.anim.cut == dm.CUT_START and g.anim.t == 30))                    # start banner
    out.append(defence_state(defence_play(lambda g: g.kind == dm.K_PROJ and g.sp == 2 and g.sp_t == 9), bitmap=seven))
    out.append(sm(lambda g: g.kind == dm.K_PROJ and g.sp == 1 and g.sp_t == 20))               # Stupefy impact
    out.append(sm(lambda g: g.kind == dm.K_PROJ and g.sp == 8 and g.sp_t == 18))               # Bombarda, shake
    out.append(sm(lambda g: g.kind == dm.K_PROJ and g.sp == 9 and g.sp_t == 8))                # Patronum wave
    out.append(sm(lambda g: g.phase == dm.P_CLEAR))                                            # monsters flee
    out.append(sm(lambda g: g.anim.cut == dm.CUT_BOSS and g.anim.t == 9))                      # lightning
    out.append(sm(lambda g: g.anim.cut == dm.CUT_BOSS and g.anim.t == 120))                    # boss banner
    out.append(sm(lambda g: g.kind == dm.K_PROJ and g.sp == 3 and g.sp_t == 10))               # Vipera, shield
    out.append(sm(lambda g: g.curse_st == 1 and g.curse_t == 90))                              # curse charging
    out.append(sm(lambda g: g.curse_st == 2 and g.curse_t == 20 and g.prot_t))                 # Protego
    out.append(sm(lambda g: g.kind == dm.K_PROJ and g.sp == 7 and g.sp_t == 10 and not g.shielded()))
    out.append(sm(lambda g: g.anim.cut == dm.CUT_WIN and g.anim.t == 40))                      # victory
    # crafted: overlapping monsters (two layers), dying, hit flash, stunned dog heads, fizzle, breach
    g = defence_play(lambda g: g.tick_n == 900)
    sl = [dict(act=0, typ=0, x=0, y=0, hp=0, st=0, t=0, fx=0, flip=0) for _ in range(8)]
    sl[0] = dict(act=1, typ=dm.T_DOG, x=180, y=230, hp=1, st=0, t=0, fx=0, flip=0)
    sl[1] = dict(act=1, typ=dm.T_TROLL, x=230, y=250, hp=2, st=1, t=4, fx=0, flip=1)
    sl[2] = dict(act=1, typ=dm.T_SPIDER, x=40, y=120, hp=0, st=2, t=14, fx=2, flip=0)
    sl[3] = dict(act=1, typ=dm.T_DEMENTOR, x=420, y=60, hp=1, st=0, t=0, fx=0, flip=1)
    sl[4] = dict(act=1, typ=dm.T_BASILISK, x=330, y=1000, hp=3, st=0, t=0, fx=0, flip=0)   # y = -24
    out.append(defence_state(g, d_slots=sl, d_kind=dm.K_FIZZLE, d_sp=5, d_sp_t=10, d_hurt=21, d_hearts=2,
                             d_msg=dm.DM_BREACH, d_msg_mon=dm.T_BASILISK, d_msg_v=2, d_score=1234, idle_t=8))
    g = defence_play(lambda g: g.over == 1, maxt=60000)                                        # game over
    out.append(defence_state(g, bitmap=[1] * 784, mouse_ready=0))
    return out


def read_bits(path):
    return [int(t, 16) & 1 for t in open(path).read().split()]


MEM_DIR = os.path.join(HERE, "..", "mem")


def seven_stroke():
    """The 7 that tb_full_system draws with the mouse, raw and normalised."""
    import fpga_cnn
    seven = np.zeros((28, 28), int)
    seven[13:15, 13:20] = 1
    seven[13:23, 18:20] = 1
    norm = fpga_cnn.hw_normalize(seven[None])[0][0]
    return seven.reshape(-1).tolist(), norm.reshape(-1).tolist()


def menu_practice_states():
    """Start menu (both choices) and the rune practice screen in its states."""
    rng = np.random.default_rng(42)
    rb = lambda p: (rng.random(784) < p).astype(int).tolist()
    seven, seven_n = seven_stroke()
    pr = dict(screen=SCR_PRACTICE)
    return [state(screen=SCR_MENU, menu_sel=0, idle_t=0),
            state(screen=SCR_MENU, menu_sel=1, idle_t=40),
            state(bitmap=seven, cursor_x=37, cursor_y=42, **pr),
            state(bitmap=seven, cnn_input=seven_n, result_valid=1, prediction=7, cursor_x=0, cursor_y=0, **pr),
            state(bitmap=rb(0.3), cnn_input=rb(0.5), cnn_busy=1, cursor_x=55, cursor_y=55, **pr),
            state(cnn_input=rb(0.2), empty=1, mouse_ready=0, cursor_x=10, cursor_y=20, **pr),
            state(bitmap=[1] * 784, cnn_input=[1] * 784, result_valid=1, prediction=3, rec_sim=88, **pr),
            state(bitmap=rb(0.15), cnn_input=seven_n, result_valid=1, prediction=0, rec_sim=41, cursor_x=20,
                  cursor_y=5, **pr)]


FULL_SYSTEM_MOVES = [(7, 100), None, (9, 100), ("pot", 4)]   # sim/tb_full_system.sv draws a 7 (similarity 100),
#                                     submits an empty canvas, draws a 9 (100), then P2 flips SW0 (healing potion 1)
# then the same 7 is drawn in the rune practice screen (similarity 100, the cursor ends at 37, 43)


def full_system_states():
    """Screens tb_full_system.sv checks, in the order of full_system_row_hash.mem: the duel after
    its moves, the start menu and the rune practice screen after a drawn 7. The testbench holds
    idle_t at 0 (force) while it captures these frames, so each screen has one golden frame."""
    s = play_v11(FULL_SYSTEM_MOVES).state()
    menu = state(screen=SCR_MENU, menu_sel=0)
    seven, seven_n = seven_stroke()
    practice = state(screen=SCR_PRACTICE, menu_sel=1, bitmap=seven, cnn_input=seven_n, result_valid=1,
                     prediction=7, rec_sim=100, cursor_x=37, cursor_y=43)
    return [dict(s, idle_t=0), dict(menu, idle_t=0), dict(practice, idle_t=0)]


def to_rgb8(img):
    r, g, b = (img >> 8) & 15, (img >> 4) & 15, img & 15
    return (np.stack([r, g, b], -1) * 17).astype(np.uint8)


def save_png(img, path, scale=1):
    from PIL import Image
    im = Image.fromarray(to_rgb8(img))
    if scale != 1:
        im = im.resize((640 * scale, 480 * scale), Image.NEAREST)
    im.save(path)


def save_gif(path, art, moves, step=2):
    from PIL import Image
    g = Game()
    frames = [g.state()] * 30
    for m in moves:
        if g.over:
            break
        if m is None:
            g.blank()
        else:
            g.digit(m)
        frames.append(g.state())
        g.run(frames)
        frames += [g.state()] * 24
    for _ in range(90):
        g.tick()
        frames.append(g.state())
    ims = [Image.fromarray(to_rgb8(render(s, art))) for s in frames[::step]]
    ims[0].save(path, save_all=True, append_images=ims[1:], duration=1000 * step // 60, loop=0, optimize=True)
    return len(ims)


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description="write the VGA reference data in test_vectors/vga/")
    ap.add_argument("--mem", required=True, help="fpga_mouse_oled/mem")
    ap.add_argument("--out", required=True, help="fpga_mouse_oled/test_vectors/vga")
    ap.add_argument("--png", help="also save each test screen as PNG in this folder")
    ap.add_argument("--gif", help="also save an animated preview of a whole duel")
    a = ap.parse_args()
    art = Art(a.mem)
    states = test_states()
    os.makedirs(a.out, exist_ok=True)
    with open(os.path.join(a.out, "states.mem"), "w", newline="\n") as f:
        f.write("".join(f"{pack_state(s):0{(STATE_BITS + 3) // 4}x}\n" for s in states))
    with open(os.path.join(a.out, "images.mem"), "w", newline="\n") as f:
        f.write("".join(f"{b}\n" for s in states for b in list(s["bitmap"]) + list(s["cnn_input"])))
    images = [render(s, art) for s in states]
    write_hashes(images, os.path.join(a.out, "row_hash.mem"))
    write_hashes([render(s, art) for s in full_system_states()], os.path.join(a.out, "full_system_row_hash.mem"))
    for old in ("params.mem", "duel.mem"):
        if os.path.exists(os.path.join(a.out, old)):
            os.remove(os.path.join(a.out, old))
    if a.png:
        os.makedirs(a.png, exist_ok=True)
        for i, img in enumerate(images):
            save_png(img, os.path.join(a.png, f"state_{i:02d}.png"))
    if a.gif:
        n = save_gif(a.gif, art, [2, 3, 0, 4, 7, 6, 9, 8, 5, 1, 8, 2, 4, 7, 8, 7, 2, 7])
        print(f"gif: {n} frames")
    print(f"wrote {len(states)} states, images.mem, row_hash.mem and full_system_row_hash.mem to {a.out}")
