"""The two player characters (Yichun's art, art_src/characters/p1.png and p2.png) ->
the character part of mem/game_sprite.mem, game_sprite_cov.mem and game_spritepal.mem.

Run after import_yichun_art.py (which writes the boats and the old characters):
  python import_characters.py --mem ../mem

Each picture is cropped to the character, fitted into the 112x176 sprite box (feet on the
bottom row, centred), sampled at the centre of each target pixel (keeps the hard pixel-art
edges), quantised to 15 colours + transparent (pen 0) and given full coverage (alpha 3) where
the character is. P1 = entries 0..19711 + palette 0..15 (also the Dark Arts Defence defender),
P2 = entries 19712..39423 + palette 16..31 (drawn mirrored at 3/4 size in the duel).
The ROM layout and size are unchanged, so the RTL is unchanged.
"""
import argparse
import os

import numpy as np
from PIL import Image
from scipy import ndimage

from defence_art import quantise

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "art_src", "characters")
W, H, N = 112, 176, 19712


def load_mem(path):
    return [int(t, 16) for t in open(path).read().split()]


def save_mem(path, vals, digits):
    with open(path, "w", newline="\n") as f:
        f.write("".join(f"{v:0{digits}x}\n" for v in vals))


def character(path):
    a = np.asarray(Image.open(path).convert("RGB")).astype(int)
    bg = np.median(np.concatenate([a[:8].reshape(-1, 3), a[:, :8].reshape(-1, 3)]), 0)
    m = np.abs(a - bg).sum(-1) > 45
    m = ndimage.binary_fill_holes(ndimage.binary_opening(m, iterations=2))
    ys, xs = np.nonzero(m)
    x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    s = min(W / (x1 - x0), H / (y1 - y0))               # source px per sprite px = 1/s
    w, h = int((x1 - x0) * s), int((y1 - y0) * s)
    ox, oy = (W - w) // 2, H - h
    rgb = np.zeros((H, W, 3), int)
    al = np.zeros((H, W), bool)
    for j in range(h):
        for i in range(w):
            sy = int(y0 + (j + 0.5) / s)
            sx = int(x0 + (i + 0.5) / s)
            if m[sy, sx]:
                rgb[oy + j, ox + i] = a[sy, sx]
                al[oy + j, ox + i] = True
    return rgb, al


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--mem", required=True)
    ap.add_argument("--png", help="preview")
    a = ap.parse_args()
    spr = load_mem(os.path.join(a.mem, "game_sprite.mem"))
    cov = load_mem(os.path.join(a.mem, "game_sprite_cov.mem"))
    pal = load_mem(os.path.join(a.mem, "game_spritepal.mem"))
    previews = []
    for c, name in enumerate(("p1.png", "p2.png")):
        rgb, al = character(os.path.join(SRC, name))
        pens, cpal = quantise(rgb, al, accents=0)
        spr[c * N:(c + 1) * N] = pens.reshape(-1).tolist()
        cov[c * N:(c + 1) * N] = (al.astype(int) * 3).reshape(-1).tolist()
        pal[c * 16:(c + 1) * 16] = cpal
        cp = np.array([[(p >> 8) * 17, ((p >> 4) & 15) * 17, (p & 15) * 17] for p in cpal])
        previews.append(np.where(al[..., None], cp[pens], [60, 30, 50]).astype(np.uint8))
    save_mem(os.path.join(a.mem, "game_sprite.mem"), spr, 1)
    save_mem(os.path.join(a.mem, "game_sprite_cov.mem"), cov, 1)
    save_mem(os.path.join(a.mem, "game_spritepal.mem"), pal, 3)
    print("characters written to game_sprite.mem, game_sprite_cov.mem, game_spritepal.mem")
    if a.png:
        Image.fromarray(np.concatenate(previews, 1)).resize((W * 8, H * 4), Image.NEAREST).save(a.png)
