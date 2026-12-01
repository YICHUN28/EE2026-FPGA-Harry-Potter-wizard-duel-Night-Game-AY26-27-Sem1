#!/usr/bin/env python3
"""Calibrate the rune similarity score (0..100 %) from the CNN logits.

similarity = min(100, (margin * SIM_K) >> SIM_SHIFT)
margin     = logit[prediction] - second largest logit   (Q8.8, from cnn_core)

The digits are re-drawn the way the mouse draws them (fpga_cnn.mouse_strokes) and passed
through the bit-exact normalizer and CNN models, so the margins are the ones the board sees.
Input: the per-digit JSON files of the MIT-licensed npm package "mnist" (cazala/mnist:
src/digits/<d>.json, {"data": [784 floats per sample]}), or any folder with that layout.

usage: python similarity_calib.py --digits <folder with 0.json..9.json> [--mem ../mem]
"""
import argparse, json, os
import numpy as np
import fpga_cnn as F

SIM_K, SIM_SHIFT, SIM_THRESHOLD = 5, 5, 60       # 60 % at margin 384 (1.5 logits), 100 % from margin 640


def similarity(margin, k=SIM_K, shift=SIM_SHIFT):
    return np.minimum(100, (np.maximum(margin, 0) * k) >> shift)


def load_digits(folder):
    X, y = [], []
    for d in range(10):
        a = np.asarray(json.load(open(os.path.join(folder, f"{d}.json")))["data"], np.float32)
        a = a[: a.size // 784 * 784].reshape(-1, 28, 28)
        X.append(a); y.append(np.full(len(a), d))
    return np.concatenate(X), np.concatenate(y)


def margins(logits):
    s = np.sort(logits, axis=1)
    return s[:, -1] - s[:, -2]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--digits", required=True)
    ap.add_argument("--mem", default="../mem")
    ap.add_argument("--seed", type=int, default=7)
    a = ap.parse_args()
    q = F.load_param_mems(a.mem)
    X, y = load_digits(a.digits)
    b = (X > 0.3).astype(np.uint8)
    rng = np.random.default_rng(a.seed)
    rows = []
    for name, imgs in (("MNIST, normalized", F.hw_normalize(b)[0]),
                       ("mouse-drawn, normalized", F.hw_normalize(F.mouse_strokes(b, rng))[0])):
        logits, pred = F.int_forward(imgs, q)
        m = margins(logits)
        ok = pred == y
        sim = similarity(m)
        print(f"\n{name}: {len(y)} digits, accuracy {100 * ok.mean():.1f}%")
        print("  margin percentiles (Q8.8)   correct:", np.percentile(m[ok], [10, 25, 50, 75, 90]).astype(int),
              "  wrong:", np.percentile(m[~ok], [10, 25, 50, 75, 90]).astype(int) if (~ok).any() else "-")
        print(f"  similarity: correct median {np.median(sim[ok]):.0f}%, wrong median {np.median(sim[~ok]):.0f}%")
        print(f"  threshold {SIM_THRESHOLD}%: correct casts at full power {100 * (sim[ok] >= SIM_THRESHOLD).mean():.1f}%,"
              f" misread digits at full power {100 * (sim[~ok] >= SIM_THRESHOLD).mean():.1f}%")
        rows.append((name, m, ok))
    print("\nsimilarity of each logit margin: (margin * %d) >> %d, 100 %% from margin %d"
          % (SIM_K, SIM_SHIFT, -(-(100 << SIM_SHIFT) // SIM_K)))


if __name__ == "__main__":
    main()
