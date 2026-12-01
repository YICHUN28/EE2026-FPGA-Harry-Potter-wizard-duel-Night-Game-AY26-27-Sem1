`timescale 1ns/1ps
// Same arithmetic as the Python model: binary -> Conv Q8 -> ReLU/sat16 -> Pool -> FC Q16 -> RNE/sat32.
module cnn_core #(
    parameter MEM_DIR = ""
)(
    input wire clk, input wire rst,
    input wire pixel_we, input wire [9:0] pixel_addr, input wire pixel_bit,
    input wire start, output reg busy, output reg done,
    output reg [3:0] prediction,
    input wire [3:0] logit_addr, output wire signed [31:0] logit_data,
    output reg conv_valid, output reg [10:0] conv_addr,
    output reg signed [23:0] conv_acc_out, output reg signed [15:0] relu_out,
    output reg pool_valid, output reg [8:0] pool_addr, output reg signed [15:0] pool_out,
    output reg fc_valid, output reg [3:0] fc_addr,
    output reg signed [47:0] fc_acc_out, output reg signed [31:0] fc_logit_out
);
    reg image_mem [0:783];
    reg signed [15:0] conv_w [0:26], conv_b [0:2];
    (* rom_style = "block" *) reg signed [15:0] fc_w [0:5069];
    reg signed [15:0] fc_b [0:9];
    (* ram_style = "block" *) reg signed [15:0] relu_mem [0:2027];
    (* ram_style = "block" *) reg signed [15:0] pool_mem [0:506];
    reg signed [31:0] logits [0:9];
    initial begin
        $readmemh({MEM_DIR,"conv_weights.mem"},conv_w,0,26);
        $readmemh({MEM_DIR,"conv_biases.mem"},conv_b,0,2);
        $readmemh({MEM_DIR,"fc_weights.mem"},fc_w,0,5069);
        $readmemh({MEM_DIR,"fc_biases.mem"},fc_b,0,9);
    end
    assign logit_data = logit_addr < 10 ? logits[logit_addr] : 32'sd0;

    localparam IDLE=0,C_INIT=1,C_ADDR=2,C_WAIT=3,C_MAC=4,C_STORE=5,
               P_INIT=6,P_ADDR=7,P_WAIT=8,P_MAX=9,P_STORE=10,
               F_INIT=11,F_ADDR=12,F_WAIT=13,F_MUL=14,F_ACC=15,F_STORE=16,
               ARG_INIT=17,ARG_STEP=18,FINISH=19;
    reg [4:0] state;
    reg [1:0] ch,ky,kx;
    reg [4:0] cx,cy;
    reg [3:0] tap,ox,oy,cls,arg_index;
    reg [1:0] pool_tap;
    reg [10:0] conv_index, relu_rd_addr;
    reg [8:0] pool_index,feature,pool_rd_addr;
    reg [9:0] image_rd_addr;
    reg [4:0] conv_w_addr;
    reg [12:0] fc_w_addr;
    reg image_rd;
    reg signed [15:0] conv_w_rd,relu_rd,pool_rd,fc_w_rd,pool_max;
    reg signed [23:0] conv_acc;
    reg signed [31:0] product,best_logit;
    reg signed [47:0] fc_acc;
    wire signed [23:0] conv_term = image_rd ? {{8{conv_w_rd[15]}},conv_w_rd} : 24'sd0;
    wire signed [31:0] multiply_full = $signed(pool_rd) * $signed(fc_w_rd);
    wire signed [47:0] fc_bias_extended = {{32{fc_b[cls][15]}},fc_b[cls]};
    wire signed [15:0] relu_value = conv_acc <= 0 ? 16'sd0 :
                                        conv_acc > 24'sd32767 ? 16'sd32767 : conv_acc[15:0];

    // arithmetic shift of the 48-bit value = floor; the low 8 bits are the remainder; ties to even.
    function signed [31:0] round_fc;
        input signed [47:0] value;
        reg signed [47:0] quotient,rounded;
        begin
            quotient = value >>> 8;
            rounded = quotient;
            if ((value[7:0] > 8'd128) || ((value[7:0] == 8'd128) && quotient[0]))
                rounded = quotient + 48'sd1;
            if (rounded > 48'sd2147483647) round_fc = 32'sh7fffffff;
            else if (rounded < -48'sd2147483648) round_fc = 32'sh80000000;
            else round_fc = rounded[31:0];
        end
    endfunction

    // synchronous memory read: one WAIT cycle between address and use
    always @(posedge clk) begin
        if (pixel_we && !busy && pixel_addr < 784) image_mem[pixel_addr] <= pixel_bit;
        image_rd <= image_mem[image_rd_addr];
        conv_w_rd <= conv_w[conv_w_addr];
        relu_rd <= relu_mem[relu_rd_addr];
        pool_rd <= pool_mem[pool_rd_addr];
        fc_w_rd <= fc_w[fc_w_addr];
        if (!rst && state == C_STORE) relu_mem[conv_index] <= relu_value;
        if (!rst && state == P_STORE) pool_mem[pool_index] <= pool_max;
        if (!rst && state == F_STORE) logits[cls] <= round_fc(fc_acc);
    end

    always @(posedge clk) begin
        if (rst) begin
            state<=IDLE; busy<=0; done<=0; prediction<=0;
            conv_valid<=0; pool_valid<=0; fc_valid<=0;
            conv_addr<=0; conv_acc_out<=0; relu_out<=0;
            pool_addr<=0; pool_out<=0; fc_addr<=0; fc_acc_out<=0; fc_logit_out<=0;
            ch<=0; ky<=0; kx<=0; cx<=0; cy<=0; tap<=0; ox<=0; oy<=0; cls<=0;
            pool_tap<=0; conv_index<=0; pool_index<=0; feature<=0;
            image_rd_addr<=0; conv_w_addr<=0; relu_rd_addr<=0; pool_rd_addr<=0; fc_w_addr<=0;
            conv_acc<=0; fc_acc<=0; product<=0; pool_max<=0; best_logit<=0; arg_index<=0;
        end else begin
            done<=0; conv_valid<=0; pool_valid<=0; fc_valid<=0;
            case (state)
                IDLE: if (start) begin
                    busy<=1; ch<=0; cx<=0; cy<=0; conv_index<=0; state<=C_INIT;
                end
                C_INIT: begin
                    conv_acc<={{8{conv_b[ch][15]}},conv_b[ch]};
                    tap<=0; ky<=0; kx<=0; state<=C_ADDR;
                end
                C_ADDR: begin
                    image_rd_addr<=({5'd0,cy}+{8'd0,ky})*10'd28+{5'd0,cx}+{8'd0,kx};
                    conv_w_addr<=ch*5'd9+tap; state<=C_WAIT;
                end
                C_WAIT: state<=C_MAC;
                C_MAC: begin
                    conv_acc<=conv_acc+conv_term;
                    if (tap==8) state<=C_STORE;
                    else begin
                        tap<=tap+1'b1;
                        if (kx==2) begin kx<=0; ky<=ky+1'b1; end else kx<=kx+1'b1;
                        state<=C_ADDR;
                    end
                end
                C_STORE: begin
                    conv_valid<=1; conv_addr<=conv_index; conv_acc_out<=conv_acc; relu_out<=relu_value;
                    if (conv_index==2027) begin
                        ch<=0; ox<=0; oy<=0; pool_index<=0; state<=P_INIT;
                    end else begin
                        conv_index<=conv_index+1'b1;
                        if (cx==25) begin
                            cx<=0;
                            if (cy==25) begin cy<=0; ch<=ch+1'b1; end else cy<=cy+1'b1;
                        end else cx<=cx+1'b1;
                        state<=C_INIT;
                    end
                end
                P_INIT: begin pool_tap<=0; pool_max<=0; state<=P_ADDR; end
                P_ADDR: begin
                    relu_rd_addr<=ch*11'd676+({7'd0,oy}*11'd2+{10'd0,pool_tap[1]})*11'd26+
                                  {7'd0,ox}*11'd2+{10'd0,pool_tap[0]};
                    state<=P_WAIT;
                end
                P_WAIT: state<=P_MAX;
                P_MAX: begin
                    if (relu_rd>pool_max) pool_max<=relu_rd;
                    if (pool_tap==3) state<=P_STORE;
                    else begin pool_tap<=pool_tap+1'b1; state<=P_ADDR; end
                end
                P_STORE: begin
                    pool_valid<=1; pool_addr<=pool_index; pool_out<=pool_max;
                    if (pool_index==506) begin cls<=0; state<=F_INIT; end
                    else begin
                        pool_index<=pool_index+1'b1;
                        if (ox==12) begin
                            ox<=0;
                            if (oy==12) begin oy<=0; ch<=ch+1'b1; end else oy<=oy+1'b1;
                        end else ox<=ox+1'b1;
                        state<=P_INIT;
                    end
                end
                F_INIT: begin fc_acc<=fc_bias_extended<<<8; feature<=0; state<=F_ADDR; end
                F_ADDR: begin
                    pool_rd_addr<=feature; fc_w_addr<=cls*13'd507+feature; state<=F_WAIT;
                end
                F_WAIT: state<=F_MUL;
                F_MUL: begin product<=multiply_full; state<=F_ACC; end
                F_ACC: begin
                    fc_acc<=fc_acc+{{16{product[31]}},product};
                    if (feature==506) state<=F_STORE;
                    else begin feature<=feature+1'b1; state<=F_ADDR; end
                end
                F_STORE: begin
                    fc_valid<=1; fc_addr<=cls; fc_acc_out<=fc_acc; fc_logit_out<=round_fc(fc_acc);
                    if (cls==9) state<=ARG_INIT;
                    else begin cls<=cls+1'b1; state<=F_INIT; end
                end
                ARG_INIT: begin best_logit<=logits[0]; prediction<=0; arg_index<=1; state<=ARG_STEP; end
                ARG_STEP: begin
                    if ($signed(logits[arg_index])>best_logit) begin
                        best_logit<=logits[arg_index]; prediction<=arg_index;
                    end
                    if (arg_index==9) state<=FINISH; else arg_index<=arg_index+1'b1;
                end
                FINISH: begin busy<=0; done<=1; state<=IDLE; end
                default: begin busy<=0; state<=IDLE; end
            endcase
        end
    end
endmodule
