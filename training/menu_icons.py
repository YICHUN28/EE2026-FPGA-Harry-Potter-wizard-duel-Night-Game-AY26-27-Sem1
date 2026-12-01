"""Start-menu card icons (UI v3) -> mem/menu_icons.mem: 3 icons x 64x64, 2-bit coverage.

Line drawings in one ink colour, anti-aliased by 4x supersampling and quantised to the four
blend levels of vga_display (0, 1/4, 3/4, full):
  0 Wizard Duel: two crossed wands and a spark where they meet
  1 Rune Practice: a quill over a rune circle
  2 Dark Arts Defence: a shield with a star
12,288 entries x 2 bit = 24 kbit (two RAMB18), address k*4096 + y*64 + x.
"""
import argparse
import math
import os

import numpy as np
from PIL import Image, ImageDraw

N, S = 64, 4


def level(c):
    return 0 if c < 0.18 else 1 if c < 0.5 else 2 if c < 0.82 else 3


def wands(d):
    d.line([(10 * S, 56 * S), (50 * S, 14 * S)], fill=255, width=4 * S)
    d.line([(54 * S, 56 * S), (14 * S, 14 * S)], fill=255, width=4 * S)
    for x0, y0 in ((10, 56), (54, 56)):                       # handles
        d.ellipse(((x0 - 4) * S, (y0 - 4) * S, (x0 + 4) * S, (y0 + 4) * S), fill=255)
    for a in range(8):
        r = 10 if a % 2 == 0 else 5
        d.line([(32 * S, 14 * S), ((32 + r * math.cos(a * math.pi / 4)) * S, (14 + r * math.sin(a * math.pi / 4)) * S)],
               fill=255, width=2 * S)


def quill(d):
    d.ellipse((8 * S, 8 * S, 56 * S, 56 * S), outline=255, width=3 * S)
    d.ellipse((15 * S, 15 * S, 49 * S, 49 * S), outline=255, width=1 * S)
    for a in range(6):                                        # rune ticks on the ring
        t = a * math.pi / 3 + 0.3
        d.line([((32 + 18 * math.cos(t)) * S, (32 + 18 * math.sin(t)) * S),
                ((32 + 23 * math.cos(t)) * S, (32 + 23 * math.sin(t)) * S)], fill=255, width=2 * S)
    d.polygon([(48 * S, 4 * S), (54 * S, 9 * S), (25 * S, 46 * S), (18 * S, 50 * S), (20 * S, 42 * S)], fill=255)
    d.line([(18 * S, 50 * S), (11 * S, 59 * S)], fill=255, width=2 * S)


def shield(d):
    pts = [(32, 4), (56, 12), (53, 38), (32, 60), (11, 38), (8, 12)]
    d.polygon([(x * S, y * S) for x, y in pts], outline=255, width=3 * S)
    d.polygon([(x * S, y * S) for x, y in [(32, 10), (50, 16), (48, 36), (32, 53), (16, 36), (14, 16)]], outline=255,
              width=1 * S)
    star = [((32 + (11 if k % 2 == 0 else 4.5) * math.sin(k * math.pi / 5)) * S,
             (30 - (11 if k % 2 == 0 else 4.5) * math.cos(k * math.pi / 5)) * S) for k in range(10)]
    d.polygon(star, fill=255)


ICONS = (wands, quill, shield)


def build():
    out = []
    for f in ICONS:
        im = Image.new("L", (N * S, N * S), 0)
        f(ImageDraw.Draw(im))
        a = np.asarray(im, np.float64).reshape(N, S, N, S).mean((1, 3)) / 255
        out.append(np.vectorize(level)(a))
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--png")
    a = ap.parse_args()
    icons = build()
    with open(os.path.join(a.out, "menu_icons.mem"), "w", newline="\n") as f:
        for ic in icons:
            f.write("".join(f"{v:x}\n" for v in ic.reshape(-1)))
    if a.png:
        Image.fromarray((np.concatenate(icons, 1) * 85).astype(np.uint8)).resize((N * 3 * 4, N * 4)).save(a.png)
    print("menu_icons: 3 x 64x64 x 2 bit")
