"""Retrain the FPGA CNN for what the board actually feeds it.

The board does not show the CNN raw MNIST digits. Every drawing goes through
rtl/input_normalizer.v: bounding box -> longest side 20 px -> bounding box
centred. MNIST digits are centred by centre of mass instead, which moves
top-heavy digits (7, 9) by 2-3 px. The original weights were trained on raw
MNIST only, so on the board 7 and 9 were mostly misread.

This script trains the same network (Conv(1,3,3x3) -> ReLU -> MaxPool2 -> FC(507,10),
5110 parameters, so cnn_core.v does not change) on:
  A) MNIST digits with random rotation/shear/aspect/stroke thickness, then the
     bit-exact hardware normalizer;
  B) the same digits re-drawn like the mouse does (1-px skeleton, random size and
     position, straight segments, 2x2 brush), then the hardware normalizer.
The last epochs train with Q8.8-rounded weights (quantisation-aware), and the
model is chosen on held-out data with the bit-exact integer model.

Usage:  python train_fpga_cnn.py --data ./data/MNIST/raw --out ./fpga_retrained
Only NumPy is needed.
"""
import argparse
import json
import os
import time

import numpy as np

import fpga_cnn as F


def make_mnist_batch(u8, rng, chunk=5000):
    out = []
    for i in range(0, len(u8), chunk):
        warped = F.affine_sample(u8[i:i + chunk], rng, max_rot=15, max_shear=0.3,
                                 scale=(0.9, 1.1), aspect=(0.75, 1.3), shift=0.0)
        thr = rng.uniform(0.15, 0.6, len(warped)).astype(np.float32)[:, None, None]
        b = (warped.astype(np.float32) / 255.0 > thr).astype(np.uint8)
        out.append(F.hw_normalize(b)[0])
    return np.concatenate(out)


def make_mouse_batch(skel, rng, chunk=5000):
    out = []
    for i in range(0, len(skel), chunk):
        canv = F.mouse_strokes(None, rng, skeleton=skel[i:i + chunk])
        out.append(F.hw_normalize(canv)[0])
    return np.concatenate(out)


def int_accuracy(params, X, y):
    _, p = F.int_forward(X, F.quantize_params(params))
    return float((p == y).mean()), p


def per_class(p, y):
    return [float((p[y == d] == d).mean()) for d in range(10)]


def train(args):
    rng = np.random.default_rng(args.seed)
    trx, try_, tex, tey = F.load_mnist(args.data)
    n_val = 5000
    tr_u8, tr_y = trx[:-n_val], try_[:-n_val]
    va_u8, va_y = trx[-n_val:], try_[-n_val:]
    t0 = time.time()
    tr_skel = np.concatenate([F.thin(F.binarize(tr_u8[i:i + 5000])) for i in range(0, len(tr_u8), 5000)])
    va_bin = F.binarize(va_u8)
    vrng = np.random.default_rng(1000)
    V2 = F.hw_normalize(va_bin)[0]
    V3 = F.hw_normalize(F.mouse_strokes(va_bin, vrng))[0]
    print(f"prepared skeletons and validation sets in {time.time() - t0:.0f}s", flush=True)

    params = F.init_params(rng, args.channels)
    params = {k: v.astype(np.float64) for k, v in params.items()}
    opt = F.Adam(params, lr=args.lr, weight_decay=args.weight_decay)
    best = (-1.0, None, -1)
    history = []
    total = args.epochs + args.qat_epochs
    for epoch in range(total):
        qat = epoch >= args.epochs
        if not qat:
            lr = args.lr_min + 0.5 * (args.lr - args.lr_min) * (1 + np.cos(np.pi * epoch / args.epochs))
        else:
            e = epoch - args.epochs
            lr = args.qat_lr * (1 - e / max(1, args.qat_epochs))
        te = time.time()
        XB = make_mouse_batch(tr_skel, rng)
        # mouse_frac of each epoch is mouse-style drawings, the rest augmented MNIST
        n_mnist = int(round(len(XB) * (1 - args.mouse_frac) / args.mouse_frac))
        pick = rng.permutation(len(tr_u8))[:n_mnist]
        XA = make_mnist_batch(tr_u8[pick], rng)
        X = np.concatenate([XA, XB]); Y = np.concatenate([tr_y[pick], tr_y])
        perm = rng.permutation(len(X))
        losses = []
        opt.lr = lr
        for i in range(0, len(X), args.batch):
            idx = perm[i:i + args.batch]
            fp = {k: F.quantize_q88(v) / 256.0 for k, v in params.items()} if qat else params
            loss, g, _ = F.loss_and_grads(X[idx], Y[idx], fp, label_smoothing=args.label_smoothing)
            opt.step(params, g)
            losses.append(loss)
        a2, p2 = int_accuracy(params, V2, va_y)
        a3, p3 = int_accuracy(params, V3, va_y)
        score = 0.5 * (a2 + a3)
        pc3 = per_class(p3, va_y)
        history.append(dict(epoch=epoch + 1, qat=qat, lr=lr, loss=float(np.mean(losses)), val_norm=a2,
                            val_mouse=a3, val_mouse_7=pc3[7], val_mouse_9=pc3[9]))
        mark = ""
        if score > best[0]:
            best = (score, {k: v.copy() for k, v in params.items()}, epoch + 1)
            mark = " *"
        print(f"epoch {epoch + 1:2d}/{total} {'QAT ' if qat else ''}lr {lr:.1e} loss {np.mean(losses):.4f} "
              f"val(normalized MNIST) {100 * a2:5.2f}%  val(mouse) {100 * a3:5.2f}%  "
              f"mouse 7:{100 * pc3[7]:4.1f}% 9:{100 * pc3[9]:4.1f}%  ({time.time() - te:.0f}s){mark}", flush=True)
    print(f"best epoch {best[2]} (validation score {100 * best[0]:.2f}%)")
    return best[1], history, best[2]


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="./data/MNIST/raw")
    ap.add_argument("--out", default="./fpga_retrained")
    ap.add_argument("--epochs", type=int, default=30)
    ap.add_argument("--qat-epochs", type=int, default=6)
    ap.add_argument("--batch", type=int, default=128)
    ap.add_argument("--lr", type=float, default=3e-3)
    ap.add_argument("--lr-min", type=float, default=5e-5)
    ap.add_argument("--qat-lr", type=float, default=3e-4)
    ap.add_argument("--weight-decay", type=float, default=0.0)
    ap.add_argument("--label-smoothing", type=float, default=0.05)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--mouse-frac", type=float, default=0.5, help="share of mouse-style samples per epoch")
    ap.add_argument("--channels", type=int, default=3, help="conv filters; the FPGA cnn_core.v has 3")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    params, history, best_epoch = train(args)
    np.savez(os.path.join(args.out, "cnn_params_fp.npz"), **params)
    json.dump(dict(args=vars(args), best_epoch=best_epoch, history=history),
              open(os.path.join(args.out, "training_history.json"), "w"), indent=1)
    F.write_param_mems(args.out, F.quantize_params(params))
    print("wrote", args.out)
