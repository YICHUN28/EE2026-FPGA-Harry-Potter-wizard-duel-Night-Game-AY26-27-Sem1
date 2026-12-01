"""Start menu title (UI v3): "Harry Potter" in Gloock (SIL OFL, art_src/fonts) and the
"DUEL NIGHT" line between two gold rules, rendered once into a 2-bit coverage bitmap.

  python menu_title.py --out ../mem [--png preview.png]

menu_title.mem: TITLE_W x TITLE_H x 2 bit, address ty*TITLE_W + tx. vga_display draws it at
(TITLE_X, TITLE_Y): rows < TITLE_SPLIT light gold in the upper half / gold below, the subtitle
rows parchment-gold, with a 2 px drop shadow read through the second ROM port.
"""
import argparse
import os

import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
FONTS = os.path.join(HERE, "art_src", "fonts")
TITLE_W, TITLE_H, TITLE_X, TITLE_Y, TITLE_SPLIT = 320, 80, 160, 8, 58
OS = 4


def level(c):
    return 0 if c < 0.18 else 1 if c < 0.5 else 2 if c < 0.82 else 3


def build():
    W, H = TITLE_W * OS, TITLE_H * OS
    im = Image.new("L", (W, H), 0)
    d = ImageDraw.Draw(im)
    big = ImageFont.truetype(os.path.join(FONTS, "Gloock-Regular.ttf"), 52 * OS)
    d.text((W / 2, 46 * OS), "Harry Potter", font=big, fill=255, anchor="ms")
    small = ImageFont.truetype(os.path.join(FONTS, "CrimsonPro-Bold.ttf"), 15 * OS)
    sub, track = "DUEL  NIGHT", 4 * OS
    width = sum(d.textlength(ch, font=small) + track for ch in sub) - track
    x, base = W / 2 - width / 2, 72 * OS
    for ch in sub:
        d.text((x, base), ch, font=small, fill=255, anchor="ls")
        x += d.textlength(ch, font=small) + track
    cy = 67 * OS
    for x0, x1 in ((W / 2 - width / 2 - 92 * OS, W / 2 - width / 2 - 12 * OS),
                   (W / 2 + width / 2 + 12 * OS, W / 2 + width / 2 + 92 * OS)):
        d.rectangle((x0, cy - OS // 2, x1, cy + OS // 2), fill=255)
        for xc in (x0, x1):
            r = 3 * OS
            d.polygon([(xc, cy - r), (xc + r, cy), (xc, cy + r), (xc - r, cy)], fill=255)
    a = np.asarray(im, np.float64).reshape(TITLE_H, OS, TITLE_W, OS).mean((1, 3)) / 255
    return np.vectorize(level)(a)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--png")
    a = ap.parse_args()
    t = build()
    with open(os.path.join(a.out, "menu_title.mem"), "w", newline="\n") as fh:
        fh.write("".join(f"{v:x}\n" for v in t.reshape(-1)))
    if a.png:
        Image.fromarray((t * 85).astype(np.uint8)).resize((TITLE_W * 3, TITLE_H * 3), Image.NEAREST).save(a.png)
    print(f"menu_title: {TITLE_W}x{TITLE_H} x 2 bit = {TITLE_W * TITLE_H * 2} bits")
