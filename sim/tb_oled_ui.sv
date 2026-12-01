`timescale 1ns/1ps
// Frame-exact test of the OLED renderer (oled_ui.v, layout v2) against training/oled_reference.py.
// 21 states (menu, duel turns / wait / over with HP bars, practice busy / empty / result,
// defence with hearts, no spell, game over, no mouse; v12: level select, settings PAUSED, spell grades,
// the PvP drawing time bar (before / during / last 2/3 s / time up), practice similarity): all 6144
// pixels of every state must match.
// Regenerate the vectors: cd training; python oled_reference.py --out ../test_vectors/oled
module tb_oled_ui;
    localparam N=21,BITS=846,LAT=3;   // index set before clock edge 1, colour valid after edge 4
    reg clk=0;always #5 clk=~clk;
    reg [BITS-1:0] states[0:N-1];
    reg [15:0] frames[0:N*6144-1];
    reg [BITS-1:0] s;
    reg [12:0] pixel_index=0;
    wire [15:0] color;
    oled_ui dut(.clk(clk),.ce(1'b1),.pixel_index(pixel_index),.bitmap(s[828:45]),
        .cursor_x(s[5:0]),.cursor_y(s[11:6]),.mouse_ready(s[12]),.busy(s[13]),.result_valid(s[14]),.empty(s[15]),
        .prediction(s[19:16]),.game_player(s[20]),
        .game_ready(s[21]),.game_over(s[22]),.screen(s[25:23]),.menu_sel(s[27:26]),.hp_p1(s[34:28]),
        .hp_p2(s[41:35]),.lives(s[44:42]),.sim(s[835:829]),.settings(s[836]),.draw_on(s[837]),.draw_t(s[844:838]),
        .time_up(s[845]),.color(color));
    reg brst=1,braw=0;wire bshort,blong;integer n_short=0,n_long=0;
    button_hold #(.STABLE_CYCLES(4),.HOLD_CYCLES(64)) hold(clk,brst,braw,bshort,blong);
    always @(posedge clk)begin if(bshort)n_short<=n_short+1;if(blong)n_long<=n_long+1;end
    task press(input integer cycles);
        begin braw=1;repeat(cycles)@(posedge clk);braw=0;repeat(20)@(posedge clk);end
    endtask
    string root,dir;
    integer k,i,errors=0,bad;
    initial begin
        if(!$value$plusargs("ROOT=%s",root))root="..";
        if(!$value$plusargs("OLEDDIR=%s",dir))dir={root,"/test_vectors/oled"};
        $readmemh({dir,"/states.mem"},states);
        $readmemh({dir,"/frames.mem"},frames);
        for(k=0;k<N;k=k+1)begin
            s=states[k];bad=0;
            for(i=0;i<6144+LAT;i=i+1)begin
                pixel_index=(i<6144)?i:0;
                @(posedge clk);#1;
                if(i>=LAT && color!==frames[k*6144+i-LAT])begin
                    if(bad<5)$display("state %0d pixel (%0d,%0d): got %h expected %h",k,(i-LAT)%96,(i-LAT)/96,
                        color,frames[k*6144+i-LAT]);
                    bad=bad+1;
                end
            end
            $display("OLED state %0d: %0s (%0d mismatches)",k,bad?"FAIL":"ok",bad);
            errors=errors+bad;
        end
        if(errors)$fatal(1,"tb_oled_ui FAILED: %0d pixel mismatches",errors);
        // btnD (button_hold): a short press steps the menu, only a long hold toggles OLED sleep
        brst=0;
        press(10);   if(n_short!==1 || n_long!==0)$fatal(1,"button_hold: short press");
        press(40);   if(n_short!==2 || n_long!==0)$fatal(1,"button_hold: press below the hold time");
        press(120);  if(n_short!==2 || n_long!==1)$fatal(1,"button_hold: long hold");
        $display("button_hold ok: short presses step the menu, holding sleeps the OLED");
        $display("tb_oled_ui PASSED: %0d OLED frames pixel-exact",N);
        $finish;
    end
endmodule
