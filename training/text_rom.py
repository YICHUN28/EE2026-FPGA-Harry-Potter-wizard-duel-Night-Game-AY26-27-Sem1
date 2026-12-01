"""Text ROM of the VGA text painter (rtl/vga_display.v) -> mem/text_rom.mem.

All strings of the screens, tightly packed (no 40-character stride), in an 8K x 7 ROM (v12: the game
manual, settings and level select pages of ui_pages.py are stored after the op strings, and
mem/pg_rom.mem holds their ops: 16 pages x 64 ops x 44 bit, see ui_pages.py). The painter reads one character per clock, the address one clock ahead.
Before v9 the strings were 320-bit Verilog functions indexed per character, about 1,300 LUTs of
multiplexers. After changing a string, run this script and paste the printed str_off/dstr_off/
str_len/dstr_len functions into rtl/vga_display.v (python text_rom.py --out ../mem --verilog).
"""
import argparse
import os

STR = [
"Harry Potter: Duel Night",
"Round ",
"/20",
"HP",
"MP",
"The duel begins!",
"P1 goes first.",
" casts ",
"!",
" tries ",
"...",
" takes ",
" damage!",
"Shield blocks ",
"! ",
" damage.",
" restores ",
" HP!",
" gathers ",
" MP!",
"A shield guards ",
"Not enough MP!",
" is cooling down!",
" passes the turn.",
" is defeated!",
" wins the duel!",
"Round 20 is over!",
" wins on HP!",
"It's a draw!",
"Press BTNR for the menu",
"'s turn - draw a rune:  ",
"Casting...",
"CD",
">",
"Wizard Duel",
"PVP: two players take turns",
"Rune Practice",
"Handwriting recognition",
"Mouse up/down or BTNU to choose",
"Click or press BTNC to start",
"Result",
"Working...",
"Canvas empty",
"It is drunk in your next turn.",    # v12.1: potion hint (was the self test result)
"",
"Recognised",
"Draw a digit",
"Spell ",
"",                                  # 48..52 free (v12.1: test mode removed)
"",
"",
"",
"",
"Mouse OK",
"No mouse",
"CNN input",
"L: draw  R: clear  M or BTNC: recognise",
"SW7: settings  BTNR: menu",
"Dark Arts Defence",
"Solo: stop the falling monsters",
"Two wizards take",
"turns: draw a rune",
"to cast a spell.",
"Draw any digit and",
"watch the CNN read",
"your handwriting.",
"Defend the castle",
"from dark creatures",
"and their master.",
"CLICK TO BEGIN",
"Mouse",
"choose",
"Click",
"start",
"btnU/D",
"move",
"btnR",
"menu",
"SW7",
"settings",
# v11.1: rune similarity, effectiveness, traits, elemental marks, statuses, potions (duel)
" (",
"%)",
"% weak)",
" Effective!",
" Resisted.",
" Static!",
" Burn!",
" Chill!",
" Pierce!",
" Cleansed!",
" Curse!",
" Pure!",
" Recoil!",
" is burning!",
" burn damage.",
"Fire",
"Frost",
"Storm",
"Dark",
"Light",
"Burn ",
"Chill ",
"Static ",
"Curse ",
"Recoil ",
"+HP ",
"+MP ",
" drinks a healing potion!",
" drinks a mana potion!",
# v12: spell grades, FAIL, potion hints and counts, drawing time, practice similarity (STR 109..127)
"  PERFECT ",
"  EXCELLENT ",
"  GOOD ",
"  FAIL ",
"'s spell fails!",
"Similarity ",
"% - no spell, the turn passes.",
"Nothing drawn - the turn passes.",
"'s HP is already full.",
"'s MP is already full.",
": the potion is used.",
"The potion is used up.",
"+HP x2 ",
"+HP x1 ",
"+MP x2 ",
"+MP x1 ",
".",
" s left",
"% "
]
DSTR = [
"Dark Arts Defence",
"Score ",
"Level ",
"Lives ",
"Dark Wizard",
"Kills ",
"/",
"Rune",
"BTNC: play again   Left click: choose a level",
"Wait...",
"Dark curse! Draw 0 for Protego now!",
"Draw a rune, then M or BTNC to cast",
"Casting...",
"Stupefy",
"Incendio",
"Vipera",
"Protego",
"Expelliarmus",
"Bombarda",
"Patronum",
"Monsters attack! Draw the rune on each.",
" hits the ",
"!",
" defeated! +",
"0",
"No target for ",
"Rune ",
" is not a defence spell",
"Protego! A shield guards you.",
"Protego blocks the ",
"The ",
" breaks through! -",
"The sky darkens...",
"A Dark Wizard appears!",
"Snakes shield him! 3 Vipera Evanesca",
"The snakes shield the Dark Wizard!",
"The Dark Wizard charges a curse!",
"The curse hits you! -1 life",
"Protego reflects the curse!",
"Expelliarmus! Dark Wizard HP ",
"He summons more snakes!",
"The Dark Wizard is defeated! +1000",
"The castle has fallen!",
"Level ",
" - the monsters return!",
"Vipera Evanesca",
"Expecto Patronum",
"Troll",
"Three-headed Dog",
"Acromantula",
"Basilisk",
"Dementor",
"Snake",
# v11.1 one-time items (DSTR 53..56)
"Glacius! The monsters are frozen.",
"Bombarda Maxima! ",
" monsters destroyed!",
" monster destroyed!",
# v12 levels and items (DSTR 57..60)
"Level cleared! ",
" monsters defeated.",
"SW0 Freeze",
"SW1 Bomb"
]
ROM_SIZE = 8192


def layout():
    rom, s_off, d_off = [], [], []
    for t in STR:
        s_off.append(len(rom))
        rom += [ord(c) for c in t]
    for t in DSTR:
        d_off.append(len(rom))
        rom += [ord(c) for c in t]
    assert len(STR) <= 128 and len(DSTR) <= 64
    return rom, s_off, d_off


def page_rom(rom):
    """v12: strings of the static pages (deduplicated, after the op strings) and their op ROM."""
    import ui_pages
    import vga_reference
    ui_pages.vr = vga_reference
    where, ops_rom = {}, []
    for k in range(ui_pages.N_PAGES):
        ops = ui_pages.page_ops(k) if k < len(ui_pages.pages()) else []
        assert len(ops) <= ui_pages.OPS_PER_PAGE, (k, len(ops))
        for r, slot, c, t, px in ops:
            if t not in where:
                where[t] = len(rom)
                rom += [ord(ch) for ch in t]
            assert 0 < len(t) < 64 and 0 <= px < 1024 and r < 30
            ops_rom.append((len(t) << 38) | (where[t] << 25) | (c << 21) | (px << 11) | (slot << 5) | r)
        ops_rom += [0] * (ui_pages.OPS_PER_PAGE - len(ops))
    assert len(rom) <= ROM_SIZE, len(rom)
    return rom, ops_rom


def verilog(s_off, d_off):
    out = []
    for name, off, tab in (("str", s_off, STR), ("dstr", d_off, DSTR)):
        w = 7 if name == "str" else 6
        out.append(f"    function [12:0] {name}_off;input [{w - 1}:0] id;")
        out.append("        case(id)")
        out += [f"            {w}'d{i}:{name}_off=13'd{o};" for i, o in enumerate(off)]
        out += ["            default:%s_off=13'd0;" % name, "        endcase", "    endfunction"]
        out.append(f"    function [5:0] {name}_len;input [{w - 1}:0] id;")
        out.append("        case(id)")
        out += [f"            {w}'d{i}:{name}_len={len(t)};" for i, t in enumerate(tab)]
        out += ["            default:%s_len=1;" % name, "        endcase", "    endfunction"]
    return "\n".join(out)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--verilog", action="store_true")
    ap.add_argument("--mem", default=None, help="font widths for the page layout (default: --out)")
    a = ap.parse_args()
    import vga_reference
    vga_reference.Art(a.mem or a.out)
    rom, s_off, d_off = layout()
    n_ops = len(rom)
    rom, ops_rom = page_rom(rom)
    with open(os.path.join(a.out, "text_rom.mem"), "w", newline="\n") as f:
        f.write("".join(f"{v:02x}\n" for v in rom + [0x20] * (ROM_SIZE - len(rom))))
    with open(os.path.join(a.out, "pg_rom.mem"), "w", newline="\n") as f:
        f.write("".join(f"{v:011x}\n" for v in ops_rom))
    print(f"{n_ops} op characters + {len(rom) - n_ops} page characters = {len(rom)} of {ROM_SIZE} in text_rom.mem, "
          f"{sum(1 for v in ops_rom if v)} page ops in pg_rom.mem")
    if a.verilog:
        print(verilog(s_off, d_off))
