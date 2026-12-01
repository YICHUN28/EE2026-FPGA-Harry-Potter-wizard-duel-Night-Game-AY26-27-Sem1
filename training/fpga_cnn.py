"""NumPy toolkit for the Basys3 mouse/OLED CNN (Conv(1,3,3x3) -> ReLU -> MaxPool2 -> FC(507,10)).

Everything here matches the FPGA RTL bit for bit:
  hw_normalize()  == rtl/input_normalizer.v   (bounding box -> longest side 20 px -> centred box)
  int_forward()   == rtl/cnn_core.v           (Q8.8 weights, signed24 conv, signed48 FC, RNE logits)
Only NumPy is required (no PyTorch, no SciPy).
"""
import gzip
import os
import struct

import numpy as np

# ----------------------------------------------------------------------------- MNIST
def load_mnist(raw_dir):
    """Return (train_x, train_y, test_x, test_y); images uint8 (N,28,28)."""
    def read(name):
        path = os.path.join(raw_dir, name)
        opener = gzip.open if not os.path.exists(path) and os.path.exists(path + ".gz") else open
        if opener is gzip.open:
            path += ".gz"
        with opener(path, "rb") as f:
            data = f.read()
        magic = struct.unpack(">I", data[:4])[0]
        if magic == 2051:
            n, rows, cols = struct.unpack(">III", data[4:16])
            return np.frombuffer(data, np.uint8, offset=16).reshape(n, rows, cols)
        if magic == 2049:
            n = struct.unpack(">I", data[4:8])[0]
            return np.frombuffer(data, np.uint8, offset=8).astype(np.int64)
        raise ValueError(f"bad MNIST file {path}")
    return (read("train-images-idx3-ubyte"), read("train-labels-idx1-ubyte"),
            read("t10k-images-idx3-ubyte"), read("t10k-labels-idx1-ubyte"))


def binarize(u8, threshold=0.3):
    """Same rule as the notebook: (pixel/255 > threshold) -> 1."""
    return (u8.astype(np.float32) / 255.0 > np.float32(threshold)).astype(np.uint8)


# ----------------------------------------------------------------------------- hardware normalizer
def hw_normalize(imgs, normalize=True):
    """Bit-exact model of input_normalizer.v for a batch (N,28,28) of 0/1 images.

    Returns (out, empty): out uint8 (N,28,28); empty bool (N,) means the board
    reports EMPTY and does not run the CNN.
    """
    imgs = (np.asarray(imgs) != 0)
    n = imgs.shape[0]
    found = imgs.reshape(n, -1).any(axis=1)
    if not normalize:
        return np.where(found[:, None, None], imgs, 0).astype(np.uint8), ~found
    cols = imgs.any(axis=1)                      # (N,28) x has a pixel
    rows = imgs.any(axis=2)                      # (N,28) y has a pixel
    min_x = np.argmax(cols, axis=1); max_x = 27 - np.argmax(cols[:, ::-1], axis=1)
    min_y = np.argmax(rows, axis=1); max_y = 27 - np.argmax(rows[:, ::-1], axis=1)
    width = max_x - min_x + 1
    height = max_y - min_y + 1
    longest = np.where((max_x - min_x) > (max_y - min_y), width, height)
    dst_w = (width * 20 + (longest >> 1)) // longest
    dst_h = (height * 20 + (longest >> 1)) // longest
    dst_w = np.where(dst_w == 0, 1, dst_w) & 63
    dst_h = np.where(dst_h == 0, 1, dst_h) & 63
    off_x = ((28 - dst_w) & 63) >> 1
    off_y = ((28 - dst_h) & 63) >> 1
    m = np.arange(28)[None, :]
    dx = m - off_x[:, None]
    dy = m - off_y[:, None]
    xvalid = (dx >= 0) & (dx < dst_w[:, None])
    yvalid = (dy >= 0) & (dy < dst_h[:, None])
    qx = ((2 * np.maximum(dx, 0) + 1) * width[:, None]) // (2 * dst_w[:, None])
    qy = ((2 * np.maximum(dy, 0) + 1) * height[:, None]) // (2 * dst_h[:, None])
    xmap = np.where(xvalid, (min_x[:, None] + (qx & 31)) & 31, 0)
    ymap = np.where(yvalid, (min_y[:, None] + (qy & 31)) & 31, 0)
    idx = np.arange(n)[:, None, None]
    src = imgs[idx, ymap[:, :, None], xmap[:, None, :]]
    out = src & xvalid[:, None, :] & yvalid[:, :, None] & found[:, None, None]
    return out.astype(np.uint8), ~found


# ----------------------------------------------------------------------------- fixed point
def quantize_q88(x):
    """Nearest, ties-to-even, then saturate to signed16 (same as the notebook export)."""
    return np.clip(np.rint(np.asarray(x, np.float64) * 256.0), -32768, 32767).astype(np.int64)


def quantize_params(p):
    return {k: quantize_q88(v) for k, v in p.items()}


def round_fc(value):
    """cnn_core.v round_fc: value/256 nearest ties-to-even, saturate signed32."""
    v = np.asarray(value, np.int64)
    q = v >> 8
    r = v & 255
    q = q + ((r > 128) | ((r == 128) & ((q & 1) == 1)))
    return np.clip(q, -2**31, 2**31 - 1)


def int_forward(x, q, trace=False):
    """Bit-exact cnn_core.v. x: (N,28,28) 0/1. q: int params (conv_w (3,1,3,3) or 27, conv_b, fc_w (10,507), fc_b)."""
    x = np.asarray(x, np.int64)
    n = x.shape[0]
    C = np.asarray(q["conv_w"]).size // 9          # 3 on the current FPGA
    w = np.asarray(q["conv_w"], np.int64).reshape(C, 3, 3)
    b = np.asarray(q["conv_b"], np.int64).reshape(C)
    fw = np.asarray(q["fc_w"], np.int64).reshape(10, C * 169)
    fb = np.asarray(q["fc_b"], np.int64).reshape(10)
    conv = np.zeros((n, C, 26, 26), np.int64)
    for c in range(C):
        for ky in range(3):
            for kx in range(3):
                conv[:, c] += x[:, ky:ky + 26, kx:kx + 26] * w[c, ky, kx]
    conv += b[None, :, None, None]
    relu = np.clip(conv, 0, 32767)
    pool = relu.reshape(n, C, 13, 2, 13, 2).max(axis=(3, 5))
    flat = pool.reshape(n, C * 169)
    fc = flat @ fw.T + (fb << 8)[None, :]
    logits = round_fc(fc)
    pred = np.argmax(logits, axis=1)            # first maximum, as in the RTL
    if trace:
        return dict(conv_acc=conv.reshape(n, -1), relu_q8=relu.reshape(n, -1), pool_q8=flat,
                    fc_acc=fc, logits_q8=logits, prediction=pred)
    return logits, pred


def hex_lines(values, digits):
    mask = (1 << (4 * digits)) - 1
    return "".join(f"{int(v) & mask:0{digits}x}\n" for v in np.asarray(values).reshape(-1))


def read_mem(path, digits=None, signed_bits=None):
    vals = [int(t, 16) for t in open(path).read().split()]
    if signed_bits:
        vals = [v - (1 << signed_bits) if v >= 1 << (signed_bits - 1) else v for v in vals]
    return np.array(vals, np.int64)


def load_param_mems(directory):
    return dict(conv_w=read_mem(os.path.join(directory, "conv_weights.mem"), signed_bits=16).reshape(3, 1, 3, 3),
                conv_b=read_mem(os.path.join(directory, "conv_biases.mem"), signed_bits=16),
                fc_w=read_mem(os.path.join(directory, "fc_weights.mem"), signed_bits=16).reshape(10, 507),
                fc_b=read_mem(os.path.join(directory, "fc_biases.mem"), signed_bits=16))


def write_param_mems(directory, q):
    os.makedirs(directory, exist_ok=True)
    for name, key in (("conv_weights.mem", "conv_w"), ("conv_biases.mem", "conv_b"),
                      ("fc_weights.mem", "fc_w"), ("fc_biases.mem", "fc_b")):
        with open(os.path.join(directory, name), "w", newline="\n") as f:
            f.write(hex_lines(q[key], 4))


# ----------------------------------------------------------------------------- float model (training)
def init_params(rng, channels=3):
    """PyTorch-style uniform init. channels=3 is the current FPGA network."""
    k1 = 1.0 / np.sqrt(9.0)
    k2 = 1.0 / np.sqrt(channels * 169.0)
    return dict(conv_w=rng.uniform(-k1, k1, (channels, 1, 3, 3)), conv_b=rng.uniform(-k1, k1, channels),
                fc_w=rng.uniform(-k2, k2, (10, channels * 169)), fc_b=rng.uniform(-k2, k2, 10))


def _patches(x, dtype=np.float32):
    """(N,28,28) -> (N,26,26,9) 3x3 patches, order ky*3+kx (cross-correlation, no flip)."""
    x = np.asarray(x, dtype)
    return np.stack([x[:, ky:ky + 26, kx:kx + 26] for ky in range(3) for kx in range(3)], axis=-1)


def float_forward(x, p, cache=False, dtype=np.float32):
    P = _patches(x, dtype)
    C = p["conv_w"].shape[0]
    W = p["conv_w"].reshape(C, 9).astype(dtype)
    z = P @ W.T + p["conv_b"].astype(dtype)               # (N,26,26,C)
    a = np.maximum(z, 0)
    n = a.shape[0]
    blocks = a.reshape(n, 13, 2, 13, 2, C)
    pooled = blocks.max(axis=(2, 4))                       # (N,13,13,C)
    flat = pooled.transpose(0, 3, 1, 2).reshape(n, C * 169)  # c*169+y*13+x
    logits = flat @ p["fc_w"].T.astype(dtype) + p["fc_b"].astype(dtype)
    if cache:
        return logits, (P, z, blocks, pooled, flat)
    return logits


def loss_and_grads(x, y, p, label_smoothing=0.0, dtype=np.float32):
    logits, (P, z, blocks, pooled, flat) = float_forward(x, p, cache=True, dtype=dtype)
    n = x.shape[0]
    C = p["conv_w"].shape[0]
    m = logits.max(axis=1, keepdims=True)
    e = np.exp(logits - m)
    prob = e / e.sum(axis=1, keepdims=True)
    target = np.full((n, 10), label_smoothing / 10.0, dtype)
    target[np.arange(n), y] += 1.0 - label_smoothing
    loss = float(-(target * np.log(prob + 1e-12)).sum() / n)
    dlog = (prob - target) / n
    g = {"fc_w": dlog.T @ flat, "fc_b": dlog.sum(axis=0)}
    dflat = dlog @ p["fc_w"].astype(dtype)
    dpool = dflat.reshape(n, C, 13, 13).transpose(0, 2, 3, 1)       # (N,13,13,C)
    # route the gradient to the (first) maximum of each 2x2 block
    mask = blocks == pooled[:, :, None, :, None, :]
    first = np.cumsum(mask.transpose(0, 1, 3, 5, 2, 4).reshape(n, 13, 13, C, 4), axis=-1) == 1
    first &= mask.transpose(0, 1, 3, 5, 2, 4).reshape(n, 13, 13, C, 4)
    da = (first * dpool[..., None]).reshape(n, 13, 13, C, 2, 2).transpose(0, 1, 4, 2, 5, 3).reshape(n, 26, 26, C)
    dz = da * (z > 0)
    g["conv_w"] = (dz.reshape(-1, C).T @ P.reshape(-1, 9)).reshape(C, 1, 3, 3)
    g["conv_b"] = dz.reshape(-1, C).sum(axis=0)
    return loss, g, logits


class Adam:
    def __init__(self, params, lr=1e-3, b1=0.9, b2=0.999, eps=1e-8, weight_decay=0.0):
        self.lr, self.b1, self.b2, self.eps, self.wd = lr, b1, b2, eps, weight_decay
        self.m = {k: np.zeros_like(v) for k, v in params.items()}
        self.v = {k: np.zeros_like(v) for k, v in params.items()}
        self.t = 0

    def step(self, params, grads):
        self.t += 1
        for k in params:
            g = grads[k].astype(np.float64)
            if self.wd and k.endswith("_w"):
                g = g + self.wd * params[k]
            self.m[k] = self.b1 * self.m[k] + (1 - self.b1) * g
            self.v[k] = self.b2 * self.v[k] + (1 - self.b2) * g * g
            mh = self.m[k] / (1 - self.b1 ** self.t)
            vh = self.v[k] / (1 - self.b2 ** self.t)
            params[k] -= self.lr * mh / (np.sqrt(vh) + self.eps)


# ----------------------------------------------------------------------------- augmentation
def affine_sample(u8, rng, max_rot=15, max_shear=0.3, scale=(0.85, 1.15), aspect=(0.8, 1.25), shift=2.0):
    """Random affine warp of grayscale MNIST (bilinear, about the image centre)."""
    n = u8.shape[0]
    th = np.deg2rad(rng.uniform(-max_rot, max_rot, n))
    sh = rng.uniform(-max_shear, max_shear, n)
    s = rng.uniform(*scale, n)
    asp = np.exp(rng.uniform(np.log(aspect[0]), np.log(aspect[1]), n))
    sx, sy = s * np.sqrt(asp), s / np.sqrt(asp)
    c, si = np.cos(th), np.sin(th)
    # forward A = R @ Shear @ S ; we need the inverse for sampling
    a11, a12 = c * sx, (c * sh - si) * sy
    a21, a22 = si * sx, (si * sh + c) * sy
    det = a11 * a22 - a12 * a21
    i11, i12, i21, i22 = a22 / det, -a12 / det, -a21 / det, a11 / det
    tx, ty = rng.uniform(-shift, shift, n), rng.uniform(-shift, shift, n)
    yy, xx = np.mgrid[0:28, 0:28].astype(np.float32)
    X = xx[None] - 13.5 - tx[:, None, None]
    Y = yy[None] - 13.5 - ty[:, None, None]
    srcx = i11[:, None, None] * X + i12[:, None, None] * Y + 13.5
    srcy = i21[:, None, None] * X + i22[:, None, None] * Y + 13.5
    x0 = np.floor(srcx).astype(np.int64); y0 = np.floor(srcy).astype(np.int64)
    fx = srcx - x0; fy = srcy - y0
    img = np.pad(u8.astype(np.float32), ((0, 0), (1, 1), (1, 1)))
    def at(yi, xi):
        yi = np.clip(yi + 1, 0, 29); xi = np.clip(xi + 1, 0, 29)
        return img[np.arange(n)[:, None, None], yi, xi]
    out = (at(y0, x0) * (1 - fx) * (1 - fy) + at(y0, x0 + 1) * fx * (1 - fy) +
           at(y0 + 1, x0) * (1 - fx) * fy + at(y0 + 1, x0 + 1) * fx * fy)
    return np.clip(out, 0, 255).astype(np.uint8)


def thin(binary):
    """Zhang-Suen thinning for a batch (N,H,W) of 0/1 images -> 1-pixel skeletons."""
    img = np.pad(np.asarray(binary, np.uint8), ((0, 0), (1, 1), (1, 1)))
    while True:
        changed = False
        for step in (0, 1):
            p = img
            P2 = p[:, :-2, 1:-1]; P3 = p[:, :-2, 2:]; P4 = p[:, 1:-1, 2:]; P5 = p[:, 2:, 2:]
            P6 = p[:, 2:, 1:-1]; P7 = p[:, 2:, :-2]; P8 = p[:, 1:-1, :-2]; P9 = p[:, :-2, :-2]
            c = p[:, 1:-1, 1:-1]
            nb = [P2, P3, P4, P5, P6, P7, P8, P9]
            B = sum(v.astype(np.int32) for v in nb)
            seq = nb + [P2]
            A = sum(((seq[i] == 0) & (seq[i + 1] == 1)).astype(np.int32) for i in range(8))
            if step == 0:
                cond = (P2 * P4 * P6 == 0) & (P4 * P6 * P8 == 0)
            else:
                cond = (P2 * P4 * P8 == 0) & (P2 * P6 * P8 == 0)
            rm = (c == 1) & (B >= 2) & (B <= 6) & (A == 1) & cond
            if rm.any():
                changed = True
                img = img.copy()
                img[:, 1:-1, 1:-1][rm] = 0
        if not changed:
            return img[:, 1:-1, 1:-1]


def mouse_strokes(binary, rng, size=(9, 27), max_rot=12, max_shear=0.25, aspect=(0.8, 1.25),
                  wobble=0.6, brush=2, skeleton=None):
    """Re-draw digits the way the board does: 1-px skeleton -> random size/position on the
    28x28 canvas -> straight segments painted with a brush x brush block (the RTL uses 2x2).

    binary: (N,28,28) 0/1 MNIST digits (or pass skeleton= from thin()). Returns canvases
    (N,28,28) uint8 before normalization.
    """
    sk = thin(binary) if skeleton is None else skeleton
    n = sk.shape[0]
    canv = np.zeros((n, 28, 28), np.uint8)
    img_i, ys, xs = np.nonzero(sk)
    if img_i.size == 0:
        return canv
    # edges between 8-neighbour skeleton pixels (vectorised lookup in a padded id grid)
    grid = np.full((n, 29, 30), -1, np.int32)
    ids = np.arange(len(ys), dtype=np.int32)
    grid[img_i, ys, xs + 1] = ids
    e_a, e_b = [], []
    for dy, dx in ((0, 1), (1, -1), (1, 0), (1, 1)):
        j = grid[img_i, ys + dy, xs + dx + 1]
        ok = j >= 0
        e_a.append(ids[ok]); e_b.append(j[ok])
    e_a = np.concatenate(e_a); e_b = np.concatenate(e_b)
    # isolated pixels become zero-length segments so they still get drawn
    lonely = np.ones(len(ys), bool); lonely[e_a] = False; lonely[e_b] = False
    e_a = np.concatenate([e_a, ids[lonely]]); e_b = np.concatenate([e_b, ids[lonely]])
    e_img = img_i[e_a]
    pts = np.stack([xs, ys], axis=1).astype(np.float64)
    # per-image transform: centre on bbox, rotate/shear/aspect, scale to a target size, move
    th = np.deg2rad(rng.uniform(-max_rot, max_rot, n))
    sh = rng.uniform(-max_shear, max_shear, n)
    asp = np.exp(rng.uniform(np.log(aspect[0]), np.log(aspect[1]), n))
    c, s = np.cos(th), np.sin(th)
    xmin = np.full(n, 99.0); xmax = np.full(n, -1.0); ymin = np.full(n, 99.0); ymax = np.full(n, -1.0)
    np.minimum.at(xmin, img_i, pts[:, 0]); np.maximum.at(xmax, img_i, pts[:, 0])
    np.minimum.at(ymin, img_i, pts[:, 1]); np.maximum.at(ymax, img_i, pts[:, 1])
    cx = (xmin + xmax) / 2; cy = (ymin + ymax) / 2
    X = pts[:, 0] - cx[img_i]; Y = pts[:, 1] - cy[img_i]
    X, Y = X + sh[img_i] * Y, Y
    X, Y = X * np.sqrt(asp[img_i]), Y / np.sqrt(asp[img_i])
    X, Y = c[img_i] * X - s[img_i] * Y, s[img_i] * X + c[img_i] * Y
    # smooth hand wobble
    ph = rng.uniform(0, 2 * np.pi, (n, 4)); fr = rng.uniform(0.1, 0.3, (n, 2))
    X = X + wobble * np.sin(fr[img_i, 0] * Y + ph[img_i, 0]) * rng.uniform(0, 1, n)[img_i]
    Y = Y + wobble * np.sin(fr[img_i, 1] * X + ph[img_i, 1]) * rng.uniform(0, 1, n)[img_i]
    bx0 = np.full(n, 1e9); bx1 = np.full(n, -1e9); by0 = np.full(n, 1e9); by1 = np.full(n, -1e9)
    np.minimum.at(bx0, img_i, X); np.maximum.at(bx1, img_i, X)
    np.minimum.at(by0, img_i, Y); np.maximum.at(by1, img_i, Y)
    target = rng.uniform(size[0], size[1], n)              # drawn size on the canvas (pixels)
    extent = np.maximum(bx1 - bx0, by1 - by0) + 1e-6
    k = (target - (brush - 1) - 1) / extent
    k = np.minimum(k, (28 - brush) / np.maximum(bx1 - bx0, 1e-6))
    k = np.minimum(k, (28 - brush) / np.maximum(by1 - by0, 1e-6))
    X = (X - bx0[img_i]) * k[img_i]; Y = (Y - by0[img_i]) * k[img_i]
    wspan = (bx1 - bx0) * k; hspan = (by1 - by0) * k
    ox = rng.uniform(0, np.maximum(28 - brush - wspan, 0)); oy = rng.uniform(0, np.maximum(28 - brush - hspan, 0))
    X = X + ox[img_i]; Y = Y + oy[img_i]
    # draw each edge as a straight segment with dense samples, then paint the brush
    t = np.linspace(0, 1, 7)[None, :]
    sx = X[e_a][:, None] * (1 - t) + X[e_b][:, None] * t
    sy = Y[e_a][:, None] * (1 - t) + Y[e_b][:, None] * t
    gi = np.repeat(e_img, t.shape[1])
    px = np.clip(np.rint(sx.reshape(-1)).astype(np.int64), 0, 28 - brush)
    py = np.clip(np.rint(sy.reshape(-1)).astype(np.int64), 0, 28 - brush)
    for by in range(brush):
        for bx in range(brush):
            canv[gi, py + by, px + bx] = 1
    return canv
