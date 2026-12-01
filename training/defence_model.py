"""Dark Arts Defence: bit-exact model of rtl/defence_ctrl.v (game rules) and rtl/def_anim.v
(cutscene request/completion sequencer on the display side).

A Magic-Touch style mode for one player: monsters fall towards the castle, each carrying a rune
badge with the digit of the spell it is weak to and an HP bar. Drawing that digit casts the spell
at every monster that is weak to it. After 10 kills a Dark Wizard (boss) arrives: no more monsters
fall, he summons snakes that shield him, he charges curses that the player blocks with Protego,
and Expelliarmus wears down his large HP bar. After his defeat the monsters return, faster.

Everything is integer arithmetic in the widths of the RTL; one call of tick() per 60 Hz tick.
Spells (drawn digit):
  1 Stupefy           troll, three-headed dog     4/5/6  not a defence spell (fizzle)
  2 Incendio          acromantula                 0      Protego: 3 s shield, blocks a breach
  3 Vipera Evanesca   the boss's snakes                  or the boss's curse (and reflects it)
  7 Expelliarmus      the dark wizard (only when no snake shields him)
  8 Bombarda          basilisk
  9 Expecto Patronum  dementors (all of them at once, outright)
One-time items (v11.1, item()): 0 Freeze (Glacius) - for 300 ticks nothing falls, breaks through or
spawns, the boss neither sways nor charges his curse (the motion clock mt stops); 1 Destroy all
(Bombarda Maxima) - every monster and snake on screen dies at once, the boss is immune. A request
waits until the game is ready; both are refilled by a restart.
v12 three levels (Defence(stage)): 1 Easy (difficulty 1, clear after 8 kills), 2 Hard (difficulty 4: faster,
more monsters, more often; 12 kills), 3 Boss Battle (difficulty 2, the dark wizard after 10 kills, beating him
wins). A cleared level dissolves the monsters left (P_DONE) and ends with over + won.
"""

# ---------------------------------------------------------------- monster types
T_TROLL, T_DOG, T_SPIDER, T_BASILISK, T_DEMENTOR, T_SNAKE, T_BOSS = range(7)
MON_NAMES = ["Troll", "Three-headed Dog", "Acromantula", "Basilisk", "Dementor", "Snake", "Dark Wizard"]
W = [47, 58, 44, 36, 36, 26, 46]           # sprite size in art pixels (drawn 2x)
H = [34, 32, 29, 34, 33, 12, 64]
BASE = [0, 1598, 3454, 4730, 5954, 7142, 7454]   # def_sprite.mem layout (defence_art.py)
WEAK = [1, 1, 2, 8, 9, 3, 7]               # spell digit that hurts it
MAXHP = [2, 3, 2, 3, 1, 1, 12]
SPEED = [5, 5, 7, 4, 6, 8, 0]              # fall speed, 1/16 px per tick (+ level bonus)
STRIKE = [1, 1, 1, 2, 1, 1, 0]             # lives lost when it reaches the castle
POINTS = [10, 15, 10, 20, 8, 5, 100]       # score / 10
SPELL_NAMES = {0: "Protego", 1: "Stupefy", 2: "Incendio", 3: "Vipera Evanesca", 7: "Expelliarmus",
               8: "Bombarda", 9: "Expecto Patronum"}

# ---------------------------------------------------------------- layout (shared with the renderer)
GROUND = 412                     # a monster whose bottom reaches this line breaks through
LANES = [24, 120, 216, 312, 408]
SPAWN_TYPE = [0, 1, 2, 3, 4, 0, 2, 4]      # rnd[2:0] -> monster type
SPAWN_LANE = [0, 1, 2, 3, 4, 1, 2, 3]      # rnd[6:4] -> lane
WAND = (300, 330)                # where the defender's spells start
DEF_CENTRE = (320, 346)          # Protego bubble / curse target
BOSS_SLOT = 7
BOSS_Y = 64                      # hover height after the entrance
BOSS_X0 = 144                    # boss x = BOSS_X0 + tri(boss_t + 128), 144..399
SNAKE_OFS4 = [-80, -20, 60, 120]
SNAKE_OFS3 = [-60, 40, 140]
LIVES = 5
KILLS_FOR_BOSS = 10
BOSS_HP = 12
PHASE2_HP = 6
PROTEGO_T = 180
HURT_T = 24
CURSE_IDLE, CURSE_CHARGE, CURSE_FLY = 300, 120, 32
PROJ_T, IMPACT_LEN, FIZZLE_LEN = 16, 26, 24

# phases
P_START, P_NORMAL, P_CLEAR, P_INTRO, P_FIGHT, P_WIN, P_DONE = range(7)
# v12 levels: difficulty (as the old endless level number) and kills goal
STAGE_DIFF = {1: 1, 2: 4, 3: 2}
STAGE_GOAL = {1: 8, 2: 12, 3: 10}
# slot states
S_ALIVE, S_FLASH, S_DYING = range(3)
# dissolve colours (slot fx): spell digits, plus
FX_STRUCK, FX_SMOKE = 10, 11
# spell animation kinds
K_NONE, K_PROJ, K_FIZZLE = range(3)
# cutscenes (def_anim)
CUT_NONE, CUT_START, CUT_BOSS, CUT_WIN = range(4)
CUT_LEN = [0, 120, 180, 150]
# messages
(DM_START, DM_HIT, DM_KILL, DM_MISS, DM_UNKNOWN, DM_PROTEGO, DM_BLOCK, DM_BREACH, DM_DARK, DM_BOSS, DM_SNAKES,
 DM_SHIELDED, DM_CURSE, DM_CURSED, DM_REFLECT, DM_BOSSHIT, DM_PHASE2, DM_WIN, DM_OVER, DM_LEVEL,
 DM_FREEZE, DM_BOOM, DM_CLEARED) = range(23)
# one-time items (v11.1)
ITEM_FREEZE, ITEM_BOOM = 0, 1
FREEZE_T, BOOM_T = 300, 24
FX_BOOM = 8                      # dissolve colour of Destroy all (as Bombarda)


def tri256(v):
    """Triangle wave 0..255..0 over 512."""
    v &= 511
    return v if v < 256 else 511 - v


def tri16(v):
    v &= 31
    return v if v < 16 else 31 - v


def lfsr_step(r):
    """16-bit Galois LFSR, taps 0xB400."""
    return (r >> 1) ^ (0xB400 if r & 1 else 0)


class Slot:
    __slots__ = ("act", "typ", "xb", "yf", "hp", "st", "t", "fx", "flip")

    def __init__(self):
        self.act = self.typ = self.xb = self.yf = self.hp = self.st = self.t = self.fx = self.flip = 0


class AnimSeq:
    """rtl/def_anim.v: accepts a cutscene request, counts its ticks and returns done."""

    def __init__(self):
        self.cut, self.t, self.done = CUT_NONE, 0, 0

    def tick(self, req, req_id):
        """One 60 Hz tick; returns done (one tick pulse)."""
        self.done = 0
        if self.cut == CUT_NONE:
            if req and req_id != CUT_NONE:
                self.cut, self.t = req_id, 0
        elif self.t == CUT_LEN[self.cut] - 1:
            self.cut, self.t, self.done = CUT_NONE, 0, 1
        else:
            self.t += 1
        return self.done


class Defence:
    def __init__(self, stage=1):
        self.stage = stage if stage in (1, 2, 3) else 1
        self.slots = [Slot() for _ in range(8)]
        self.hearts, self.score, self.kills, self.level = LIVES, 0, 0, STAGE_DIFF[self.stage]
        self.goal = STAGE_GOAL[self.stage]
        self.phase, self.over, self.won = P_START, 0, 0
        self.tick_n, self.lfsr, self.spawn_t = 0, 0xACE1, 0
        self.boss_t, self.boss_y, self.phase2, self.shf_t = 0, 0, 0, 0
        self.curse_st, self.curse_t = 0, 0
        self.cpx = self.cpy = 0             # curse orb in flight, 1/32 px
        self.cdx = self.cdy = 0
        self.prot_t, self.hurt_t = 0, 0
        self.kind, self.sp, self.sp_t = K_NONE, 0, 0
        self.ppx = self.ppy = 0             # projectile, 1/16 px
        self.pdx = self.pdy = 0
        self.msg, self.msg_sp, self.msg_mon, self.msg_v = DM_START, 0, 0, 0
        self.cut_req, self.cut_id = 1, CUT_START
        self.anim = AnimSeq()
        # one-time items (v11.1); mt = motion clock (tick_n that stops while frozen)
        self.frz_t, self.boom_t, self.frozen, self.mt = 0, 0, 0, 0
        self.frz_left, self.boom_left, self.frz_pend, self.boom_pend = 1, 1, 0, 0

    # ------------------------------------------------------------ helpers
    def sx(self, i):
        s = self.slots[i]
        if s.typ == T_BOSS:
            return BOSS_X0 + tri256(self.boss_t + 128)
        if s.typ in (T_SPIDER, T_DEMENTOR) and s.st != S_DYING:
            return s.xb + tri16((self.mt >> 2) + i * 5) - 8
        return s.xb

    def sy(self, i):
        s = self.slots[i]
        if s.typ == T_BOSS:
            return self.boss_y + (1 if (self.mt >> 5) & 1 else 0)
        return s.yf >> 4

    def shielded(self):
        return any(s.act and s.typ == T_SNAKE and s.st != S_DYING for s in self.slots)

    def ready(self):
        return (not self.over and self.phase in (P_NORMAL, P_CLEAR, P_FIGHT) and
                not (self.kind == K_PROJ and self.sp_t < PROJ_T))

    def boss_wand(self):
        return self.sx(BOSS_SLOT) + 88, self.sy(BOSS_SLOT) + 36

    def add_score(self, pts10):
        self.score = min(self.score + pts10 * 10, 99999)

    def set_msg(self, kind, sp=0, mon=0, v=0):
        self.msg, self.msg_sp, self.msg_mon, self.msg_v = kind, sp, mon, v

    def lose(self, n):
        self.hearts = max(self.hearts - n, 0)
        self.hurt_t = HURT_T
        if self.hearts == 0:
            self.over = 1
            self.set_msg(DM_OVER)

    def free_slot(self, lo=0, hi=7):
        for i in range(lo, hi):
            if not self.slots[i].act:
                return i
        return None

    def spawn(self, i, typ, x, y, flip):
        s = self.slots[i]
        s.act, s.typ, s.xb, s.yf, s.hp, s.st, s.t, s.fx, s.flip = 1, typ, x, (y * 16) & 0x3FFF, MAXHP[typ], \
            S_ALIVE, 0, 0, flip
        if s.yf >= 0x2000:
            s.yf -= 0x4000

    def spawn_snakes(self, ofs):
        bx, by = self.sx(BOSS_SLOT), self.sy(BOSS_SLOT)
        for k, o in enumerate(ofs):
            i = self.free_slot()
            if i is None:
                return
            x = min(max(bx + o, 16), 476)
            self.spawn(i, T_SNAKE, x, by + 40 + 16 * k, 1 if o < 0 else 0)

    def target(self, sp):
        """Primary target of a spell: the matching monster closest to the castle (lowest slot on ties)."""
        best, bottom = None, -1
        for i, s in enumerate(self.slots):
            if s.act and s.st != S_DYING and WEAK[s.typ] == sp:
                b = self.sy(i) + 2 * H[s.typ]
                if b > bottom:
                    best, bottom = i, b
        return best

    # ------------------------------------------------------------ input
    def cast(self, d):
        """A recognised digit (rec_done). Ignored unless ready."""
        if not self.ready():
            return
        if d == 0:
            self.prot_t = PROTEGO_T
            self.set_msg(DM_PROTEGO)
            return
        if d in (4, 5, 6) or d > 9:
            self.kind, self.sp, self.sp_t = K_FIZZLE, d, 0
            self.set_msg(DM_UNKNOWN, d)
            return
        i = self.target(d)
        if i is None:
            self.kind, self.sp, self.sp_t = K_FIZZLE, d, 0
            self.set_msg(DM_MISS, d)
            return
        s = self.slots[i]
        tx, ty = self.sx(i) + W[s.typ], self.sy(i) + H[s.typ]
        self.kind, self.sp, self.sp_t = K_PROJ, d, 0
        self.ppx, self.ppy = WAND[0] * 16, WAND[1] * 16
        self.pdx, self.pdy = tx - WAND[0], ty - WAND[1]

    def item(self, k):
        """A one-time item request (switch pulse): queued until the game is ready."""
        if k == ITEM_FREEZE and self.frz_left:
            self.frz_pend = 1
        if k == ITEM_BOOM and self.boom_left:
            self.boom_pend = 1
        self.apply_items()

    def apply_items(self):
        """Pending items act as soon as the game is ready (RTL: F_IDLE, after casts; Freeze first)."""
        if self.frz_pend and self.ready():
            self.frz_pend, self.frz_left, self.frz_t = 0, 0, FREEZE_T
            self.set_msg(DM_FREEZE)
        if self.boom_pend and self.ready():
            self.boom_pend, self.boom_left, self.boom_t = 0, 0, BOOM_T
            n = 0
            for s in self.slots[:BOSS_SLOT]:                 # the boss (slot 7) is immune
                if s.act and s.st != S_DYING:
                    s.hp, s.st, s.t, s.fx = 0, S_DYING, 0, FX_BOOM
                    self.add_score(POINTS[s.typ])
                    if s.typ < T_SNAKE and self.phase == P_NORMAL and self.kills < self.goal:
                        self.kills += 1
                    n += 1
            self.set_msg(DM_BOOM, 8, 0, n)

    # ------------------------------------------------------------ one 60 Hz tick
    def tick(self, restart=False):
        done = self.anim.tick(self.cut_req, self.cut_id)
        if restart and self.over:
            self.__init__(self.stage)
            return
        if self.over:
            return
        self.tick_n = (self.tick_n + 1) & 0xFFFF
        self.lfsr = lfsr_step(self.lfsr)
        if self.prot_t:
            self.prot_t -= 1
        if self.hurt_t:
            self.hurt_t -= 1
        if self.shf_t:
            self.shf_t -= 1
        self.frozen = int(self.frz_t != 0)              # frozen in this tick
        if self.frz_t:
            self.frz_t -= 1
        else:
            self.mt = (self.mt + 1) & 0xFFFF
        if self.boom_t:
            self.boom_t -= 1
        if done:
            self.cut_req = 0
        self.step_spell()
        if not self.over:
            self.step_slots()
        if not self.over:
            self.step_phase(done)
        if not self.over:
            self.step_spawn()
        self.apply_items()

    def step_spell(self):
        if self.kind == K_PROJ:
            if self.sp_t < PROJ_T:
                self.ppx += self.pdx
                self.ppy += self.pdy
            self.sp_t += 1
            if self.sp_t == PROJ_T:
                self.impact()
            if self.sp_t == PROJ_T + IMPACT_LEN:
                self.kind, self.sp_t = K_NONE, 0
        elif self.kind == K_FIZZLE:
            self.sp_t += 1
            if self.sp_t == FIZZLE_LEN:
                self.kind, self.sp_t = K_NONE, 0

    def impact(self):
        sp = self.sp
        shielded = self.shielded()
        for i, s in enumerate(self.slots):
            if not (s.act and s.st != S_DYING and WEAK[s.typ] == sp):
                continue
            if s.typ == T_BOSS:
                if shielded:
                    self.shf_t = 12
                    self.set_msg(DM_SHIELDED)
                    continue
                self.hurt_boss()
                continue
            s.hp = 0 if sp == 9 else s.hp - 1
            if s.hp == 0:
                self.kill(i, sp)
            else:
                s.st, s.t = S_FLASH, 0
                s.yf -= 192
                self.set_msg(DM_HIT, sp, s.typ, s.hp)

    def kill(self, i, fx):
        s = self.slots[i]
        s.st, s.t, s.fx = S_DYING, 0, fx
        self.add_score(POINTS[s.typ])
        if s.typ < T_SNAKE and self.phase == P_NORMAL and self.kills < self.goal:
            self.kills += 1
        self.set_msg(DM_KILL, fx, s.typ, POINTS[s.typ])

    def hurt_boss(self):
        b = self.slots[BOSS_SLOT]
        b.hp -= 1
        if b.hp == 0:
            b.st, b.t, b.fx = S_DYING, 0, 7
            self.add_score(POINTS[T_BOSS])
            self.set_msg(DM_WIN)
            self.phase, self.cut_req, self.cut_id = P_WIN, 1, CUT_WIN
            self.curse_st, self.curse_t = 0, 0
            for s in self.slots[:BOSS_SLOT]:
                if s.act and s.st != S_DYING:
                    s.st, s.t, s.fx = S_DYING, 0, FX_SMOKE
        else:
            b.st, b.t = S_FLASH, 0
            self.set_msg(DM_BOSSHIT, 7, T_BOSS, b.hp)

    def step_slots(self):
        bonus = min(self.level - 1, 4)
        for i, s in enumerate(self.slots):
            if not s.act:
                continue
            if s.st == S_DYING:
                if s.typ != T_BOSS or (self.tick_n & 3) == 0:
                    if s.t == 31:
                        s.act = 0
                    else:
                        s.t += 1
                continue
            if s.st == S_FLASH:
                if s.t == 15:
                    s.st, s.t = S_ALIVE, 0
                else:
                    s.t += 1
            if s.typ == T_BOSS or self.frozen:             # frozen: no fall, no breach
                continue
            s.yf += SPEED[s.typ] + bonus
            if self.sy(i) + 2 * H[s.typ] >= GROUND:
                if self.prot_t:
                    s.st, s.t, s.fx = S_DYING, 0, 0
                    self.set_msg(DM_BLOCK, 0, s.typ)
                else:
                    s.st, s.t, s.fx = S_DYING, 0, FX_STRUCK
                    self.set_msg(DM_BREACH, 0, s.typ, STRIKE[s.typ])
                    self.lose(STRIKE[s.typ])
                    if self.over:
                        return

    def step_phase(self, done):
        if self.phase == P_START:
            if done:
                self.phase, self.spawn_t = P_NORMAL, 0
        elif self.phase == P_NORMAL:
            if self.kills >= self.goal:
                if self.stage == 3:                       # the dark wizard comes
                    self.phase = P_CLEAR
                    self.set_msg(DM_DARK)
                else:                                     # level cleared
                    self.phase = P_DONE
                    self.set_msg(DM_CLEARED, 0, 0, self.goal)
                for s in self.slots:
                    if s.act and s.st != S_DYING:
                        s.st, s.t, s.fx = S_DYING, 0, FX_SMOKE
        elif self.phase == P_DONE:
            if not any(s.act for s in self.slots):
                self.over, self.won = 1, 1
        elif self.phase == P_CLEAR:
            if not any(s.act for s in self.slots):
                b = self.slots[BOSS_SLOT]
                b.act, b.typ, b.xb, b.yf, b.hp, b.st, b.t, b.fx, b.flip = 1, T_BOSS, 0, 0, BOSS_HP, S_ALIVE, 0, 0, 0
                self.boss_t, self.boss_y, self.phase2 = 0, -128, 0
                self.phase, self.cut_req, self.cut_id = P_INTRO, 1, CUT_BOSS
                self.set_msg(DM_BOSS)
        elif self.phase == P_INTRO:
            if self.boss_y < BOSS_Y:
                self.boss_y += 1
            if done:
                self.phase, self.curse_st, self.curse_t = P_FIGHT, 0, 0
                self.spawn_snakes(SNAKE_OFS4)
                self.set_msg(DM_SNAKES)
        elif self.phase == P_FIGHT:
            if not self.frozen:
                self.boss_t = (self.boss_t + 1) & 511
            b = self.slots[BOSS_SLOT]
            if b.hp <= PHASE2_HP and not self.phase2:
                self.phase2 = 1
                self.spawn_snakes(SNAKE_OFS3)
                self.set_msg(DM_PHASE2)
            if not self.frozen:                           # frozen: the curse charge pauses
                self.step_curse()
        elif self.phase == P_WIN:
            if done:                                      # v12: beating the dark wizard wins level 3
                self.slots[BOSS_SLOT].act = 0
                self.over, self.won = 1, 1

    def step_curse(self):
        if self.curse_st == 0:
            if self.curse_t == CURSE_IDLE - 1:
                self.curse_st, self.curse_t = 1, 0
                self.set_msg(DM_CURSE)
            else:
                self.curse_t += 1
        elif self.curse_st == 1:
            if self.curse_t == CURSE_CHARGE - 1:
                wx, wy = self.boss_wand()
                self.curse_st, self.curse_t = 2, 0
                self.cpx, self.cpy = wx * 32, wy * 32
                self.cdx, self.cdy = DEF_CENTRE[0] - wx, DEF_CENTRE[1] - wy
            else:
                self.curse_t += 1
        else:
            self.cpx += self.cdx
            self.cpy += self.cdy
            if self.curse_t == CURSE_FLY - 1:
                self.curse_st, self.curse_t = 0, 0
                if self.prot_t:
                    self.set_msg(DM_REFLECT)
                    if not self.shielded():
                        self.hurt_boss()
                else:
                    self.set_msg(DM_CURSED)
                    self.lose(1)
            else:
                self.curse_t += 1

    def step_spawn(self):
        if self.phase != P_NORMAL or self.frozen:
            return
        if self.spawn_t:
            self.spawn_t -= 1
            return
        alive = sum(1 for s in self.slots[:BOSS_SLOT] if s.act)
        if alive >= min(2 + self.level, 6):
            return
        r = self.lfsr
        typ = SPAWN_TYPE[r & 7]
        lane = SPAWN_LANE[(r >> 4) & 7]
        for _ in range(2):
            busy = any(s.act and s.xb == LANES[lane] and (s.yf >> 4) < 60 for s in self.slots[:BOSS_SLOT])
            if not busy:
                break
            lane = 0 if lane == 4 else lane + 1
        else:
            return
        i = self.free_slot()
        self.spawn(i, typ, LANES[lane], -2 * H[typ], (r >> 7) & 1)
        self.spawn_t = max(240 - 24 * (self.level - 1), 120)

    # ------------------------------------------------------------ display state (vga inputs)
    def state(self):
        """The display state vga_display samples once per frame (see vga_reference.DEF_FIELDS)."""
        slots = []
        for i, s in enumerate(self.slots):
            slots.append(dict(act=s.act, typ=s.typ, x=self.sx(i) & 1023 if s.act else 0,
                              y=self.sy(i) & 1023 if s.act else 0, hp=s.hp, st=s.st, t=s.t, fx=s.fx, flip=s.flip))
        cst = self.curse_st
        if cst == 1:
            cx, cy = self.boss_wand()
        elif cst == 2:
            cx, cy = self.cpx >> 5, self.cpy >> 5
        else:
            cx = cy = 0
        b = self.slots[BOSS_SLOT]
        return dict(d_slots=slots, d_hearts=self.hearts, d_score=self.score, d_kills=self.kills,
                    d_level=self.stage, d_won=self.won, d_goal=self.goal, d_boss=int(self.phase in (P_INTRO, P_FIGHT, P_WIN)),
                    d_boss_hp=b.hp if self.phase in (P_INTRO, P_FIGHT, P_WIN) else 0,
                    d_dark=int(self.phase in (P_CLEAR, P_INTRO, P_FIGHT, P_WIN)),
                    d_shielded=int(self.shielded() and b.act and b.st != S_DYING), d_shf=self.shf_t,
                    d_prot=self.prot_t, d_hurt=self.hurt_t, d_kind=self.kind, d_sp=self.sp, d_sp_t=self.sp_t,
                    d_px=(self.ppx >> 4) & 1023, d_py=(self.ppy >> 4) & 1023,
                    d_curse=cst, d_curse_t=self.curse_t, d_cx=cx & 1023, d_cy=cy & 1023,
                    d_msg=self.msg, d_msg_sp=self.msg_sp, d_msg_mon=self.msg_mon, d_msg_v=self.msg_v,
                    d_over=self.over, d_ready=int(self.ready()), d_cut=self.anim.cut, d_cut_t=self.anim.t,
                    d_frz=int(self.frz_t != 0 and not (self.frz_t < 60 and (self.frz_t >> 3) & 1)),
                    d_boom=self.boom_t)
