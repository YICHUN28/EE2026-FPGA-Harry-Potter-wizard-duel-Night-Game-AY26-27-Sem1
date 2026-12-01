# Retrained CNN weights: fixing 7 and 9 on the board

## Why 7 and 9 were misread

The board never shows the CNN a raw MNIST digit. Every drawing first goes
through `rtl/input_normalizer.v`, which crops the bounding box, scales the
longest side to 20 px and **centres the bounding box** in 28x28.

MNIST digits are centred by **centre of mass** instead. For most digits the two
centres are about 1 px apart, but 7 and 9 are top-heavy: the normalizer moves
them 2.9 px and 2.3 px compared with MNIST. The old weights were trained only on
raw MNIST, and this tiny network (one 3x3 conv layer, then a linear layer) is
not tolerant to shifts, so on the board:

| Old weights, MNIST test digits | all digits | 7 | 9 |
|---|---|---|---|
| raw MNIST (what the notebook measured) | 92.3% | 91.7% | 93.6% |
| through the board's normalizer | 71.8% | 28.3% | 34.6% |

7 was mostly read as 2 or 3, and 9 as 8 or 4.

## What changed

Same network, same 5110 parameters, same Q8.8 `.mem` format, so **no RTL
change**. Only the training data changed. The network is trained on what the
board actually feeds it:

- **MNIST, normalized:** MNIST digits with random rotation, shear, aspect and
  stroke thickness, passed through a bit-exact Python copy of
  `input_normalizer.v`.
- **Mouse-style, normalized:** the same digits re-drawn the way the mouse draws
  them (1-pixel skeleton, random size and position on the 28x28 canvas,
  straight segments, 2x2 brush), then passed through the same normalizer.
- **Fixed point:** the last epochs train with Q8.8-rounded weights. The model is
  chosen on 5000 held-out training digits using a bit-exact Python copy of
  `cnn_core.v`.

## Results (10,000 MNIST test digits, bit-exact integer model)

| Test set | all digits: old -> new | 7: old -> new | 9: old -> new |
|---|---|---|---|
| raw MNIST (not what the board sees) | 92.2% -> **87.4%** | 91.7% -> **76.8%** | 93.6% -> **52.7%** |
| MNIST through the board's normalizer | 71.8% -> **96.7%** | 28.3% -> **96.2%** | 34.6% -> **94.9%** |
| simulated mouse drawings through the normalizer | 60.4% -> **90.5%** | 25.4% -> **92.1%** | 33.7% -> **86.9%** |

New weights, simulated mouse drawings, per digit: 0: 97.4%, 1: 97.6%, 2: 86.1%, 3: 93.2%, 4: 88.6%, 5: 90.5%, 6: 90.3%, 7: 92.1%, 8: 81.1%, 9: 86.9%

"Mouse-style" digits are simulated, so your real drawings will score somewhat
differently. Small drawings are the hardest: when the normalizer scales them up,
the strokes get thick. Drawing the digit large (most of the canvas) works best.

Raw MNIST accuracy went down because the board never feeds raw MNIST. The RAW
switch (`sw[1]`) skips the normalizer, so keep it off (NORM mode) for drawing.

## Files

| File | What it is |
|---|---|
| `../mem/conv_weights.mem`, `conv_biases.mem`, `fc_weights.mem`, `fc_biases.mem` | new Q8.8 weights |
| `../test_vectors/<15 CNN vectors>/` | `tb_cnn_core` expected values for the new weights (same names and inputs) |
| `fpga_cnn.py` | NumPy library: bit-exact normalizer and CNN, training model, mouse-stroke simulator |
| `train_fpga_cnn.py` | training script that produced these weights |
| `export_fpga_files.py` | writes the `.mem` files, test vectors and `evaluation.json` |
| `cnn_params_fp.npz` | float weights (`conv_w` 3x1x3x3, `conv_b`, `fc_w` 10x507, `fc_b`) |
| `evaluation.json`, `training_history.json` | full results, per-digit accuracy, confusion matrices |

The `stress_*`, `rounding_*` and `normalize_*` test vectors don't depend on
the weights and are unchanged.

## Install

See `../CHANGES_MODEL.txt`. The new weights are already in `../mem/` and `../test_vectors/`.

## Retrain or keep improving

Needs Python 3 with NumPy only (no PyTorch, no SciPy). Run from this folder:

```
python train_fpga_cnn.py --data <path>/data/MNIST/raw --out fpga_retrained --seed 1
python export_fpga_files.py --params fpga_retrained/cnn_params_fp.npz \
    --old-mem <old fpga_parameters folder> --data <path>/data/MNIST/raw \
    --old-vectors <old test_vectors folder> --out fpga_export
```

With the default settings and `--seed 1` this is the run that produced the
delivered weights (bit-identical on the machine used here; other NumPy versions
or thread counts can give slightly different floats). Training takes about
15 minutes on one CPU core. To load the weights into the
PyTorch `CNN` class from the notebook (not tested here, because PyTorch was not
available in this environment):

```python
import numpy as np, torch
p = np.load("cnn_params_fp.npz")
model.load_state_dict({"conv.weight": torch.tensor(p["conv_w"], dtype=torch.float32),
                       "conv.bias":   torch.tensor(p["conv_b"], dtype=torch.float32),
                       "fc.weight":   torch.tensor(p["fc_w"],   dtype=torch.float32),
                       "fc.bias":     torch.tensor(p["fc_b"],   dtype=torch.float32)})
```

Images fed to it in PyTorch must be normalized the same way the board does
(`fpga_cnn.hw_normalize`), or you will see the old 7/9 problem in reverse.

## Next step if you need more

With 8 conv filters instead of 3 (an RTL change in `cnn_core.v`), the same
training reached 92.8% on simulated mouse digits (7: 93.7%, 9: 89.8%),
compared with 90.5% for these 3-filter weights. That is a modest gain for a
bigger design. The
biggest remaining gain would likely come from training on your own real
drawings captured from the board.

## VGA screen reference model

`vga_reference.py` is a bit-exact Python model of the 640x480 VGA screen drawn by
`rtl/vga_display.v` (font: `font_rom.txt`, from the public-domain font8x8). It writes the
reference data that `sim/tb_vga.sv` and `sim/tb_full_system.sv` compare against:

```
python vga_reference.py --mem ../mem --out ../test_vectors/vga        # add --png for pictures
```

Run it again after changing the screen layout.
