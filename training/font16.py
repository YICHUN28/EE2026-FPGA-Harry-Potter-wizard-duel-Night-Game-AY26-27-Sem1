"""Proportional anti-aliased font for the VGA text layer (UI v3, Chang Yichun).

Crimson Pro Bold (SIL Open Font License, training/art_src/fonts) rendered into 16x16 cells,
2-bit coverage (0 none, 1 = 1/4, 2 = 3/4, 3 full: the blend levels of vga_display), glyph
left-aligned in its cell, advance width W <= 15 per character. Digits share one width so numbers
line up; '`' is a blank figure space of the same width (number padding).
Code 127 is a heart (Dark Arts Defence lives).

  python font16.py --out ../mem [--png preview.png]

font16.mem   32768 x 2 bit, address {code[6:0], row[3:0], col[3:0]} (codes < 32 empty)
font16_w.mem 128 x 4 bit advance widths
"""
import argparse
import os

import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
TTF = os.path.join(HERE, "art_src", "fonts", "CrimsonPro-Bold.ttf")
SIZE, BASE = 17, 12          # pixel size, baseline row
DIGIT_W, SPACE_W = 9, 4
OS = 4                       # supersampling


def level(c):
    """coverage 0..1 -> 2-bit pen (thresholds tuned for a bold, crisp look)"""
    return 0 if c < 0.18 else 1 if c < 0.5 else 2 if c < 0.82 else 3


def build():
    f = ImageFont.truetype(TTF, SIZE * OS)
    glyphs = np.zeros((128, 16, 16), np.int64)
    widths = np.zeros(128, np.int64)
    for code in range(32, 127):
        ch = chr(code)
        adv = f.getlength(ch) / OS
        w = DIGIT_W if (ch.isdigit() or ch == "`") else SPACE_W if ch == " " else min(15, int(round(adv + 0.3)))
        if ch == "`":                          # figure space: number padding, as wide as a digit
            widths[code] = w
            continue
        im = Image.new("L", (16 * OS, 16 * OS), 0)
        d = ImageDraw.Draw(im)
        ink = d.textbbox((0, 0), ch, font=f, anchor="ls")
        x = 0
        if ch.isdigit():                       # centre digits in their common width
            x = ((DIGIT_W - 1) * OS - (ink[2] - ink[0])) / 2 - ink[0]
        elif ink[0] < 0:
            x = -ink[0]
        d.text((x, BASE * OS), ch, font=f, fill=255, anchor="ls")
        a = np.asarray(im, np.float64).reshape(16, OS, 16, OS).mean((1, 3)) / 255
        g = np.vectorize(level)(a)
        g[:, w:] = 0                           # nothing outside the advance width
        glyphs[code], widths[code] = g, w
    # heart, 11 px wide
    yy, xx = np.mgrid[0:16 * OS, 0:16 * OS] / OS
    cx, cy = 5.0, 7.0
    heart = (((xx - (cx - 2.5)) ** 2 + (yy - cy) ** 2 <= 3.2 ** 2) | ((xx - (cx + 2.5)) ** 2 + (yy - cy) ** 2 <= 3.2 ** 2) |
             ((yy >= cy) & (yy <= cy + 6) & (np.abs(xx - cx) <= (cy + 6 - yy) * 1.0)))
    a = heart.reshape(16, OS, 16, OS).mean((1, 3))
    glyphs[127], widths[127] = np.vectorize(level)(a), 12
    return glyphs, widths


def write(out, glyphs, widths):
    with open(os.path.join(out, "font16.mem"), "w", newline="\n") as fh:
        fh.write("".join(f"{v:x}\n" for v in glyphs.reshape(-1)))
    with open(os.path.join(out, "font16_w.mem"), "w", newline="\n") as fh:
        fh.write("".join(f"{v:x}\n" for v in widths))


def preview(glyphs, widths, path, text="Harry casts Thunder!  HP 100  Score 01090  \x7f\x7f\x7f"):
    x, img = 4, np.zeros((24, 8 + sum(int(widths[ord(c)]) for c in text)), np.uint8)
    for c in text:
        w = int(widths[ord(c)])
        img[4:20, x:x + w] = glyphs[ord(c)][:, :w] * 85
        x += w
    Image.fromarray(img).resize((img.shape[1] * 4, 96), Image.NEAREST).save(path)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--png")
    a = ap.parse_args()
    g, w = build()
    write(a.out, g, w)
    if a.png:
        preview(g, w, a.png)
    print("font16: 95 glyphs + heart, widths", int(w[32:127].min()), "..", int(w[32:127].max()))
