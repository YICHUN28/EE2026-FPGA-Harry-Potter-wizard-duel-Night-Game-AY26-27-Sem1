`timescale 1ns/1ps
module tb_normalizer;
    reg clk=0;always #5 clk=~clk;
    reg rst=1,start=0,normalize=1;
    wire [9:0] addr,paddr;wire bitin,pwe,pbit,busy,done,empty;
    reg image[0:783],expected[0:783];
    assign bitin=image[addr];
    input_normalizer dut(clk,rst,start,normalize,addr,bitin,pwe,paddr,pbit,busy,done,empty);
    integer count=0,cases=0,cycle_count;reg checking=0;string root;
    always @(posedge clk)if(checking && pwe)begin
        if(paddr!==count || pbit!==expected[count])$fatal(1,"normalizer mismatch addr=%0d got=%0d expected=%0d",paddr,pbit,expected[count]);
        count=count+1;
    end
    task run_case(input string name,input integer use_normalizer,input integer expect_empty);
        string expected_path;
        begin
            $readmemh({root,"/test_vectors/",name,"/input.mem"},image);
            if(use_normalizer)expected_path={root,"/test_vectors/",name,"/expected.mem"};
            else expected_path={root,"/test_vectors/",name,"/input.mem"};
            $readmemh(expected_path,expected);
            @(negedge clk);normalize=use_normalizer;checking=1;count=0;start=1;
            @(negedge clk);start=0;cycle_count=0;
            while(!done)begin @(negedge clk);cycle_count=cycle_count+1;if(cycle_count>6000)$fatal(1,"normalizer timeout");end
            if(empty!==expect_empty[0] || count!=(expect_empty?0:784))$fatal(1,"normalizer count/empty mismatch");
            checking=0;cases=cases+1;$display("PASS normalizer %s normalize=%0d",name,use_normalizer);
            @(negedge clk);
        end
    endtask
    initial begin
        if(!$value$plusargs("ROOT=%s",root))root="..";
        repeat(4)@(negedge clk);rst=0;
        `include "normalizer_cases.vh"
        $display("PASS tb_normalizer cases=%0d",cases);$finish;
    end
endmodule
