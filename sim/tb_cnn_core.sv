`timescale 1ns/1ps
module tb_cnn_core;
    reg clk=0;always #5 clk=~clk;
    reg rst=1,pixel_we=0,start=0,pixel_bit=0;
    reg [9:0] pixel_addr=0;reg [3:0] logit_addr=0;
    wire busy,done;wire [3:0] prediction;wire signed [31:0] logit_data;
    wire cv,pv,fv;wire [10:0] ca;wire [8:0] pa;wire [3:0] fa;
    wire signed [23:0] cc;wire signed [15:0] rr,pp;
    wire signed [47:0] ff;wire signed [31:0] ll;
    cnn_core dut(clk,rst,pixel_we,pixel_addr,pixel_bit,start,busy,done,prediction,logit_addr,logit_data,
        cv,ca,cc,rr,pv,pa,pp,fv,fa,ff,ll);
    reg inputs[0:783];reg signed [23:0] expected_conv[0:2027];
    reg signed [15:0] expected_relu[0:2027],expected_pool[0:506];
    reg signed [47:0] expected_fc[0:9];reg signed [31:0] expected_logits[0:9];reg [3:0] expected_pred[0:0];
    reg signed [47:0] rounding_input[0:8200];reg signed [31:0] rounding_expected[0:8200];
    integer nc=0,np=0,nf=0,vector_count=0,total_values=0,cycles=0;
    reg checking=0;string root;
    always @(posedge clk)if(checking)begin
        if(cv)begin
            if(ca!==nc || cc!==expected_conv[nc] || rr!==expected_relu[nc])
                $fatal(1,"Conv/ReLU mismatch addr=%0d expectedaddr=%0d acc=%0d expected=%0d",ca,nc,cc,expected_conv[nc]);
            nc=nc+1;total_values=total_values+2;
        end
        if(pv)begin
            if(pa!==np || pp!==expected_pool[np])$fatal(1,"Pool mismatch %0d",pa);
            np=np+1;total_values=total_values+1;
        end
        if(fv)begin
            if(fa!==nf || ff!==expected_fc[nf] || ll!==expected_logits[nf])$fatal(1,"FC/logit mismatch %0d got %0d expected %0d",fa,ff,expected_fc[nf]);
            nf=nf+1;total_values=total_values+2;
        end
    end
    task run_vector(input string name,input integer stress);
        string path,params;integer i;
        begin
            path={root,"/test_vectors/",name,"/"};
            if(stress)params=path;else params="";
            $readmemh({params,"conv_weights.mem"},dut.conv_w);
            $readmemh({params,"conv_biases.mem"},dut.conv_b);
            $readmemh({params,"fc_weights.mem"},dut.fc_w);
            $readmemh({params,"fc_biases.mem"},dut.fc_b);
            $readmemh({path,"input.mem"},inputs);$readmemh({path,"conv_acc.mem"},expected_conv);
            $readmemh({path,"relu_q8.mem"},expected_relu);$readmemh({path,"pool_q8.mem"},expected_pool);
            $readmemh({path,"fc_acc.mem"},expected_fc);$readmemh({path,"logits_q8.mem"},expected_logits);
            $readmemh({path,"prediction.mem"},expected_pred);
            for(i=0;i<784;i=i+1)begin @(negedge clk);pixel_we=1;pixel_addr=i;pixel_bit=inputs[i];end
            @(negedge clk);pixel_we=0;nc=0;np=0;nf=0;checking=1;start=1;
            @(negedge clk);start=0;cycles=0;
            while(!done)begin
                @(negedge clk);cycles=cycles+1;
                // extra start / pixel writes while busy must be ignored
                if(cycles==5)begin start=1;pixel_we=1;pixel_addr=0;pixel_bit=!inputs[0];end
                if(cycles==7)begin start=0;pixel_we=0;end
                if(cycles>120000)$fatal(1,"CNN timeout");
            end
            checking=0;
            if(nc!=2028 || np!=507 || nf!=10 || busy!==0 || prediction!==expected_pred[0])
                $fatal(1,"Counts/prediction mismatch %s %0d/%0d/%0d pred=%0d expected=%0d",name,nc,np,nf,prediction,expected_pred[0]);
            for(i=0;i<10;i=i+1)begin logit_addr=i;#1;if(logit_data!==expected_logits[i])$fatal(1,"Logit read mismatch");end
            @(negedge clk);if(done)$fatal(1,"done must be one cycle");
            vector_count=vector_count+1;$display("PASS CNN %s prediction=%0d cycles=%0d",name,prediction,cycles);
        end
    endtask
    integer i;
    initial begin
        if(!$value$plusargs("ROOT=%s",root))root="..";
        $readmemh({root,"/test_vectors/rounding_input.mem"},rounding_input);
        $readmemh({root,"/test_vectors/rounding_expected.mem"},rounding_expected);
        for(i=0;i<8201;i=i+1)if(dut.round_fc(rounding_input[i])!==rounding_expected[i])$fatal(1,"round/saturation mismatch %0d",i);
        repeat(4)@(negedge clk);rst=0;
        `include "vector_cases.vh"
        // reset while running, then a full run: FSM and memory pipeline recover
        @(negedge clk);start=1;@(negedge clk);start=0;
        repeat(50)@(negedge clk);rst=1;repeat(3)@(negedge clk);rst=0;
        if(busy || done)$fatal(1,"reset recovery failed");
        run_vector("mnist_test_02460",0);
        $display("PASS tb_cnn_core vectors=%0d checked_layer_values=%0d rounding_cases=8201",vector_count,total_values);
        $finish;
    end
endmodule
