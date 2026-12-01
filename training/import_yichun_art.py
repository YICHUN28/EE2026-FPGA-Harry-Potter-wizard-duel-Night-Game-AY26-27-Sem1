"""Convert Yichun's Duel Night art (training/art_src, from EE2026_Yichun_VGA_Lite) into the ROM
files used by rtl/vga_display.v and the model training/vga_reference.py.

  python import_yichun_art.py --src art_src --out ../mem [--png preview]

Backgrounds: 160x120 pixels, 16 colours per scene, stored in four parity banks so the renderer
can read the 2x2 neighbours of every pixel at once for bilinear scaling (bank b = 2*(y&1)+(x&1),
entry scene*4800 + (y>>1)*80 + (x>>1)). Three of the four source scenes are used:
  scene 0 start menu  <- source 0 (castle over the lake)
  scene 1 duel        <- source 2 (courtyard)
  scene 2 practice    <- source 3 (library desk)
(source 1, the lobby hall, is not used.)
Sprites: the two characters cropped from 128x192 to 112x176 (columns 8..119, rows 16..191),
then the two boats (64x32, stored in rows 0..15 of the source character frames): one 4-bit
pen per pixel (game_sprite.mem) and one 2-bit coverage (alpha, game_sprite_cov.mem).
Palettes: game_bgpal.mem (3x16), game_spritepal.mem (character 1, character 2, boat 1, boat 2).
Also writes game_flight.mem (projectile paths, vga_reference.flight_table) and game_pal.mem
(text colours).
"""
import argparse
import os

import numpy as np

import vga_reference as vr

SCENES = (0, 2, 3)
# text colours (UI v3, "Hogwarts parchment"): on dark panels / the picture ...
TEXT_PALETTE = [0xEEC, 0xFD7, 0xBA8, 0xF87, 0x8BF, 0x9D6, 0xF66, 0xFB5,
                0x776, 0xCB9, 0x9DF, 0xFEC, 0xFE5, 0xDCA, 0x666, 0xDA4]
# ... and the same colour indices in ink, for text on parchment (game_pal_ink.mem)
INK_PALETTE = [0x321, 0x731, 0x543, 0x911, 0x236, 0x340, 0xA11, 0x830,
               0x876, 0x543, 0x146, 0x321, 0x830, 0x543, 0x876, 0x731]


def rd(src, name):
    return np.array([int(t, 16) for t in open(os.path.join(src, name)).read().split()], np.int64)


def write(path, values, digits):
    with open(path, "w", newline="\n") as f:
        f.write("".join(f"{int(v):0{digits}x}\n" for v in values))


def convert(src, out):
    # backgrounds: source banks hold 4 scenes of 80x60 each
    banks = [rd(src, f"yc_vga_bg_v9_{b}.mem") for b in range(4)]
    pal = rd(src, "yc_vga_bgpal_v9.mem")
    scenes = []
    for s in SCENES:
        idx = np.zeros((120, 160), np.int64)
        for b in range(4):
            idx[b >> 1::2, b & 1::2] = banks[b][s * 4800:(s + 1) * 4800].reshape(60, 80)
        scenes.append(idx)
    for b in range(4):
        write(os.path.join(out, f"game_bg{b}.mem"),
              np.concatenate([sc[b >> 1::2, b & 1::2].reshape(-1) for sc in scenes]), 1)
    write(os.path.join(out, "game_bgpal.mem"), np.concatenate([pal[s * 16:(s + 1) * 16] for s in SCENES]), 3)
    # sprites
    pen = rd(src, "yc_vga_chars_lite.mem")
    cov8 = rd(src, "yc_vga_coverage_lite.mem")
    cov = np.zeros(len(cov8) * 4, np.int64)
    for k in range(4):
        cov[k::4] = (cov8 >> (2 * k)) & 3
    cpal = rd(src, "yc_vga_charpal_v6.mem")
    spen, scov = [], []
    for c in (0, 1):
        p = pen[c * 24576:(c + 1) * 24576].reshape(192, 128)
        a = cov[c * 24576:(c + 1) * 24576].reshape(192, 128)
        assert not a[16:, :8].any() and not a[16:, 120:].any(), "character wider than the crop"
        spen.append(p[16:, 8:120].reshape(-1))
        scov.append(a[16:, 8:120].reshape(-1))
    for c in (0, 1):                                   # boats: 2048 entries in rows 0..15
        spen.append(pen[c * 24576:c * 24576 + 2048])
        scov.append(cov[c * 24576:c * 24576 + 2048])
    spen, scov = np.concatenate(spen), np.concatenate(scov)
    assert len(spen) == vr.BOAT_BASE + 4096
    write(os.path.join(out, "game_sprite.mem"), spen, 1)
    write(os.path.join(out, "game_sprite_cov.mem"), scov, 1)
    write(os.path.join(out, "game_spritepal.mem"),
          np.concatenate([cpal[0:16], cpal[16:32], cpal[96:112], cpal[112:128]]), 3)
    write(os.path.join(out, "game_flight.mem"), vr.flight_table(), 5)
    write(os.path.join(out, "game_pal.mem"), TEXT_PALETTE, 3)
    write(os.path.join(out, "game_pal_ink.mem"), INK_PALETTE, 3)
    for old in ("game_bg.mem", "game_witch.mem", "game_fx.mem"):
        if os.path.exists(os.path.join(out, old)):
            os.remove(os.path.join(out, old))
    return scenes


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description="convert Yichun's art into the VGA ROM files")
    ap.add_argument("--src", default=os.path.join(vr.HERE, "art_src"))
    ap.add_argument("--out", required=True, help="fpga_mouse_oled/mem")
    a = ap.parse_args()
    convert(a.src, a.out)
    print(f"wrote game_bg0..3.mem, game_bgpal.mem, game_sprite.mem, game_sprite_cov.mem, game_spritepal.mem, "
          f"game_flight.mem, game_pal.mem to {a.out}")
