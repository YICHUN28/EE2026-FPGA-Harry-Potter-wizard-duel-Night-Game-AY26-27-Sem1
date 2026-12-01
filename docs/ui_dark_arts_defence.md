# Dark Arts Defence — display subsystem specification (Member 4, Chang Yichun)

Scope: VGA page, HUD, animations, graphic assets, the animation request/completion
handshake and the display verification for the Dark Arts Defence mode. Game rules live in
`rtl/defence_ctrl.v`; the display only reads them (no damage or score is computed in the
display, as the proposal requires).

## 1. Page layout (640x480, text grid 40x30 of 16x16 cells)

| Region | Pixels | Content |
|---|---|---|
| Top band | y 0–30, line at y 31 | row 0: title, `Score 00000`, `Lv n`; row 1: `Lives ♥♥♥♥♥`, `Kills nn/10` or `Dark Wizard` + boss HP bar |
| Boss HP bar | x 400–591, y 20–27 | 12 segments of 16 px (14 lit), green / empty |
| Playfield | y 32–415 | castle over the lake, monsters, defender, effects |
| Defender | x 278–361, y 280–411 | P1 art at 3/4 size (reused ROM), breathing |
| Rune preview | x 540–627, y 324–411 | the drawing (28x28 cells of 3 px), cursor, frame gold = ready, grey = locked |
| Rune badge | centre (x+W, y−18), r 11 | ring in the spell colour (blinks red near the castle), digit in white |
| HP pips | y−6 … y−3 under the badge | 6x4 px per HP, green / empty |
| Banner strip | y 168–215 | x4 letters: DEFEND THE CASTLE / DARK WIZARD! / VICTORY! / GAME OVER |
| Bottom panel | y 416–479 | row 26 message, row 27 hint, rows 28–29 spell legend |

Legend: a spell is lit (gold digit, white name) when a monster weak to it is on screen;
Protego is lit while a curse charges. Hint line: ready / casting / cutscene / curse warning
/ game over. All panels are 3/4 see-through so the art shows behind them.

## 2. Graphic assets and memory

| Asset | Storage | Size |
|---|---|---|
| 7 monster sprites (troll 47x34, dog 58x32, acromantula 44x29, basilisk 36x34, dementor 36x33, snake 26x12, dark wizard 46x64), drawn 2x | `def_sprite.mem`, 4-bit pens, tightly packed | 10,398 entries = 41.6 kbit = 3 RAMB18 |
| Monster palettes | `def_spritepal.mem`, 16 x 12 bit per type | 128 entries, LUT ROM |
| Defender | existing P1 sprite ROM, scaled 3/4 | 0 (reuse) |
| Background | existing castle scene, scene 0 | 0 (reuse) |
| Hearts | font glyph 127 | 8 bytes |
| All screen strings (113) | `text_rom.mem`, tightly packed, read one character ahead | 1,576 chars = 1 RAMB18 (replaces ~1,300 LUTs of string multiplexers) |
| Banner letters, badge digits | existing font through the text path | 0 |
| Shields, orb, wave, badges, pips, bars, dissolve, vignette | procedural | 0 |

Memory techniques: tight packing instead of a power-of-two stride (saves 4,834 entries);
one ROM read through both BRAM ports gives two sprite layers at no extra memory; mirroring
(`flip`) instead of left/right art; palette effects (flash, dissolve colour, stunned heads,
dark tint) instead of extra frames; procedural effects; art reuse from the duel/menu.

Whole design (Yosys estimate): ~13,500 LUTs (65%), ~6,900 FFs, 23 of 50 BRAM tiles, 21 of 90 DSPs.

## 3. Pixel pipeline (12 stages at the 25 MHz pixel clock-enable, 100 MHz registers)

| Stage | Dark Arts Defence work |
|---|---|
| Q1 | regions (band, bar, panel, banner, preview), banner glyph position, vignette edge |
| Q2 | 8 slots in parallel: sprite box hit, badge box hit, flipped column, row; orb distance parts; wave alpha |
| Q3 | front layer = first slot hit, back layer = second; badge slot; badge digit into the text path |
| Q4 | ROM addresses `base + row*width + col`, Bayer dissolve threshold, stunned-head test, badge radius, HP pips |
| Q5 | monster ROM reads (port A front, port B back), UI colour, curse orb shape |
| Q6 | monster palettes, visibility (transparent / dissolved) |
| Q7 | dark tint, lightning flash, monster effects, layer choice |
| Q8 | defender alpha blend, monsters on top |
| Q9 | boss snake shield (green) / Protego bubble |
| Q10 | spell bolt or impact, curse orb |
| Q11 | Patronum wave |
| Q12 | panels, damage vignette, text |

The game state is sampled once per frame at line 500; everything that depends only on the
state (boxes, banner, shake, effect position) is derived once per frame, not per pixel.

## 4. Animations

Per-frame state comes from the controller's tick counters, so every animation has an exact
duration in 60 Hz ticks:

| Animation | Duration | Visual |
|---|---|---|
| Spell bolt | 16 ticks | shape per spell, turned to fly upwards |
| Impact | 26 ticks | ring + particles in the spell colour; Bombarda shakes the screen |
| Patronum | 18 ticks | silver wave from the castle to the sky, sparkles |
| Fizzle | 24 ticks | grey puff at the wand |
| Hit | 16 ticks | blinking white flash, knock-back 12 px |
| Kill / breach / flee | 32 ticks (boss 128) | ordered-dither dissolve in the spell / red / smoke colour |
| Protego | 180 ticks | bubble, white rim when cast, blinks in the last second |
| Curse | 120 + 32 ticks | orb grows at the wand, then flies to the defender |
| Damage | 24 ticks | red vignette blink, screen shake |

### Request / completion handshake (def_anim)

```
defence_ctrl:  cut_req=1, cut_id ──►  def_anim: starts on the next tick, counts cut_t
                                               (start 120, boss 180, victory 150 ticks)
               waits, input locked  ◄── done (one tick, in the last tick)
               cut_req=0, continues
```
`vga_display` draws the banner, lightning, darkening and victory burst from `cut`/`cut_t`.
The lengths belong to the display subsystem; the controller only knows "requested" and
"done". tb_defence_ctrl checks: done only with a tick, req held until done, no cutscene
without a request.

## 5. Verification records

| Test | What it proves |
|---|---|
| `tb_vga` | 640x480@60 timing and blanking; 47 screens pixel-exact against `vga_reference.py` (16 new: menu option 3 and 15 defence screens covering every effect); the 29 duel/practice screens are bit-identical to v8 |
| `tb_defence_ctrl` | display state after each of 30,000 ticks equals `defence_model.py`; snapshot only changes after a complete tick (refresh consistency); handshake rules |
| `tb_full_system` | whole board: 3-option menu, defence start cutscene, input lock, drawn rune cast, auto clear, LEDs, 7-segment |

Reference images: `python vga_reference.py --mem ../mem --out ../test_vectors/vga --png screens`.

## 6. User interface v2 (start menu, UI kit, OLED)

### Start menu — three mode cards

| Element | Geometry | Behaviour |
|---|---|---|
| Title band | y 0–75, divider at y 74–75 | twinkling stars (8, phase-shifted), gold divider with centre diamond |
| Cards | x 16 / 224 / 432, 192x224, y 112 (selected 96) | chamfered corners (`cx+cy>=6`), frame + inner ornament line, header tint rows 0–103 |
| Icon | 32x32 at 2x, card (64,32) | 2-bit pens from `menu_icons.mem`, 3 colours per mode; bobs 2 px on the selected card, dimmed on the others |
| Badge | octagonal ring r 11 at card (24,24) | mode colour when selected, digit 1–3 through the text path |
| Selection | | card lifted 16 px, breathing glow (`idle_t` triangle wave), `> START <` blinks |
| Footer | rows 28–29 | key caps (bevelled) behind the control names |

Selection: mouse height (thirds), btnU forward, **btnD back** (short press); click / BTNC starts.

### UI kit (one set of rules for every screen)

| Rule | Implementation (vga_display `um`/`uc` layer) |
|---|---|
| Divider | 2 px gold line x 64–575 at `DIVIDER_Y` (menu 75, duel 17, practice 48, defence 31 and 416), diamond `|dx|+|dy|<=6` at x 320; drawn last in the UI layer |
| Gold corners | frame pixels within 10 px of a corner → gold (`czone`) |
| Bevel | bar top row blended 1/4 white, bottom row 1/4 black, ticks 1/2 black (`bevel` function) |
| Blend modes | um 1 = 3/4 panel, 2 = opaque, 3 = 1/4 tint (new) — Q12 |

### OLED layout v2 (96x64, `oled_ui.v`)

| Region | Pixels | Content |
|---|---|---|
| Canvas frame | x 3–60, y 3–60 | colour = state (green ready, yellow busy, red locked/no mouse, grey menu, cyan test), gold corners |
| Canvas | x 4–59, y 4–59 | 28x28 cells of 2x2 px, cyan cursor cross |
| Mode chip | x 63–95, y 0–8 | P1/P2 TURN, PRACTICE, DEFENCE, TEST, OVER, MENU on the mode colour |
| Status | y 11–15 | dot + READY / BUSY / WAIT / EMPTY / PRED / OVER / NO USB |
| Result | frame x 67–88, y 19–46 | big digit (3x5 font at 4x), gold frame when valid, `-` otherwise |
| Spell | y 50–54 | duel or defence spell name, `C GO` |
| Mini HUD | y 57–61 | duel: two HP bars (`hp*39>>8` px); defence: 5 hearts; practice: NORM/RAW |

Pipeline: stage 1 index→(x,y) (divide by 96 as `3*py + px/32`), stage 2 geometry, text character
and one resolved background colour, stage 3 bitmap and font reads, stage 4 priority
(big digit > text > cursor > ink > canvas > background). Model: `training/oled_reference.py`;
`sim/tb_oled_ui.sv` checks 11 states × 6,144 pixels.

### OLED power / sleep

btnD held 1.5 s toggles sleep (`button_hold`); a short press is the menu "back" key; starting a game
always wakes the OLED, so the canvas cannot be blank while playing.

## 7. User interface v3 — "Hogwarts parchment" (proportional anti-aliased text)

### Text engine

| Block | What it does | Size |
|---|---|---|
| Character map `tram` | 30 rows x 64 slots of {anchor valid, anchor x[9:0], colour[3:0], char[6:0]} | 2,048 x 22 bit |
| Painter (unchanged FSM) | writes the strings of the screen; the first character of a string may carry a pixel anchor (centred / right-aligned text, `o_pxv/o_px`) | — |
| Layout builder (new FSM) | while text row r is displayed, sets row r+1: clear the bank, read slots 0..63, `pen = max(pen, anchor)`, write `width(char)` entries | ≤ 1,800 clocks per row (row = 51,200) |
| Line buffer `lbuf` | 2 banks (row parity) x 1024 entries {colour, char, glyph column} | 2,048 x 15 bit |
| Font `font16` | 128 glyphs, 16x16, 2-bit coverage (Crimson Pro Bold), port A glyph, port B shadow | 32,768 x 2 bit |
| Widths `fw` | advance width per glyph (digits share one width) | 128 x 4 bit LUT |
| Palettes | `txtpal` light text on dark panels, `inkpal` the same indices in ink on parchment | 2 x 16 x 12 bit |

Pipeline: Q1 line-buffer read → Q2 entry of x and x-1 → Q3 glyph and shadow addresses (or a
centred big glyph: banner letters x2, the practice result digit x6, the rune digit on a badge)
→ Q4 two font reads → Q5 coverage, shadow alpha, parchment flag → Q6 palette → … → Q13
`blend(blend(picture, black, shadow), text colour, coverage)`. The pipeline grew from 12 to 13
stages; sync and blanking are delayed to match (`LATENCY`).

### Start menu

| Element | Implementation |
|---|---|
| Title "Harry Potter / DUEL NIGHT" | 320x80 2-bit ROM (Gloock), at (160,8), gold gradient by row, 2 px shadow via the second port |
| Cards 192x224 | parchment: tone = hash(x,y) of 3 paper tones; edge distance m → burnt rim (m<2), scorched (m<5, 3/4), light scorch (m<10, 1/4); gold rule at m = 7 and under the name |
| Icon | 64x64 2-bit coverage ROM per card, ink-crimson, blended into the paper |
| Seal | octagonal distance < 14 from (24,23): crimson, darker rim; number in gold |
| Selection | card lifted 16 px, breathing glow 3..10 px, ribbon "CLICK TO BEGIN" (swallow-tail ends), others dimmed 1/4 |
| Footer | ink band, key caps sized to their text (widths from `ui_v3_tables.py`) |

### Panels (duel, practice, defence)

`ring3()` gives each box {inside, corner, ring 0..2}: ring 0 state colour (active player's house
colour, gold when idle), ring 1 deep ink, ring 2 gold, corner caps (cx+cy ≤ 4) light gold;
message lines on a parchment strip (`strip()`, corners cut) whose text uses the ink palette.

### Memory added by UI v3

font16 49 kbit, title 51 kbit, icons 24 kbit (was 6), line buffer 30 kbit, character map 45 kbit
(was 22): about +6 RAMB36 tiles — well inside the 50 of the XC7A35T.
