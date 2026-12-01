# Harry Potter: Duel Night

A wizard-duelling game on a **Basys 3 FPGA**, written entirely in Verilog. Draw a digit with a USB mouse, and an on-chip CNN reads it as a spell rune. The game runs on a VGA monitor and an RGB OLED.

![Main menu](docs/images/main_menu.jpg)

There is **no CPU, soft core or IP block** in the design. The mouse protocol, the neural network, the game logic and the graphics are all hand-written RTL state machines and pipelines on a single 100 MHz clock.

Built for EE2026 Digital Design at NUS (group S2_17).

## Game modes

| Wizard Duel | Rune Practice |
|---|---|
| ![Wizard Duel](docs/images/wizard_duel.jpg) | ![Rune Practice](docs/images/rune_practice.jpg) |
| Two players take turns drawing runes to cast spells. Each spell has an MP cost, a cooldown and an elemental trait, and a better drawing makes a stronger spell. | Draw any digit and watch the CNN read it. The screen shows the recognised digit, the similarity score and the 28 × 28 image the network actually sees. |

| Dark Arts Defence: level select | Dark Arts Defence: gameplay |
|---|---|
| ![Level select](docs/images/defence_levels.jpg) | ![Defence gameplay](docs/images/defence_gameplay.jpg) |
| Three levels: Easy, Hard and a Boss Battle. | Monsters fall towards the castle. Draw the rune on a monster's badge to cast the spell it is weak to. |

| Boss battle | OLED companion screen |
|---|---|
| ![Boss battle](docs/images/defence_boss.jpg) | ![OLED](docs/images/oled_duel.jpg) |
| The Dark Wizard hides behind summoned snakes and charges curses. Protego reflects them. | The 96 × 64 OLED is the drawing canvas, showing whose turn it is, the result and the grade. |

## Spells

**Wizard Duel**: the digit you draw is the spell.

| Digit | Spell | MP | Effect |
|---|---|---|---|
| 1 | Spark | 1 | 8 damage; the target's spells cost +1 MP next turn |
| 2 | Fireball | 3 | 18 damage; burns for 2 turns |
| 3 | Frost | 3 | 15 damage; the target regains only 1 MP next turn |
| 4 | Thunder | 5 | 26 damage; pierces half a shield |
| 5 | Heal | 4 | +25 HP; removes Burn and Curse |
| 6 | Hex | 2 | 12 damage; the target's next attacks do half damage |
| 7 | Beam | 4 | 20 damage; ignores shields |
| 8 | Meteor | 7 | 40 damage; no MP regen for the caster next turn |
| 9 | Mana | 0 | +4 MP |
| 0 | Shield | 2 | Blocks up to 20 damage of the next attack |

The CNN's confidence grades each cast: **PERFECT** (≥ 95 %) ×1.5, **EXCELLENT** (≥ 80 %) ×1.0, **GOOD** (≥ 60 %) ×0.5, **FAIL** (below 60 %) and the turn passes. Elements: Fire beats Frost, Frost beats Storm and Storm beats Fire (×1.5, or ×0.5 the other way), and Light and Dark deal ×1.5 to each other.

**Dark Arts Defence**

| Digit | Spell | Defeats |
|---|---|---|
| 1 | Stupefy | Troll, Three-headed Dog |
| 2 | Incendio | Acromantula |
| 3 | Vipera Evanesca | the Dark Wizard's snakes |
| 7 | Expelliarmus | the Dark Wizard |
| 8 | Bombarda | Basilisk |
| 9 | Expecto Patronum | every Dementor at once |
| 0 | Protego | a 3-second shield that also reflects curses |

## Hardware

- Digilent **Basys 3** (Xilinx Artix-7 XC7A35T)
- USB mouse in the Basys 3 USB host port (PS/2 mode)
- VGA monitor (640 × 480 @ 60 Hz)
- Digilent **Pmod OLEDrgb** on Pmod port **JB**

## Controls

| Input | Action |
|---|---|
| Mouse left drag | Draw on the canvas |
| Right click | Clear the canvas |
| Middle click or **BTNC** | Recognise the drawing |
| Mouse height, **BTNU** / **BTND** | Choose a menu item |
| Left click or **BTNC** | Confirm |
| **BTNR** | Back to the start menu |
| **BTND** held 1.5 s | OLED sleep / wake |
| **SW7** | Settings and in-game manual (pauses the game) |
| **SW15–SW12** (P1), **SW0–SW3** (P2) | Duel potions: two healing (+30 HP) and two mana (+5 MP) each; one use per switch |
| **SW0**, **SW1** (Defence) | Freeze all monsters for 5 s; destroy all monsters (one use each) |

The LEDs show the unused potions and items, and the lives in Dark Arts Defence.

## How it works

![System diagram](docs/images/system_diagram.png)

**Input and recognition**
- A PS/2 state machine decodes mouse packets, and Bresenham line drawing fills a 28 × 28 canvas.
- A normaliser crops the drawing, scales it to 20 px and centres it, like MNIST.
- The CNN: one 3 × 3 convolution with 3 filters → ReLU → 2 × 2 max-pool → fully connected (507 → 10).
  - It has 5,110 parameters in Q8.8 fixed point and uses one multiply-accumulate unit, sequenced by a state machine.
  - The weights were trained in Python on MNIST digits passed through a bit-exact model of the hardware normaliser.
  - Accuracy: 96.7 % on normalised MNIST test digits, and 90.5 % on simulated mouse drawings.

**VGA renderer** (no frame buffer)
- A 640 × 480 frame would need 3.7 Mbit, about twice the block RAM on the chip. So every pixel is computed on the fly by a **13-stage pipeline**, and the sync signals are delayed 13 steps to stay aligned with it.
- **Backgrounds** are stored at 160 × 120 and scaled ×4 with bilinear interpolation. Each image is split into four BRAM banks by x/y parity, so the four neighbouring pixels are read in one cycle.
- **Layers** are composited back to front: characters, shields, spell effects, UI, then text. Each blend uses a 2-bit alpha built from shifts and adds.
- **Spell effects** are drawn procedurally, like small shaders. Distance is approximated as max + min/2.
- **Text** uses an anti-aliased proportional font (Crimson Pro). A painter state machine writes a 30 × 64 character map each frame, and a layout builder places each row by glyph width into double line buffers.
- The game state is snapshotted once per frame in vertical blanking, so the picture never tears.

![Display pipeline](docs/images/display_pipeline.png)

**Game logic**
- The duel controller handles turns, damage, elements, traits, potions and a 20-round limit.
- An MP and cooldown unit tracks each player's MP and spell cooldowns.
- The Dark Arts Defence controller handles monster spawning and falling, the boss and its snakes, curses, and cutscene handshakes with the display.

![Game state diagram](docs/images/game_state_diagram.png)

**Results** (post-route, Vivado 2025.2): meets timing at 100 MHz (WNS +0.485 ns), 13,851 LUTs (67 %), 43 of 50 BRAM tiles, 3 DSPs.

## Repository layout

```
bitstream/      Prebuilt bitstream for the Basys 3
rtl/            Verilog sources (top: basys3_cnn_top.v)
mem/            ROM contents: CNN weights, art, fonts, text ($readmemh)
constraints/    basys3.xdc
sim/            SystemVerilog testbenches
test_vectors/   Golden vectors for the testbenches
scripts/        Vivado project and simulation scripts
training/       Python: CNN training, art/font/text converters, bit-exact reference models
docs/           Subsystem notes and images
```

## Quick start: play it

A ready-made bitstream is in [`bitstream/duel_night_basys3.bit`](bitstream/duel_night_basys3.bit).

1. Connect the Basys 3 by USB, plug the Pmod OLEDrgb into **JB**, a USB mouse into the USB host port and a monitor into the VGA port.
2. In Vivado, open **Hardware Manager**, then **Open Target → Auto Connect**.
3. Choose **Program Device** and select `bitstream/duel_night_basys3.bit`.

## Build from source

1. Open Vivado and run in the Tcl console:
   ```
   source <repo>/scripts/create_project.tcl
   ```
   This creates `vivado_project/` with every source, memory file, constraint and testbench.
2. Run **Generate Bitstream** and program the Basys 3.

To run every testbench: `source <repo>/scripts/run_all_simulations.tcl`

To regenerate the `.mem` files (art, fonts, text, CNN weights), see the scripts in `training/` and `training/README.md`.

## Team

Group S2_17: Bi Jialin, Chang Yichun, Huang Shangyi, Liao Yiran. Game design and logic were developed together as a team.

## Acknowledgements

- Fonts: [Crimson Pro](https://github.com/Fonthausen/CrimsonPro) and [Gloock](https://github.com/duartp/gloock), SIL Open Font License 1.1 (licences in `training/art_src/fonts`).
- CNN structure after LeCun et al., "Gradient-based learning applied to document recognition" (1998). Trained on the [MNIST](http://yann.lecun.com/exdb/mnist/) dataset.
- Dark Arts Defence was inspired by Nitrome's *Magic Touch: Wizard for Hire*.
- Parts of the code, tools and documentation were developed with assistance from AI tools (Claude and ChatGPT).

*Fan project for a university course, not affiliated with or endorsed by J. K. Rowling, Warner Bros. or Wizarding World. Harry Potter names and settings belong to their owners.*
