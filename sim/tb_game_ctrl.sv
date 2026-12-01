`timescale 1ns/1ps
// Test of rtl/game_ctrl.v (Duel Night rules) with a fast animation tick.
// Recognised digits and empty canvases are fed in directly. After every submission the
// testbench waits until the controller is ready again (or the game is over) and compares
// every output with a model of the rules (same as Game in training/vga_reference.py):
// HP, MP, cooldowns, availability, shields, round, current player, message, winner.
// It also checks: input is locked during animations, the effect lands only at the impact
// tick, the HP bars drain to the real value, one canvas clear per resolved submission,
// and the start menu round trip: with active low (menu) the duel is held in its start
// state and ignores drawings while idle_t keeps running; active high starts a new duel.
// v11.1: elements and marks, the ten traits (Static, Burn, Chill, Pierce, Cleanse, Curse, Pure,
// Recoil, Focus, Ward) and Burn knock-outs at the turn start are in the model.
// v12: the four similarity grades (PERFECT 150 %, EXCELLENT 100 %, GOOD 50 % of every amount, FAIL: no
// spell, the turn passes; empty canvas = FAIL), the damage cap, two healing + two mana potions per player
// on eight switches (drunk only in the owner's own turn while it waits; "already full" / "not your turn"
// hints use nothing; a request during an animation is ignored; each switch works once per duel), and the
// pause input (settings open: the animation stops and resumes where it was).
module tb_game_ctrl;
    reg clk=0;always #5 clk=~clk;
    localparam TICK=3;
    reg rst=1,active=1,rec_done=0,rec_blank=0;reg [3:0] rec_digit=0;reg [6:0] rec_sim=100;
    reg [7:0] item_req=0;reg pause=0;
    wire [1:0] msg_e,msg_grade;wire [3:0] pot0,pot1;wire [7:0] items_left;wire msg_t;wire [6:0] msg_sim;
    wire [2:0] mark0,mark1;wire [5:0] stat0,stat1;
    wire ready,clear_canvas,player,over,shield0,shield1,anim_caster,anim_absorb,msg_a,protocol_error;
    wire [1:0] winner,anim_kind;wire [6:0] hp0,hp1,anim_t,msg_v,msg_w;
    wire [3:0] mp0,mp1,anim_spell,msg_kind,msg_spell;wire [29:0] cd0,cd1;wire [9:0] avail0,avail1;
    wire [39:0] cost;wire [4:0] round;wire [7:0] idle_t;
    game_ctrl #(.TICK_CYCLES(TICK)) dut(.clk(clk),.rst(rst),.active(active),.rec_done(rec_done),.rec_digit(rec_digit),.rec_blank(rec_blank),
        .ready(ready),.clear_canvas(clear_canvas),.player(player),.over(over),.winner(winner),.hp0(hp0),.hp1(hp1),
        .mp0(mp0),.mp1(mp1),.cd0(cd0),.cd1(cd1),.avail0(avail0),.avail1(avail1),.cost(cost),.shield0(shield0),
        .shield1(shield1),.round(round),.anim_kind(anim_kind),.anim_spell(anim_spell),.anim_caster(anim_caster),
        .anim_t(anim_t),.anim_absorb(anim_absorb),.idle_t(idle_t),.msg_kind(msg_kind),.msg_a(msg_a),
        .msg_spell(msg_spell),.msg_v(msg_v),.msg_w(msg_w),
        .rec_sim(rec_sim),.pause(pause),.item_req(item_req),.msg_e(msg_e),.msg_grade(msg_grade),
        .msg_sim(msg_sim),.msg_t(msg_t),.mark0(mark0),.mark1(mark1),.stat0(stat0),.stat1(stat1),.pot0(pot0),.pot1(pot1),
        .items_left(items_left),
        .protocol_error(protocol_error));

    localparam M_BEGIN=0,M_CAST=1,M_HIT=2,M_HIT_SH=3,M_HEAL=4,M_MANA=5,M_SHIELD=6,M_NO_MP=7,M_COOL=8,M_FAIL=9,
               M_KO=10,M_TIME=11,M_DRAW=12,M_BURN=13,M_POT_HP=14,M_POT_MP=15;
    localparam E_NONE=0,E_FIRE=1,E_FROST=2,E_STORM=3,E_DARK=4,E_LIGHT=5;
    function automatic int ELEM(input int s);
        case(s)2,8:return E_FIRE;3:return E_FROST;1,4:return E_STORM;6:return E_DARK;7:return E_LIGHT;default:return E_NONE;endcase
    endfunction
    function automatic int SUP(input int a,input int m);
        return (a==E_FIRE&&m==E_FROST)||(a==E_FROST&&m==E_STORM)||(a==E_STORM&&m==E_FIRE)||(a==E_LIGHT&&m==E_DARK)||(a==E_DARK&&m==E_LIGHT);
    endfunction
    function automatic int RES(input int a,input int m);
        return (a==E_FROST&&m==E_FIRE)||(a==E_STORM&&m==E_FROST)||(a==E_FIRE&&m==E_STORM);
    endfunction
    function automatic int COST(input int s);
        case(s)0:return 2;1:return 1;2:return 3;3:return 3;4:return 5;5:return 4;6:return 2;7:return 4;8:return 7;default:return 0;endcase
    endfunction
    function automatic int CDT(input int s);
        case(s)0:return 1;1:return 0;2:return 1;3:return 1;4:return 2;5:return 2;6:return 1;7:return 1;8:return 3;default:return 2;endcase
    endfunction
    function automatic int DMG(input int s);
        case(s)1:return 8;2:return 18;3:return 15;4:return 26;6:return 12;7:return 20;8:return 40;default:return 0;endcase
    endfunction
    function automatic int GRADE(input int sim);     // 3 PERFECT, 2 EXCELLENT, 1 GOOD, 0 FAIL
        return (sim>=95)?3:(sim>=80)?2:(sim>=60)?1:0;
    endfunction
    function automatic int SCALE(input int a,input int g);   // x 150 / 100 / 50 / 0 %
        return (a*((g==3)?6:(g==2)?4:(g==1)?2:0))>>2;
    endfunction
    function automatic int IMPACT(input int s);
        case(s)0:return 28;4:return 24;5:return 40;7:return 28;8:return 48;default:return 44;endcase
    endfunction

    // ---------------- model (same rules as Game in training/vga_reference.py) ----------------
    int m_hp[0:1],m_sh[0:1],m_mp[0:1],m_cd[0:1][0:9],m_cast[0:1],m_round,m_player,m_over,m_winner;
    int m_mk,m_ma,m_ms,m_mv,m_mw,m_me,m_mgrade,m_msim,m_mt;
    int m_mark[0:1],m_bt[0:1],m_bd[0:1],m_chill[0:1],m_recoil[0:1],m_static[0:1],m_curse[0:1],m_shamt[0:1];
    int m_used[0:7],m_pend[0:7],m_waiting;
    int anim_flips=0;   // potion flips during animations (random duels only: the directed numbers stay fixed)
    int n_burn=0,n_burn_ko=0,n_super=0,n_res=0,n_static_reject=0,n_cleanse=0;
    int n_pierce=0,n_pure=0,n_chill=0,n_recoil=0,n_curse_hit=0,n_cap=0;
    int n_grade[0:3]='{0,0,0,0},n_pot_hp=0,n_pot_mp=0,n_full=0,n_notturn=0,n_reused=0,n_anim_ignored=0,n_pause=0;
    task automatic set_msg(input int k,input int a,input int s=0,input int v=0,input int w=0,
                           input int e=0,input int g=-1,input int t=0,input int sim=-1);
        m_mk=k;m_ma=a;m_ms=s;m_mv=v;m_mw=w;m_me=e;m_mt=t;if(g>=0)m_mgrade=g;if(sim>=0)m_msim=sim;
    endtask
    task automatic m_turn(input int p);
        int o,s,regen,tk,ko;
        m_player=p;regen=m_recoil[p]?0:m_chill[p]?1:3;
        m_mp[p]=(m_mp[p]+regen>10)?10:m_mp[p]+regen;o=1-p;
        for(s=0;s<10;s++)if(m_cd[o][s]!=0 && m_cast[o]!=s)m_cd[o][s]--;
        m_cast[0]=-1;m_cast[1]=-1;m_sh[p]=0;m_chill[p]=0;m_recoil[p]=0;
        ko=0;
        if(m_bt[p])begin
            tk=(m_hp[p]>m_bd[p])?m_bd[p]:m_hp[p];m_hp[p]-=tk;m_bt[p]--;set_msg(M_BURN,p,2,tk);n_burn++;
            if(m_hp[p]==0)begin m_over=1;m_winner=2-p;set_msg(M_KO,1-p);n_burn_ko++;m_waiting=0;ko=1;end
        end
        if(!ko)m_waiting=1;   // potions saved for p are drunk before ready rises (m_drink in wait_ready)
    endtask
    task automatic m_reset();
        int p,s;
        for(p=0;p<2;p++)begin
            m_hp[p]=100;m_sh[p]=0;m_mp[p]=4;m_cast[p]=-1;for(s=0;s<10;s++)m_cd[p][s]=0;
            m_mark[p]=0;m_bt[p]=0;m_bd[p]=0;m_chill[p]=0;m_recoil[p]=0;m_static[p]=0;m_curse[p]=0;m_shamt[p]=0;
        end
        for(p=0;p<8;p++)begin m_used[p]=0;m_pend[p]=0;end
        m_round=1;m_over=0;m_winner=0;m_msim=0;m_mgrade=0;set_msg(M_BEGIN,0);m_turn(0);
    endtask
    task automatic m_switch();
        m_static[m_player]=0;m_curse[m_player]=0;
        if(m_player==1 && m_round==20)begin
            m_over=1;m_waiting=0;
            if(m_hp[0]==m_hp[1])begin m_winner=3;set_msg(M_DRAW,0);end
            else begin m_winner=(m_hp[0]>m_hp[1])?1:2;set_msg(M_TIME,(m_hp[1]>m_hp[0])?1:0);end
        end else begin
            if(m_player==1)m_round++;
            m_turn(1-m_player);
        end
    endtask
    // v12.1 potions: the flip uses potion k at once (LED off); it is drunk when its owner waits for a rune,
    // lowest switch first; at full HP / MP it gives nothing (msg_w 1). A flip after the end does nothing.
    task automatic m_drink();
        int p,k,j,g;
        p=m_player;
        for(j=0;j<4;j++)begin
            k=4*p+j;
            if(m_pend[k] && m_waiting && !m_over)begin
                m_pend[k]=0;
                if(j>=2)begin g=(10-m_mp[p]<5)?10-m_mp[p]:5;m_mp[p]+=g;n_pot_mp++;end
                else begin g=(100-m_hp[p]<30)?100-m_hp[p]:30;m_hp[p]+=g;n_pot_hp++;end
                if(g==0)n_full++;
                set_msg((j>=2)?M_POT_MP:M_POT_HP,p,0,g,(g==0)?1:0);
            end
        end
    endtask
    // flip of potion switch k; ready = the controller waits (hint for the other player's potion)
    task automatic m_potion(input int k,input int ready);
        int owner,mana;
        owner=k>>2;mana=(k>>1)&1;
        if(m_used[k] || m_over)begin n_reused++;return;end
        m_used[k]=1;m_pend[k]=1;
        if(ready && owner!=m_player)begin set_msg(mana?M_POT_MP:M_POT_HP,owner,0,0,2);n_notturn++;end
        if(ready)m_drink();
    endtask
    // returns 1 if the cast was accepted
    task automatic m_digit(input int d,input int sim,output int accepted);
        int p,v,dmg,taken,gain,g,ea,sup,res,absorb,block,trait,cl;
        p=m_player;v=1-p;accepted=0;g=GRADE(sim);m_waiting=0;n_grade[g]++;
        if(g==0)begin set_msg(M_FAIL,p,d,sim,0,0,0,0,sim);m_switch();return;end
        if(m_cd[p][d]!=0 || m_cast[p]!=-1)begin set_msg(M_COOL,p,d,0,0,0,g,0,sim);m_waiting=1;end
        else if(m_mp[p]<COST(d)+m_static[p])begin
            if(m_mp[p]>=COST(d))n_static_reject++;
            set_msg(M_NO_MP,p,d,0,0,0,g,0,sim);m_waiting=1;
        end else begin
            accepted=1;
            m_mp[p]-=COST(d)+m_static[p];m_cd[p][d]=CDT(d);m_cast[p]=d;m_msim=sim;m_mgrade=g;
            dmg=DMG(d);
            if(dmg>0)begin
                ea=ELEM(d);sup=SUP(ea,m_mark[v]);res=RES(ea,m_mark[v]);
                dmg=SCALE(dmg,g);
                if(sup)begin dmg=dmg+(dmg>>1);n_super++;end else if(res)begin dmg=dmg>>1;n_res++;end
                if(m_curse[p])begin dmg=dmg>>1;n_curse_hit++;end
                if(dmg>50)begin dmg=50;n_cap++;end
                absorb=m_sh[v] && d!=7;
                block=!absorb?0:(d==4)?(m_shamt[v]>>1):m_shamt[v];
                if(d==4 && absorb)n_pierce++;if(d==7 && m_sh[v])n_pure++;
                taken=(dmg>block)?dmg-block:0;
                trait=(d==4)?absorb:(d==7)?m_sh[v]:1;
                set_msg(absorb?M_HIT_SH:M_HIT,p,d,taken,dmg-taken,sup?1:res?2:0,g,trait);
                if(absorb)m_sh[v]=0;
                m_hp[v]=(m_hp[v]>taken)?m_hp[v]-taken:0;
                m_mark[p]=ea;
                case(d)1:m_static[v]=1;2:begin m_bt[v]=2;m_bd[v]=SCALE(5,g);end 3:begin m_chill[v]=1;n_chill++;end
                       6:m_curse[v]=1;8:begin m_recoil[p]=1;n_recoil++;end default:;endcase
            end else if(d==5)begin
                cl=(m_bt[p]!=0 || m_curse[p]!=0);if(cl)n_cleanse++;
                gain=SCALE(25,g);gain=(100-m_hp[p]<gain)?100-m_hp[p]:gain;m_hp[p]+=gain;m_bt[p]=0;m_curse[p]=0;
                set_msg(M_HEAL,p,d,gain,0,0,g,cl);
            end else if(d==9)begin
                gain=SCALE(4,g);gain=(10-m_mp[p]<gain)?10-m_mp[p]:gain;m_mp[p]+=gain;m_mark[p]=E_NONE;
                set_msg(M_MANA,p,d,gain,0,0,g);
            end else begin
                m_sh[p]=1;m_shamt[p]=SCALE(20,g);set_msg(M_SHIELD,p,d,0,0,0,g);
            end
            if(dmg>0 && m_hp[v]==0)begin m_over=1;m_winner=p+1;set_msg(M_KO,p);end
            else m_switch();
        end
    endtask
    task automatic m_blank();
        set_msg(M_FAIL,m_player,0,0,1,0,0,0,0);m_waiting=0;n_grade[0]++;m_switch();
    endtask

    task automatic check(input string where);
        int p,s,a;
        if(hp0!==m_hp[0] || hp1!==m_hp[1])$fatal(1,"[%s] HP dut=%0d/%0d model=%0d/%0d",where,hp0,hp1,m_hp[0],m_hp[1]);
        if(dut.hp_real0!==m_hp[0] || dut.hp_real1!==m_hp[1])$fatal(1,"[%s] real HP",where);
        if(mp0!==m_mp[0] || mp1!==m_mp[1])$fatal(1,"[%s] MP dut=%0d/%0d model=%0d/%0d",where,mp0,mp1,m_mp[0],m_mp[1]);
        if(shield0!==m_sh[0][0] || shield1!==m_sh[1][0])$fatal(1,"[%s] shields dut=%b%b model=%0d%0d",where,shield0,shield1,m_sh[0],m_sh[1]);
        if(round!==m_round || over!==m_over[0] || winner!==m_winner[1:0])
            $fatal(1,"[%s] round/over/winner dut=%0d/%0d/%0d model=%0d/%0d/%0d",where,round,over,winner,m_round,m_over,m_winner);
        if(!m_over && player!==m_player[0])$fatal(1,"[%s] player dut=%0d model=%0d",where,player,m_player);
        for(s=0;s<10;s++)begin
            if(cd0[s*3+:3]!==m_cd[0][s] || cd1[s*3+:3]!==m_cd[1][s])$fatal(1,"[%s] cooldown spell %0d",where,s);
            a=(m_cd[0][s]==0 && m_mp[0]>=COST(s)+m_static[0]);if(avail0[s]!==a[0])$fatal(1,"[%s] avail0[%0d]",where,s);
            a=(m_cd[1][s]==0 && m_mp[1]>=COST(s)+m_static[1]);if(avail1[s]!==a[0])$fatal(1,"[%s] avail1[%0d]",where,s);
        end
        if(msg_kind!==m_mk || msg_a!==m_ma[0] || msg_spell!==m_ms || msg_v!==m_mv || msg_w!==m_mw)
            $fatal(1,"[%s] message dut=%0d/%0d/%0d/%0d/%0d model=%0d/%0d/%0d/%0d/%0d",where,
                   msg_kind,msg_a,msg_spell,msg_v,msg_w,m_mk,m_ma,m_ms,m_mv,m_mw);
        if(msg_e!==m_me[1:0] || msg_grade!==m_mgrade[1:0] || msg_sim!==m_msim[6:0] || msg_t!==m_mt[0])
            $fatal(1,"[%s] message extras dut e%0d grade%0d sim%0d t%0d model e%0d grade%0d sim%0d t%0d",where,
                   msg_e,msg_grade,msg_sim,msg_t,m_me,m_mgrade,m_msim,m_mt);
        if(mark0!==m_mark[0] || mark1!==m_mark[1])$fatal(1,"[%s] marks dut=%0d/%0d model=%0d/%0d",where,mark0,mark1,m_mark[0],m_mark[1]);
        for(p=0;p<2;p++)begin
            a=(m_curse[p]<<5)|(m_static[p]<<4)|(m_recoil[p]<<3)|(m_chill[p]<<2)|m_bt[p];
            if((p?stat1:stat0)!==a[5:0])$fatal(1,"[%s] statuses of P%0d dut=%b model=%b",where,p+1,p?stat1:stat0,a[5:0]);
            a=((2-m_used[4*p]-m_used[4*p+1])<<2)|(2-m_used[4*p+2]-m_used[4*p+3]);
            if((p?pot1:pot0)!==a[3:0])$fatal(1,"[%s] potions of P%0d dut=%b model=%b",where,p+1,p?pot1:pot0,a[3:0]);
        end
        for(p=0;p<8;p++)if(items_left[p]!==!m_used[p])$fatal(1,"[%s] item_used[%0d]",where,p);
        if(ready!==!m_over)$fatal(1,"[%s] ready",where);
        if(anim_kind!==0)$fatal(1,"[%s] animation still running",where);
        if(protocol_error)$fatal(1,"[%s] mp_cooldown protocol error",where);
    endtask

    int clears=0;
    always @(posedge clk)if(clear_canvas)clears++;
    int n_cast=0,n_fizzle=0,n_pass=0,n_ko=0,n_time=0,n_draw=0,n_absorb=0,n_heal=0,n_mana=0,n_locked=0;

    // Wait for the controller to settle; while it is busy, extra submissions must be ignored.
    task automatic wait_ready(input string where);
        int cycles,k_anim;reg [6:0] t_hold;
        cycles=0;
        while(!ready && !over)begin
            @(negedge clk);cycles++;
            if(cycles%50==25 && !ready)begin   // poke it while it animates
                rec_done=1;rec_digit=$urandom%10;@(negedge clk);rec_done=0;n_locked++;
            end
            if(anim_flips && cycles%97==40 && !ready && !m_over && dut.state!=4'd2)begin   // a potion flip during an animation: used, drunk later
                k_anim=$urandom%8;item_req[k_anim]=1;@(negedge clk);item_req=0;n_anim_ignored++;m_potion(k_anim,0);
            end
            if(cycles%311==150 && !ready && anim_kind!=0)begin   // settings opened: the animation stands still
                pause=1;@(negedge clk);t_hold=anim_t;repeat(40)@(negedge clk);   // (a tick already on its way may land first)
                if(anim_t!==t_hold)$fatal(1,"[%s] pause: the animation must stand still",where);
                pause=0;n_pause++;
            end
            if(cycles>200000)$fatal(1,"[%s] controller never became ready",where);
        end
        m_drink();   // the RTL drinks every saved potion of the waiting player (lowest switch first) before ready
        // no extra wait: everything must already be up to date when ready rises
    endtask

    task automatic submit(input int blank,input int d,input string where,input int sim=100);
        int acc,c0,hp_before0,hp_before1,saw_lock,t_seen,imp_ok;
        c0=clears;hp_before0=hp0;hp_before1=hp1;
        @(negedge clk);
        if(blank)rec_blank=1;else begin rec_done=1;rec_digit=d;rec_sim=sim;end
        @(negedge clk);rec_done=0;rec_blank=0;
        if(blank)begin m_blank();acc=0;n_pass++;end
        else begin
            m_digit(d,sim,acc);
            if(acc)n_cast++;else if(GRADE(sim)==0)n_pass++;else n_fizzle++;
            repeat(4)@(negedge clk);
            if(!ready)begin
                // the HP must not change before the impact tick
                imp_ok=1;
                while(anim_kind==1 && anim_t<IMPACT(d))begin
                    @(negedge clk);
                    if(dut.hp_real0!==hp_before0 || dut.hp_real1!==hp_before1)imp_ok=0;
                end
                if(!imp_ok)$fatal(1,"[%s] effect applied before the impact tick",where);
            end
        end
        wait_ready(where);
        if(m_mk==M_KO)n_ko++;if(m_mk==M_TIME)n_time++;if(m_mk==M_DRAW)n_draw++;
        if(m_mk==M_HIT_SH)n_absorb++;if(m_mk==M_HEAL)n_heal++;if(m_mk==M_MANA)n_mana++;
        check(where);                                   // the state is complete as soon as ready rises
        repeat(2)@(negedge clk);
        if(clears-c0!=1)$fatal(1,"[%s] canvas cleared %0d times",where,clears-c0);
    endtask

    // potion switch k flipped up (one-clock rising edge) while the controller is ready
    task automatic potion(input int k,input string where);
        @(negedge clk);
        item_req[k]=1;@(negedge clk);item_req=0;
        m_potion(k,1);
        repeat(3)@(negedge clk);
        wait_ready(where);
        if(!over)check(where);
    endtask
    int unsigned rng=32'h13579bdf;
    function automatic int unsigned rnd(input int unsigned n);
        rng^=rng<<13;rng^=rng>>17;rng^=rng<<5;return rng%n;
    endfunction
    int n_menu=0;
    function automatic int avail_now(input int sp);
        return player?avail1[sp]:avail0[sp];
    endfunction
    task automatic restart(input bit via_menu=0);
        int t0;
        if(via_menu)begin                                    // back to the start menu, then Wizard Duel again
            @(negedge clk);active=0;repeat(3)@(negedge clk);t0=idle_t;
            @(negedge clk);rec_done=1;rec_digit=2;@(negedge clk);rec_done=0;
            @(negedge clk);rec_blank=1;@(negedge clk);rec_blank=0;
            repeat(60)@(negedge clk);
            if(ready!==0 || clear_canvas!==0 || over!==0 || winner!==0 || round!==1 || player!==0 || hp0!==100 || hp1!==100 ||
               mp0!==4 || mp1!==4 || cd0!==0 || cd1!==0 || shield0!==0 || shield1!==0 || anim_kind!==0 || msg_kind!==M_BEGIN ||
               mark0!==0 || mark1!==0 || stat0!==0 || stat1!==0 || pot0!==4'b1010 || pot1!==4'b1010 || items_left!==8'hFF)
                $fatal(1,"menu: the duel must be held in its start state and ignore drawings");
            if(idle_t===t0[7:0])$fatal(1,"menu: idle_t must keep running");
            active=1;n_menu++;
        end else begin
            @(negedge clk);rst=1;repeat(3)@(negedge clk);rst=0;
        end
        m_reset();repeat(4)@(negedge clk);
        check("restart");
    endtask

    int i,games;
    initial begin
        repeat(4)@(negedge clk);rst=0;m_reset();repeat(4)@(negedge clk);
        check("start");
        if(player!==0 || mp0!==7 || mp1!==4 || hp0!==100)$fatal(1,"start: P1, MP 7/4, HP 100");
        $display("PASS start: P1 begins with 7 MP, both at 100 HP");
        // directed (numbers from the Game model of training/vga_reference.py)
        submit(0,2,"P1 Fireball EXCELLENT 90%",90);        // 18 -> P2 82, Burn 5: -5 at P2's turn start
        if(hp1!==77 || msg_kind!==M_BURN || msg_v!==5 || stat1!==6'b000001 || mark0!==3'd1 || mp1!==7 || msg_grade!==2)
            $fatal(1,"fireball + burn");
        submit(0,0,"P2 Shield GOOD 70%",70);                // GOOD: blocks 10
        if(msg_kind!==M_SHIELD || msg_grade!==1 || msg_sim!==70 || !shield1)$fatal(1,"good shield");
        submit(0,1,"P1 Spark PERFECT into the shield",100);  // 12 - 10 = 2, Static; burn tick 2 at P2's start
        if(hp1!==70 || msg_kind!==M_BURN || stat1!==6'b010000 || mark0!==3'd3 || shield1)$fatal(1,"spark + static + burn 2");
        potion(4,"P2 healing potion 1 (SW0)");               // +30
        if(hp1!==100 || msg_kind!==M_POT_HP || msg_v!==30 || pot1!==4'b0110 || pot0!==4'b1010 || items_left!==8'hEF)
            $fatal(1,"healing potion");
        potion(4,"SW0 again: already used, nothing");
        if(pot1!==4'b0110 || msg_v!==30)$fatal(1,"a used potion must not work again");
        potion(5,"P2 healing potion 2 at full HP");
        if(msg_kind!==M_POT_HP || msg_w!==1 || msg_v!==0 || hp1!==100 || pot1!==4'b0010 || items_left[5]!==0)
            $fatal(1,"full HP: used up, LED off, +0");
        submit(0,3,"P2 Frost EXCELLENT: super effective on Storm",85);   // 15 x1.5 = 22; Static cost 3+1; Chill
        if(hp0!==78 || msg_kind!==M_HIT || msg_e!==2'd1 || !msg_t || mp1!==4 || mp0!==7 || mark1!==3'd2 || msg_sim!==85)
            $fatal(1,"frost super effective, static cost, chill regen");
        potion(2,"P1 mana potion 1 (SW13) in P1's turn");
        if(mp0!==10 || msg_kind!==M_POT_MP || msg_v!==3 || pot0!==4'b1001)$fatal(1,"mana potion");
        potion(6,"P2 mana potion in P1's turn");
        if(msg_kind!==M_POT_MP || msg_w!==2 || msg_a!==1 || pot1!==4'b0001 || items_left[6]!==0 || mp1!==4)
            $fatal(1,"not your turn: used (LED off), drunk in P2's turn");
        submit(0,4,"P1 Thunder PERFECT: resisted by Frost",100);   // 39 / 2 = 19
        if(hp1!==81 || mp0!==5)$fatal(1,"thunder resisted (39 / 2 = 19)");
        if(msg_kind!==M_POT_MP || msg_a!==1 || msg_v!==3 || msg_w!==0 || mp1!==10 || pot1!==4'b0001)
            $fatal(1,"P2's saved mana potion: drunk at P2's turn start, 7 + 3 = 10 MP");
        submit(0,6,"P2 Hex at 50%: FAIL, the turn passes",50);
        if(msg_kind!==M_FAIL || msg_grade!==0 || msg_v!==50 || player!==0 || mp1!==10 || cd1!==0)$fatal(1,"FAIL: no spell, no MP");
        submit(1,0,"P1 empty canvas: FAIL");
        if(msg_kind!==M_FAIL || msg_w!==1 || player!==1)$fatal(1,"empty canvas = FAIL");
        submit(0,8,"P2 Meteor PERFECT (60, capped at 50)",96);
        if(hp0!==48 || msg_v!==30 || msg_w!==0 || stat1!==6'b001000)$fatal(1,"meteor PERFECT resisted 30");
        submit(0,5,"P1 Heal PERFECT +37",100);
        if(hp0!==85 || msg_kind!==M_HEAL || msg_v!==37)$fatal(1,"heal perfect");
        submit(0,5,"P2 Heal: not enough MP",100);
        if(msg_kind!==M_NO_MP || player!==1)$fatal(1,"no-MP fizzle keeps the turn");
        $display("PASS directed: grades (PERFECT / EXCELLENT / GOOD / FAIL), empty canvas = FAIL, potions (drunk, full, not your turn, used once), traits, elements");
        // random duels until game over, many games
        anim_flips=1;
        games=0;
        while(games<40)begin
            for(i=0;i<400 && !over;i++)begin
                if(rnd(10)==0)potion(rnd(8),"random potion");
                if(rnd(12)==0)submit(1,0,"random empty canvas");
                else if((player?hp0:hp1)<=10 && avail_now(2) && rnd(2)==0)submit(0,2,"fireball for a burn KO",60+rnd(41));
                else submit(0,rnd(10),"random digit",(rnd(5)==0)?rnd(60):(rnd(3)==0)?95+rnd(6):60+rnd(41));
            end
            if(!over)$fatal(1,"duel did not end");
            // game over: input ignored
            @(negedge clk);rec_done=1;rec_digit=1;@(negedge clk);rec_done=0;repeat(50)@(negedge clk);
            check("after game over");
            games++;
            restart(games%2==1);
        end
        // duels that reach the end of round 20: a draw, and a win on HP
        anim_flips=0;
        for(i=0;i<40 && !over;i++)submit(1,0,"time-out duel: pass");
        if(!over || msg_kind!==M_DRAW || round!==20 || winner!==3)$fatal(1,"round limit: draw");
        restart(1);
        for(i=0;i<40 && !over;i++)if(i==0)submit(0,1,"time-out duel: one spark");else submit(1,0,"time-out duel: pass");
        if(!over || msg_kind!==M_TIME || winner!==1 || msg_a!==0)$fatal(1,"round limit: P1 wins on HP");
        $display("PASS random: %0d duels, %0d casts, %0d fizzles, %0d passes, %0d KOs, %0d time-outs, %0d draws, %0d shield hits, %0d heals, %0d mana, %0d locked pokes ignored",
                 games+2,n_cast,n_fizzle,n_pass,n_ko,n_time,n_draw,n_absorb,n_heal,n_mana,n_locked);
        $display("PASS start menu round trips: %0d (duel held, drawings ignored, idle_t running)",n_menu);
        $display("PASS traits: %0d burns, %0d burn KOs, %0d super effective, %0d resisted, %0d static rejects, %0d cleanses, %0d pierce, %0d pure, %0d chill, %0d recoil, %0d cursed hits, %0d capped hits",
                 n_burn,n_burn_ko,n_super,n_res,n_static_reject,n_cleanse,n_pierce,n_pure,n_chill,n_recoil,n_curse_hit,n_cap);
        $display("PASS v12 grades: %0d PERFECT, %0d EXCELLENT, %0d GOOD, %0d FAIL; potions %0d HP / %0d MP drunk, %0d full, %0d not your turn, %0d used again, %0d flipped during animations; %0d pauses",
                 n_grade[3],n_grade[2],n_grade[1],n_grade[0],n_pot_hp,n_pot_mp,n_full,n_notturn,n_reused,n_anim_ignored,n_pause);
        if(n_burn_ko==0 || n_super==0 || n_res==0 || n_static_reject==0 || n_cleanse==0 || n_pierce==0 || n_pure==0 ||
           n_chill==0 || n_recoil==0 || n_curse_hit==0 || n_cap==0 || n_pot_hp==0 || n_pot_mp==0 || n_full==0 || n_notturn==0 ||
           n_reused==0 || n_anim_ignored==0 || n_pause==0 || n_grade[0]==0 || n_grade[1]==0 || n_grade[2]==0 || n_grade[3]==0)
            $fatal(1,"coverage (traits / v12)");
        if(n_menu<20 || n_ko==0 || n_absorb==0 || n_heal==0 || n_mana==0 || n_fizzle==0 || n_draw==0 || n_time==0 || n_locked==0)
            $fatal(1,"coverage");
        $display("PASS tb_game_ctrl");
        $finish;
    end
endmodule
