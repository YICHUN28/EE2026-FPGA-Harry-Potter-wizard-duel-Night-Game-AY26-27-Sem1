"""v12 static text pages of rtl/vga_display.v: the game manual, the settings lists and the PvE level select.

Every page is a list of text ops (row, px, colour, text): the text starts at pixel column px of text row
`row` (16 px rows). text_rom.py stores the strings in the text ROM and writes mem/pg_rom.mem, one
44-bit op per entry {len[5:0], offset[12:0], colour[3:0], px[9:0], slot[5:0], row[4:0]}, 64 entries per
page (address page*64 + op); the painter of vga_display reads a page instead of its op tables.
vga_reference.py draws the same ops, so model and RTL share this file.

The manual is written from the rule constants of the models (vga_reference.py = game_ctrl.v,
defence_model.py = defence_ctrl.v), so it cannot drift from the code.

  page 0..5   game manual (6 pages)          page 6      settings on the start menu (Instructions)
  page 7, 8   settings in a game, Instructions / Exit Game selected
  page 9..11  PvE level select, level 1 / 2 / 3 selected (cards lifted, as the start menu)
"""
import defence_model as dm

vr = None          # the vga_reference module (set by vga_reference / text_rom when they import this file)

N_PAGES, OPS_PER_PAGE = 16, 64
MAN_PAGES = 6
PG_SET_MENU, PG_SET_GAME = 6, 7
PG_LEVEL = 9
(T_WHITE, T_GOLD, T_LABEL, T_P1, T_P2, T_GOOD, T_BAD, T_WARN, T_DIM, T_HELP, T_CYAN, T_CREAM, T_BUSY, T_IDLE,
 T_DIGIT_DIM, T_TITLE_LO) = range(16)
# on parchment the painter's colours are drawn in ink (game_pal_ink.mem): body dark brown, title brown gold,
# headings dark red, key names blue, notes grey brown
BODY, TITLE, HEAD, KEY, NOTE, GOOD = T_WHITE, T_GOLD, T_P1, T_P2, T_LABEL, T_GOOD
X0, XC = 56, 320                 # left margin and centre of the parchment panel (x 32..608, y 24..456)


def _w(text):
    return vr.text_width(vr.ART_CACHE["art"], text)


def centre(row, colour, text, cx=XC):
    return (row, cx - (_w(text) >> 1), colour, text)


def line(row, colour, text, px=X0):
    return (row, px, colour, text)


def title(text, page=None):
    ops = [centre(2, TITLE, text)]
    if page is not None:
        ops.append(line(27, NOTE, f"Page {page + 1} / {MAN_PAGES}", 56))
        ops.append((27, 584 - _w("BTNU/left: next  BTND/right: back  BTNC: list"), NOTE,
                    "BTNU/left: next  BTND/right: back  BTNC: list"))
    return ops


def man_controls():
    ops = title("Manual 1 - Controls: Mouse and Buttons", 0)
    rows = [
        (4, HEAD, "Mouse"),
        (5, BODY, "Move: cursor.   Hold the left button: draw the rune."),
        (6, BODY, "Right click: clear the canvas.   Middle click: cast the rune."),
        (8, HEAD, "FPGA buttons"),
        (9, BODY, "BTNC: cast / confirm / play again.   BTNR: start menu."),
        (10, BODY, "BTNU: next choice (in a game: clear the canvas)."),
        (11, BODY, "BTND: previous choice. Hold BTND 1.5 s: OLED sleep / wake."),
        (12, BODY, "BTNL: reconnect the mouse."),
        (14, HEAD, "Menus"),
        (15, BODY, "Mouse up / down or BTNU / BTND choose, click or BTNC starts."),
        (17, HEAD, "Differences between the modes"),
        (18, BODY, "PvP (Wizard Duel): take turns; draw within 2 s on the OLED."),
        (19, BODY, "PvE (Dark Arts Defence): choose a level, cast any time; after"),
        (20, BODY, "the game BTNC plays again, a left click picks another level."),
        (21, BODY, "Practice: draw any digit; no switch acts here except SW7."),
        (23, HEAD, "Screens"),
        (24, BODY, "VGA: battle, menus, manual. OLED: canvas, rune, grade, timer."),
    ]
    return ops + [line(r, c, t) for r, c, t in rows]


def man_switches():
    ops = title("Manual 2 - Controls: Switches", 1)
    rows = [
        (4, HEAD, "PvP potions - one switch each, once per duel"),
        (5, KEY, "P1:  SW15 healing 1   SW14 healing 2   SW13 / SW12 mana 1 / 2"),
        (6, KEY, "P2:  SW0 healing 1   SW1 healing 2   SW2 / SW3 mana 1 / 2"),
        (7, BODY, f"Healing potion +{vr.POT_HP} HP, mana potion +{vr.POT_MP} MP (max {vr.HP_MAX} HP / {vr.MP_MAX} MP)."),
        (8, BODY, "Flip ON: the potion is used at once and its LED goes out."),
        (9, BODY, "Drunk in its owner's turn (free action). At full HP / MP: lost."),
        (11, HEAD, "PvE items - once per game"),
        (12, KEY, f"SW0  Time Freeze: monsters stop for {dm.FREEZE_T // 60} s, you can still cast."),
        (13, KEY, "SW1  Bomb: clears every monster (not the dark wizard)."),
        (14, BODY, "Flip ON: the item acts and the LED above the switch goes out."),
        (18, HEAD, "SW7  Settings (every screen)"),
        (19, BODY, "ON: Instructions, in a game also Exit Game. The game pauses."),
        (20, BODY, "OFF: back to the game, which goes on where it stopped."),
        (22, HEAD, "Rules"),
        (23, BODY, "Only an OFF -> ON flip acts, only in its own mode. A switch"),
        (24, BODY, "left ON waits for OFF -> ON. Used items return in a new game."),
    ]
    return ops + [line(r, c, t) for r, c, t in rows]


def man_spells():
    special = {1: "Static: foe pays +1 MP", 2: f"Burn: {vr.BURN_DMG} x 2 turns", 3: "Chill: foe regains 1 MP",
               4: "Pierce: half shield", 5: "Cleanse: burn, curse", 6: "Curse: foe's hits half",
               7: "Pure: ignores shields", 8: "Recoil: no MP next turn", 9: "Focus: clears your mark",
               0: "Ward: to your turn"}
    effect = {5: f"heal {vr.HEAL_HP} HP", 9: f"+{vr.MANA_MP} MP", 0: f"block {vr.SHIELD_BLOCK}"}
    ops = title("Manual 3 - Spell Guide: Wizard Duel (PvP)", 2)
    ops += [(4, 52, HEAD, "Rune  Spell"), (4, 176, HEAD, "Effect"), (4, 290, HEAD, "MP"),
            (4, 350, HEAD, "CD"), (4, 400, HEAD, "Special")]
    for i, sp in enumerate((1, 2, 3, 4, 5, 6, 7, 8, 9, 0)):
        r = 5 + i
        ops += [(r, 60, KEY, f"{sp}    {vr.NAMES[sp]}"), (r, 176, BODY, effect.get(sp, f"{vr.DAMAGE[sp]} damage")),
                (r, 294, BODY, f"{vr.COST[sp]}``````{vr.CD[sp]}"), (r, 400, NOTE, special[sp])]
    rows = [
        (16, BODY, "MP = MP cost, CD = cooldown (turns the spell rests after use)."),
        (17, BODY, "Effects are for EXCELLENT; the grade scales them. Too little"),
        (18, BODY, "MP or still cooling down: the spell fizzles, draw again."),
        (20, HEAD, "Elements"),
        (21, BODY, "Fire 2 8, Frost 3, Storm 1 4, Dark 6, Light 7. A hit marks"),
        (22, BODY, "the caster. Next hit on him: Fire > Frost > Storm > Fire x1.5"),
        (23, BODY, "(the other way x0.5), Light <-> Dark x1.5. Mana clears it."),
    ]
    return ops + [line(r, c, t) for r, c, t in rows]


def man_defence_spells():
    ops = title("Manual 4 - Spell Guide: Dark Arts Defence (PvE)", 3)
    ops += [(4, 52, HEAD, "Rune  Spell Name"), (4, 236, HEAD, "Effect"), (4, 420, HEAD, "Special")]
    table = [(1, "Stupefy", "troll (2 HP), dog (3 HP)", "stuns a dog head"),
             (2, "Incendio", "acromantula (2 HP)", "-"),
             (8, "Bombarda", "basilisk (3 HP)", "shakes the ground"),
             (9, "Expecto Patronum", "every dementor at once", "1 cast for all"),
             (3, "Vipera Evanesca", "the boss's snakes", "breaks his shield"),
             (7, "Expelliarmus", f"dark wizard ({dm.BOSS_HP} HP)", "only if unshielded"),
             (0, "Protego", f"shield for {dm.PROTEGO_T // 60} s", "reflects a curse"),
             ("4 5 6", "no defence spell", "the rune fizzles", "-")]
    for i, (rn, name, eff, sp) in enumerate(table):
        r = 5 + i
        ops += [(r, 60, KEY, f"{rn}    {name}" if isinstance(rn, int) else f"{rn}  {name}"), (r, 236, BODY, eff),
                (r, 420, NOTE, sp)]
    rows = [
        (14, BODY, "Draw the rune on a monster's badge: the spell flies to the"),
        (15, BODY, "nearest monster it can hurt. No MP and no cooldown in PvE;"),
        (16, BODY, "one spell flies at a time."),
        (18, HEAD, "Items"),
        (19, KEY, f"SW0  Time Freeze: {dm.FREEZE_T // 60} s, nothing falls, the curse waits."),
        (20, KEY, "SW1  Bomb: every monster and snake dissolves at once."),
        (22, NOTE, "A monster at the castle costs a life (basilisk 2)."),
    ]
    return ops + [line(r, c, t) for r, c, t in rows]


def man_pvp_modes():
    ops = title("Manual 5 - Game Modes: Wizard Duel (PvP)", 4)
    rows = [
        (4, BODY, f"P1 starts. Both: {vr.HP_MAX} HP, {vr.MP_START} MP; +{vr.MP_REGEN} MP a turn (max {vr.MP_MAX})."),
        (5, BODY, f"One rune per turn. After round {vr.ROUNDS} more HP wins; 0 HP loses."),
        (7, HEAD, "Spell Similarity Grades"),
        (8, BODY, "The CNN scores each rune: how far the best digit is ahead."),
    ]
    ops += [line(r, c, t) for r, c, t in rows]
    ops += [(9, 56, HEAD, "Grade"), (9, 168, HEAD, "Similarity"), (9, 280, HEAD, "Spell strength")]
    for i, (g, thr, mul, col) in enumerate(((vr.G_PERF, f">= {vr.GRADE_P} %", "150 %", T_GOLD),
                                            (vr.G_EXC, f">= {vr.GRADE_E} %", "100 %", GOOD),
                                            (vr.G_GOOD, f">= {vr.GRADE_G} %", "50 %", BODY),
                                            (vr.G_FAIL, f"< {vr.GRADE_G} %", "no spell, turn passes", T_BAD))):
        r = 10 + i
        ops += [(r, 56, col, vr.GRADE_NAME[g]), (r, 168, BODY, thr), (r, 280, BODY, mul)]
    rows = [
        (14, BODY, f"Scales damage, burn, heal, mana, shield. Max {vr.MAX_HIT} a hit."),
        (15, NOTE, "Fireball (18): PERFECT 27, EXCELLENT 18, GOOD 9, FAIL 0."),
        (17, HEAD, "Two seconds to draw"),
        (18, BODY, "Your 2 s start with your first stroke (VGA text, OLED bar)."),
        (19, BODY, "Cast early with the middle click or BTNC. At 0 the canvas"),
        (20, BODY, "locks and the rune is cast. CNN time does not count; SW7"),
        (21, BODY, "pauses the clock. An empty canvas is a FAIL."),
        (23, NOTE, "Better drawing -> better recognition -> stronger spell."),
    ]
    return ops + [line(r, c, t) for r, c, t in rows]


def man_pve_practice():
    ops = title("Manual 6 - Game Modes: PvE and Practice", 5)
    rows = [
        (4, HEAD, "Dark Arts Defence (PvE): three levels"),
        (5, BODY, f"1 Easy: slow, at most 3 monsters. Defeat {dm.STAGE_GOAL[1]} to win."),
        (6, BODY, f"2 Hard: faster, up to 6, more often. Defeat {dm.STAGE_GOAL[2]} to win."),
        (7, BODY, f"3 Boss Battle: defeat {dm.STAGE_GOAL[3]}, then the dark wizard comes:"),
        (8, BODY, "snakes shield him, his curse (every 7.5 s) needs Protego."),
        (9, BODY, f"{dm.LIVES} lives. Win: VICTORY. All lives lost: GAME OVER."),
        (10, BODY, "BTNC: play again.  Left click: level select."),
        (12, HEAD, "Rune Practice"),
        (13, BODY, "Draw a digit, cast it: the FPGA crops and scales it to"),
        (14, BODY, "28 x 28, then a CNN (3 filters 3 x 3, ReLU, max pool,"),
        (15, BODY, "507 x 10 layer, Q8.8) finds the digit. Shown: digit, spell,"),
        (16, BODY, "similarity and grade, until the next drawing starts."),
        (19, HEAD, "Tips for a PERFECT rune"),
        (20, BODY, "Draw big (most of the canvas) with clear strokes, the way"),
        (21, BODY, "the digit is usually written. Practise before a duel."),
    ]
    return ops + [line(r, c, t) for r, c, t in rows]


# v12 settings: the options are buttons (vga_display draws them): button k is [176,464) x [BTN_Y0[k], +44)
BTN_X0, BTN_X1, BTN_Y0, BTN_H = 176, 464, (138, 202), 44


def settings_page(ingame, sel):
    ops = [centre(2, TITLE, "Settings")]
    ops.append(centre(4, NOTE, "The game is paused." if ingame else "Start menu"))
    items = [("Instructions / Game Manual", "Controls, spells, game modes")]
    if ingame:
        items.append(("Exit Game", "Back to the start menu"))
    for i, (name, sub) in enumerate(items):
        r = 9 + 4 * i                                      # text rows 9-10 / 13-14 on the buttons
        on = i == sel
        ops.append(centre(r, T_WHITE if on else T_LABEL, name))
        ops.append(centre(r + 1, T_CREAM if on else T_DIM, sub))
    hint = "BTNU / BTND or mouse: choose    BTNC or click: open" if ingame else "BTNC or click: open the manual"
    ops += [centre(23, BODY, hint), centre(25, NOTE, "SW7 OFF: back to the " + ("game" if ingame else "menu"))]
    return ops


LEVEL_NAMES = ("Easy", "Hard", "Boss Battle")
LEVEL_LINES = (("Slow monsters,", "at most three.", f"Defeat {dm.STAGE_GOAL[1]} to win."),
               ("Faster, more", "monsters at once.", f"Defeat {dm.STAGE_GOAL[2]} to win."),
               (f"Defeat {dm.STAGE_GOAL[3]}, then face", "the dark wizard", "and his snakes."))


def level_page(sel):
    """The level select: three parchment cards like the start menu (the selected one lifted), text from
    the menu card layout of vga_reference.menu_ops()."""
    ops = [(1, XC - (_w("Dark Arts Defence") >> 1), T_GOLD, "Dark Arts Defence"),
           (3, XC - (_w("Choose a level") >> 1), T_LABEL, "Choose a level")]
    for k in range(3):
        x0, cx = vr.CARD_X0[k], vr.CARD_X0[k] + vr.CARD_W // 2
        r0 = (vr.CARD_Y0 - (vr.CARD_LIFT if sel == k else 0)) >> 4
        ops.append((r0 + 1, x0 + 24 - (_w(str(k + 1)) >> 1), T_GOLD if sel == k else T_LABEL, str(k + 1)))
        ops.append((r0 + 4, cx - (_w(f"Level {k + 1}") >> 1), T_GOLD, f"Level {k + 1}"))
        ops.append((r0 + 7, cx - (_w(LEVEL_NAMES[k]) >> 1), T_WHITE, LEVEL_NAMES[k]))
        for j, t in enumerate(LEVEL_LINES[k]):
            ops.append((r0 + 9 + j, cx - (_w(t) >> 1), T_LABEL, t))
        if sel == k:
            ops.append((r0 + 13, cx - (_w("CLICK TO BEGIN") >> 1), T_GOLD, "CLICK TO BEGIN"))
    for (key, act), (_, _, kx, ax) in zip(vr.FOOTER, vr.footer_layout(vr.ART_CACHE["art"])):
        ops += [(vr.FOOT_ROW, kx, T_GOLD, key), (vr.FOOT_ROW, ax, T_WHITE, act)]
    return ops


def pages():
    p = [man_controls(), man_switches(), man_spells(), man_defence_spells(), man_pvp_modes(), man_pve_practice(),
         settings_page(False, 0), settings_page(True, 0), settings_page(True, 1)]
    p += [level_page(k) for k in range(3)]
    return p


def slotted(ops):
    """Give every op its slot column: per row in pixel order, each character one slot (the painter's
    character map has 64 slots per row). Returns (row, slot, colour, text, px) sorted by row, px."""
    out, used = [], {}
    for r, px, c, t in sorted(ops, key=lambda o: (o[0], o[1])):
        s = used.get(r, 0)
        if s + len(t) > 64:
            raise ValueError(f"row {r} needs more than 64 slots: {t!r}")
        out.append((r, s, c, t, px))
        used[r] = s + len(t)
    return out


def page_ops(k):
    """ops of page k in the order the painter writes them (as vga_reference text ops)"""
    return slotted(pages()[k])
