"""Export everything the FPGA project needs from a trained parameter set.

Writes, in the fpga_mouse_oled folder layout:
  mem/conv_weights.mem conv_biases.mem fc_weights.mem fc_biases.mem   (Q8.8 signed16 hex)
  test_vectors/<15 CNN vectors>/...                                   (tb_cnn_core layer-by-layer data)
  evaluation.json                                                     (old vs new accuracy)

The 15 CNN vectors keep their names and input images; only the expected layer
values change with the weights. stress_* and rounding vectors do not depend on
the trained weights and are not touched.

Usage: python export_fpga_files.py --params fpga_retrained/cnn_params_fp.npz \
          --old-mem <folder with the old 4 parameter .mem files> --data ./data/MNIST/raw \
          --old-vectors <old test_vectors folder> --out fpga_export
"""
import argparse
import json
import os
import shutil

import numpy as np

import fpga_cnn as F

VECTOR_FILES = (("input", 1), ("conv_acc", 6), ("relu_acc", 6), ("relu_q8", 4), ("pool_q8", 4),
                ("flat_q8", 4), ("fc_acc", 12), ("logits_q8", 8), ("prediction", 1))


def write_vector(directory, x, q, meta):
    os.makedirs(directory, exist_ok=True)
    t = F.int_forward(x.reshape(1, 28, 28), q, trace=True)
    conv = t["conv_acc"].reshape(3, 26, 26)
    arrays = dict(input=x.reshape(1, 28, 28).astype(np.int64), conv_acc=conv, relu_acc=np.maximum(conv, 0),
                  relu_q8=t["relu_q8"].reshape(3, 26, 26), pool_q8=t["pool_q8"].reshape(3, 13, 13),
                  flat_q8=t["pool_q8"].reshape(507), fc_acc=t["fc_acc"].reshape(10),
                  logits_q8=t["logits_q8"].reshape(10), prediction=np.array(t["prediction"][0], np.int64))
    for name, digits in VECTOR_FILES:
        with open(os.path.join(directory, name + ".mem"), "w", newline="\n") as f:
            f.write(F.hex_lines(arrays[name], digits))
    np.savez(os.path.join(directory, "trace_int64.npz"), **{k: arrays[k].astype(np.int64) for k, _ in VECTOR_FILES})
    meta = dict(meta)
    meta["prediction"] = int(arrays["prediction"])
    with open(os.path.join(directory, "expected.json"), "w", newline="\n") as f:
        json.dump(meta, f, indent=2, ensure_ascii=False)
        f.write("\n")
    return int(arrays["prediction"])


def evaluate(q, sets, y):
    out = {}
    for name, X in sets.items():
        _, p = F.int_forward(X, q)
        cm = np.zeros((10, 10), np.int64)
        np.add.at(cm, (y, p), 1)
        out[name] = dict(accuracy=float((p == y).mean()),
                         per_class=[float(cm[d, d] / cm[d].sum()) for d in range(10)],
                         confusion_true_rows=cm.tolist())
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--params", required=True)
    ap.add_argument("--old-mem", required=True)
    ap.add_argument("--data", required=True)
    ap.add_argument("--old-vectors", required=True)
    ap.add_argument("--testsets", default=None, help="npz with T1,T2,T3,y (built if missing)")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    p = dict(np.load(a.params))
    q = F.quantize_params(p)
    old_q = F.load_param_mems(a.old_mem)
    memdir = os.path.join(a.out, "mem")
    F.write_param_mems(memdir, q)

    _, _, tex, tey = F.load_mnist(a.data)
    if a.testsets and os.path.exists(a.testsets):
        z = np.load(a.testsets)
        T1, T2, T3 = z["T1"], z["T2"], z["T3"]
    else:
        T1 = F.binarize(tex)
        T2 = F.hw_normalize(T1)[0]
        rng = np.random.default_rng(12345)
        T3 = F.hw_normalize(np.concatenate([F.mouse_strokes(T1[i:i + 2000], rng) for i in range(0, 10000, 2000)]))[0]

    vec_out = os.path.join(a.out, "test_vectors")
    names = sorted(n for n in os.listdir(a.old_vectors)
                   if os.path.exists(os.path.join(a.old_vectors, n, "expected.json")) and not n.startswith("stress"))
    preds = {}
    for name in names:
        src = os.path.join(a.old_vectors, name)
        meta = json.load(open(os.path.join(src, "expected.json"), encoding="utf-8"))
        meta.pop("prediction", None)
        x = F.read_mem(os.path.join(src, "input.mem"))
        preds[name] = write_vector(os.path.join(vec_out, name), x, q, meta)

    sets = {"T1_raw_mnist": T1, "T2_mnist_through_hw_normalizer": T2, "T3_mouse_drawn_through_hw_normalizer": T3}
    report = dict(test_sets={"T1_raw_mnist": "MNIST test, binarized (>0.3), not normalized (old notebook metric)",
                             "T2_mnist_through_hw_normalizer": "MNIST test through the bit-exact input_normalizer.v model",
                             "T3_mouse_drawn_through_hw_normalizer": "MNIST test re-drawn as 2x2-brush mouse strokes at random size/position, then normalizer"},
                  old=evaluate(old_q, sets, tey), new=evaluate(q, sets, tey),
                  vector_predictions=preds)
    with open(os.path.join(a.out, "evaluation.json"), "w", newline="\n") as f:
        json.dump(report, f, indent=1)
    for k in sets:
        o, n = report["old"][k], report["new"][k]
        print(f"{k:38s} old {100 * o['accuracy']:5.2f}% -> new {100 * n['accuracy']:5.2f}%   "
              f"7: {100 * o['per_class'][7]:4.1f}->{100 * n['per_class'][7]:4.1f}  "
              f"9: {100 * o['per_class'][9]:4.1f}->{100 * n['per_class'][9]:4.1f}")


if __name__ == "__main__":
    main()
