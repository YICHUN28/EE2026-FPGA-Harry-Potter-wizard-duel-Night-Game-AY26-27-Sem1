"""Sprites of the Dark Arts Defence mode -> mem/def_sprite.mem, mem/def_spritepal.mem.

Monsters (troll, three-headed dog, acromantula, basilisk, dementor) come from Yichun's monster
sheet: each one is cropped and sampled back to the sheet's native pixel size (about 12 sheet
pixels per art pixel), so every art pixel is one ROM entry. The boss (an original hooded dark
wizard) and his snakes are drawn here in the same style (black outline, 3-4 tone shading).

Each sprite is quantised to 15 colours + transparent (pen 0) and stored with its own 16-entry
palette. The ROM is tightly packed (no padding to a power-of-two stride): sprite k starts at
BASE[k] and pixel (col,row) is BASE[k] + row*W[k] + col. 10,398 entries x 4 bit = 41.6 kbit,
i.e. 3 RAMB18 (Vivado: 4K x 4 per RAMB18); a 64-wide stride would have needed 15,232 entries.

  python defence_art.py [--sheet monsters.png] --out ../mem [--png preview.png]

--sheet re-crops the five monsters from the original sheet into art_src/defence/*.png;
without it the stored crops are used.
"""
import argparse
import os

import numpy as np
from PIL import Image
from scipy import ndimage

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "art_src", "defence")

# sprite order = monster type in rtl/defence_ctrl.v and rtl/vga_display.v
NAMES = ["troll", "dog", "spider", "basilisk", "dementor", "snake", "boss"]
SHEET_BOX = {"troll": (108, 47, 667, 452), "dog": (718, 66, 1412, 448), "spider": (50, 564, 580, 912),
             "basilisk": (616, 508, 1044, 917), "dementor": (1063, 527, 1493, 922)}
SHEET_BG = np.array([45, 26, 44])
SHEET_SCALE = 12


def crop_sheet(path):
    a = np.asarray(Image.open(path).convert("RGB")).astype(int)
    for name, (x0, y0, x1, y1) in SHEET_BOX.items():
        sub = a[y0:y1, x0:x1]
        m = np.abs(sub - SHEET_BG).sum(-1) > 36
        m = ndimage.binary_fill_holes(ndimage.binary_closing(m, iterations=2))
        h, w = sub.shape[:2]
        W, H = int(round(w / SHEET_SCALE)), int(round(h / SHEET_SCALE))
        out = np.zeros((H, W, 4), np.uint8)
        for j in range(H):
            for i in range(W):
                ya, yb = int(j * h / H), max(int((j + 1) * h / H), int(j * h / H) + 1)
                xa, xb = int(i * w / W), max(int((i + 1) * w / W), int(i * w / W) + 1)
                if m[ya:yb, xa:xb].mean() >= 0.5:
                    cy0, cy1 = ya + (yb - ya) // 4, yb - (yb - ya) // 4
                    cx0, cx1 = xa + (xb - xa) // 4, xb - (xb - xa) // 4
                    px = sub[cy0:max(cy1, cy0 + 1), cx0:max(cx1, cx0 + 1)].reshape(-1, 3)
                    out[j, i, :3] = np.median(px, 0)
                    out[j, i, 3] = 255
        Image.fromarray(out, "RGBA").save(os.path.join(SRC, name + ".png"))
def outline(rgb, alpha, col=(12,8,14)):
    edge = ndimage.binary_dilation(alpha, structure=np.ones((3,3))) & ~alpha
    rgb = rgb.copy(); rgb[edge] = col
    return rgb, alpha | edge

def boss():
    W, H = 46, 64
    rgb = np.zeros((H, W, 3), int); al = np.zeros((H, W), bool)
    yy, xx = np.mgrid[0:H, 0:W]
    cx = 21
    # robe: widening trapezoid from shoulders (y 18) to hem (y 58), tattered hem
    half = np.clip(7 + (yy - 16) * 0.42, 0, 19)
    robe = (yy >= 16) & (yy < 60) & (np.abs(xx - cx) <= half)
    # jagged hem: triangles 5 px wide
    tooth = (yy - 54) > (2 - np.abs(((xx - cx + 40) % 5) - 2)) * 2
    robe &= ~((yy >= 54) & tooth)
    # hood: rounded, pointed top
    hood = (((xx - cx) / 9.5) ** 2 + ((yy - 14) / 11.5) ** 2 <= 1) & (yy >= 3)
    hood |= (yy >= 1) & (yy < 6) & (np.abs(xx - (cx + 1)) <= (yy - 1) * 0.9)
    # extended right arm (to the viewer's right) with sleeve, holding a wand
    arm = (yy >= 22) & (yy <= 28) & (xx >= cx + 6) & (xx <= cx + 17) & (yy >= 22 + (xx - cx - 6) * 0.15)
    hand = (((xx - (cx + 19)) ** 2 + (yy - 27) ** 2) <= 4)
    body = robe | hood | arm
    al |= body | hand
    # base colours
    D0, D1, D2, D3 = np.array([22,20,30]), np.array([38,34,52]), np.array([58,52,80]), np.array([88,80,116])
    rgb[body] = D1
    # shading: light from top-left
    lit = body & ((xx - cx) < -2 - (yy % 7 == 0))
    rgb[lit] = D2
    rgb[body & ((xx - cx) < -half + 3) & (yy > 18)] = D3
    rgb[body & ((xx - cx) > half - 4) & (yy > 18)] = D0
    # robe folds (vertical dark lines)
    for fx in (cx - 9, cx - 4, cx + 3, cx + 9):
        f = robe & (np.abs(xx - fx - (yy - 30) * 0.12) < 0.6) & (yy > 30)
        rgb[f] = D0
    # shoulder mantle with a lit rim
    mantle = (((xx - cx) / 12.5) ** 2 + ((yy - 21) / 5.0) ** 2 <= 1) & (yy >= 18)
    rgb[mantle & body] = D2
    rgb[mantle & body & ((xx - cx) < -6)] = D3
    rgb[mantle & body & (yy >= 24)] = D0
    # inner lining: dark violet strip down the front, silver clasp
    lining = robe & (np.abs(xx - cx) <= np.clip((yy - 18) * 0.12, 0, 3)) & (yy > 19)
    rgb[lining] = (70, 26, 92)
    rgb[robe & (np.abs(xx - cx) <= 1) & (yy >= 19) & (yy <= 20)] = (190, 196, 210)
    # dark-green trim on the hem
    hem = robe & ~ndimage.binary_erosion(robe, structure=np.ones((3,3))) & (yy >= 50)
    rgb[hem] = (40, 110, 60)
    # hood opening: shadow face
    face = (((xx - cx) / 6.0) ** 2 + ((yy - 15) / 7.0) ** 2 <= 1) & (yy >= 9)
    rgb[face] = (6, 5, 10)
    rgb[hood & ~face & ((xx - cx) < -3)] = D2
    rgb[hood & ~face & ((xx - cx) < -6)] = D3
    rgb[hood & (yy <= 4)] = D2
    # glowing eyes (green), two pixels each with a dim halo
    for ex in (cx - 3, cx + 2):
        rgb[13, ex] = (120, 255, 140); rgb[13, ex + 1] = (200, 255, 210)
        rgb[14, ex] = (40, 150, 70); rgb[14, ex + 1] = (40, 150, 70)
    # sleeve cuff and hand (grey-white, bony)
    rgb[arm & (xx >= cx + 15)] = D2
    rgb[hand] = (176, 172, 168)
    rgb[hand & (yy < 27) & (xx < cx + 19)] = (214, 210, 204)
    # wand: pale bone-white stick from the hand up to the right, glowing tip
    wand = []
    for k in range(9):
        px, py = cx + 20 + k // 2 + (k > 4), 26 - k
        if 0 <= px < W and 0 <= py < H:
            wand.append((py, px))
    for (py, px) in wand:
        rgb[py, px] = (222, 214, 196); al[py, px] = True
    py, px = wand[-1]
    rgb[py, px] = (170, 255, 180)
    # smoke wisps under the hem
    for sx, sy in ((cx - 12, 60), (cx - 5, 61), (cx + 4, 60), (cx + 11, 61), (cx - 1, 62)):
        for k in range(3):
            if 0 <= sy + k < H and 0 <= sx + k % 2 < W:
                rgb[sy + k, sx + k % 2] = (60, 56, 72) if k < 2 else (40, 38, 50); al[sy + k, sx + k % 2] = True
    rgb, al = outline(rgb, al)
    rgb[13, cx - 3] = (120, 255, 140)
    return rgb, al

SNAKE = [
"..........................",
"..................oooo....",
".................oLLGGo...",
"................oLGGGRGo..",
"........ooo.....oGGGGGGoo.",
"......ooLLGo....oGGGGddott",
".....oLGGGGGo..oGGGddoo.t.",
"....oLGGddGGGooGGGdo......",
"ooooLGGdooodGGGGGddo......",
"oLGGGGdo...odGGGddo.......",
".odddddo....oddddo........",
"..ooooo......oooo.........",
]
def snake():
    pal = {'o': (12, 8, 14), 'L': (150, 200, 90), 'G': (64, 120, 52), 'd': (30, 64, 30), 'R': (230, 40, 30),
           't': (220, 40, 50)}
    H, W = len(SNAKE), len(SNAKE[0])
    rgb = np.zeros((H, W, 3), int); al = np.zeros((H, W), bool)
    for y, row in enumerate(SNAKE):
        for x, ch in enumerate(row):
            if ch in pal:
                rgb[y, x] = pal[ch]; al[y, x] = True
    # belly highlight line along the lower body
    return rgb, al



def load(name):
    if name == "boss":
        rgb, al = boss()
    elif name == "snake":
        rgb, al = snake()
    else:
        a = np.asarray(Image.open(os.path.join(SRC, name + ".png")).convert("RGBA")).astype(int)
        rgb, al = a[..., :3], a[..., 3] > 127
    return rgb, al


def quantise(rgb, al, n=15, accents=3):
    """15 colours, 12-bit palette; pen 0 = transparent. Median cut picks n-accents colours from the
    opaque pixels, then up to `accents` slots go to small, far-off colour groups that median cut
    drops (red eyes, the glowing wand tip...)."""
    px = rgb[al].astype(float)
    im = Image.fromarray(px.astype(np.uint8).reshape(1, -1, 3), "RGB").quantize(
        colors=n - accents, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    pal = np.array(im.getpalette()[:3 * (n - accents)], float).reshape(-1, 3)
    for _ in range(accents):
        d = np.sqrt(((px[:, None, :] - pal[None]) ** 2).sum(-1)).min(1)
        far = d > 48
        if far.sum() < 2:
            break
        worst = px[np.argmax(d)]
        grp = far & (np.sqrt(((px - worst) ** 2).sum(-1)) < 48)
        pal = np.vstack([pal, px[grp].mean(0)])
    q = lambda v: int(min(15, round(v / 17)))
    pal12 = [(q(r) << 8) | (q(g) << 4) | q(b) for r, g, b in pal]
    c12 = np.array([[(p >> 8) * 17, ((p >> 4) & 15) * 17, (p & 15) * 17] for p in pal12], float)
    idx = np.sqrt(((px[:, None, :] - c12[None]) ** 2).sum(-1)).argmin(1)
    pens = np.zeros(al.shape, np.int64)
    pens[al] = idx + 1
    pal12 = [0x000] + pal12 + [0x000] * (n - len(pal12))
    return pens, pal12[:16]


def build():
    sprites = []
    for name in NAMES:
        rgb, al = load(name)
        pens, pal = quantise(rgb, al)
        sprites.append((name, pens, pal))
    return sprites


def layout(sprites):
    base, out = [], []
    for name, pens, pal in sprites:
        base.append(len(out))
        out += pens.reshape(-1).tolist()
    return base, out


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--sheet", help="original monster sheet (re-crop the five monsters)")
    ap.add_argument("--out", required=True, help="fpga_mouse_oled/mem")
    ap.add_argument("--png", help="preview of all sprites at 4x")
    a = ap.parse_args()
    os.makedirs(SRC, exist_ok=True)
    if a.sheet:
        crop_sheet(a.sheet)
    sprites = build()
    base, rom = layout(sprites)
    with open(os.path.join(a.out, "def_sprite.mem"), "w", newline="\n") as f:
        f.write("".join(f"{v:x}\n" for v in rom))
    with open(os.path.join(a.out, "def_spritepal.mem"), "w", newline="\n") as f:
        for _, _, pal in sprites:
            f.write("".join(f"{c:03x}\n" for c in pal))
        f.write("".join("000\n" for _ in range(16)))           # type 7 unused
    for (name, pens, _), b in zip(sprites, base):
        print(f"{name:9s} {pens.shape[1]:3d} x {pens.shape[0]:3d}  base {b:5d}")
    print(f"ROM entries {len(rom)} ({len(rom) * 4 / 1024:.1f} kbit)")
    if a.png:
        tiles = []
        for name, pens, pal in sprites:
            c = np.array([[(p >> 8) * 17, ((p >> 4) & 15) * 17, (p & 15) * 17] for p in pal])
            img = np.where((pens > 0)[..., None], c[pens], [40, 20, 40]).astype(np.uint8)
            tiles.append(Image.fromarray(img).resize((pens.shape[1] * 4, pens.shape[0] * 4), Image.NEAREST))
        W = sum(t.width for t in tiles) + 8 * len(tiles)
        canvas = Image.new("RGB", (W, max(t.height for t in tiles)), (0, 0, 0))
        x = 0
        for t in tiles:
            canvas.paste(t, (x, 0))
            x += t.width + 8
        canvas.save(a.png)
